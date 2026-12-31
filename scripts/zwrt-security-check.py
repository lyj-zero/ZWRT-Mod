#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Check the packages selected in .config against public vulnerability data.

Run it in the source tree after "make defconfig":

    python3 scripts/zwrt-security-check.py [--mode strict|warn] [--report FILE]

Compared are the source packages behind every CONFIG_PACKAGE_*=y with the Alpine
secdb and the Debian security tracker, and the kernel with kernel.org. An entry is
settled when the version here is new enough, when the package directory names the
CVE (patch or Makefile), or when scripts/zwrt-security-exceptions.txt explains it.
A kernel one stable release behind is a notice for ten days, then it counts too.
In strict mode (default) anything left stops the build, so does missing data.
"""
import argparse, gzip, json, os, re, sys, time, urllib.request

URLS = {
    'alpine-main': 'https://secdb.alpinelinux.org/edge/main.json',
    'alpine-community': 'https://secdb.alpinelinux.org/edge/community.json',
    'debian': 'https://security-tracker.debian.org/tracker/data/json',
    'kernel': 'https://www.kernel.org/releases.json',
}
# source package directory -> name in the database, where it differs
ALPINE = {'lua': 'lua5.1', 'uboot-tools': 'u-boot-tools', 'samba4': 'samba',
          'libjson-c': 'json-c', 'liblz4': 'lz4', 'apk': 'apk-tools', 'musl': 'musl'}
DEBIAN = {'lua': 'lua5.1', 'uboot-tools': 'u-boot', 'samba4': 'samba',
          'libjson-c': 'json-c', 'liblz4': 'lz4', 'apk': 'apk-tools', 'lzo': 'lzo2',
          'hostapd': 'wpa', 'gnutls': 'gnutls28', 'libuv': 'libuv1',
          'libtasn1': 'libtasn1-6', 'libcap': 'libcap2', 'libbpf': 'libbpf',
          'libnetfilter-conntrack': 'libnetfilter-conntrack', 'xl2tpd': 'xl2tpd'}
# One stable release behind is only a notice for that many days: they come every week.
KERNEL_DAYS = 10
CVE = re.compile(r'CVE-\d{4}-\d{4,}')


def fetch(name, cache, max_age):
    path = os.path.join(cache, name + '.json')
    if not (os.path.exists(path) and time.time() - os.path.getmtime(path) < max_age):
        req = urllib.request.Request(URLS[name], headers={
            'Accept-Encoding': 'gzip', 'User-Agent': 'zwrt-security-check'})
        for attempt in range(3):
            try:
                with urllib.request.urlopen(req, timeout=60) as r:
                    data = r.read()
                    if r.headers.get('Content-Encoding') == 'gzip':
                        data = gzip.decompress(data)
                json.loads(data)
                break
            except (OSError, ValueError) as e:
                if attempt == 2:
                    raise RuntimeError(f'{URLS[name]}: {e}')
                time.sleep(5)
        tmp = f'{path}.{os.getpid()}'
        with open(tmp, 'wb') as f:
            f.write(data)
        os.replace(tmp, path)
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def key(version):
    """Numbers of the upstream part of a version: 1:2.6.0+dfsg-1 -> [2, 6, 0]."""
    v = re.sub(r'^\d+:', '', version)
    v = re.sub(r'(-r\d+|-[^-]*)$', '', v)
    v = re.split(r'[+~]', v)[0]
    return [int(x) for x in re.findall(r'\d+', v)]


def selected(modules):
    """Return selected sources and the exact set of binary packages from each."""
    want = set()
    with open('.config', encoding='utf-8') as f:
        for line in f:
            m = re.match(r'CONFIG_PACKAGE_([^=\s]+)=' + ('[ym]' if modules else 'y'), line)
            if m:
                want.add(m[1])
    out, binaries, mk, pkg = {}, {}, None, None
    with open('tmp/.packageinfo', encoding='utf-8', errors='replace') as f:
        for line in f:
            if line.startswith('Source-Makefile: '):
                mk = line.split(': ', 1)[1].strip()
            elif line.startswith('Package: '):
                pkg = line.split(': ', 1)[1].strip()
            elif line.startswith('Version: ') and pkg in want:
                path = os.path.dirname(mk)
                name = os.path.basename(path)
                out.setdefault(name, (path, line.split(': ', 1)[1].strip()))
                binaries.setdefault(name, set()).add(pkg)
    out.pop('linux', None)  # kernel modules: the kernel is checked by its release
    if len(out) < 20:
        raise RuntimeError('no package data: run "make defconfig" first')
    m = re.search(r'^PKG_VERSION:=(\S+)', open('toolchain/musl/common.mk', encoding='utf-8').read(), re.M) \
        if os.path.exists('toolchain/musl/common.mk') else None
    if m:
        out['musl'] = ('toolchain/musl', m[1])
    if want & {'libstdcpp', 'libgcc', 'libatomic'}:
        with open('.config', encoding='utf-8') as f:
            m = re.search(r'^CONFIG_GCC_VERSION="([\d.]+)"', f.read(), re.M)
        if m:
            out['gcc'] = ('toolchain/gcc', m[1])
    return out, binaries


def named_cves(path):
    found = set()
    for base, _, files in os.walk(os.path.realpath(path)):
        for name in files:
            if name == 'Makefile' or name.endswith('.patch') or name.endswith('.mk'):
                with open(os.path.join(base, name), encoding='utf-8', errors='replace') as f:
                    found.update(CVE.findall(name + '\n' + f.read()))
    return found


def exceptions(path):
    """Lines "<package> <CVE> <version|*> <reason>"; a version pins the judgement to it."""
    out = {}
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            for n, line in enumerate(f, 1):
                line = line.split('#', 1)[0].strip()
                if not line:
                    continue
                parts = line.split(None, 3)
                if len(parts) != 4:
                    raise RuntimeError(f'{path}:{n}: want "<package> <CVE> <version|*> <reason>"')
                out[parts[0], parts[1]] = (parts[2], parts[3])
    return out


def debian_state(info, ours):
    """'' when settled for our version, else a short text."""
    rel = info.get('releases', {})
    sid = rel.get('sid') or {}
    if sid.get('urgency') == 'unimportant' or not sid:
        return ''
    # A fix in the same stable branch (openssl 3.5.x in trixie) counts as well.
    for r in rel.values():
        fixed = r.get('fixed_version', '')
        if r.get('status') != 'resolved' or not fixed:
            continue
        if fixed == '0':  # not affected; that holds for the branch the release ships
            if r is sid or any(key(v)[:2] == ours[:2] for v in r.get('repositories', {}).values()):
                return ''
            continue
        k = key(fixed)
        if k and (k <= ours if r is sid else k[:2] == ours[:2] and k <= ours):
            return ''
    if sid.get('status') == 'resolved':
        return 'fixed in ' + sid.get('fixed_version', '?')
    # Debian names the fixed version only once it ships it. Until then the text of the
    # CVE counts, if it is plain: one "before <version>" and no other range.
    text = info.get('description', '')
    before = re.findall(r'\bbefore (?:version )?v?(\d[\w.]*\w)', text)
    if len(before) == 1 and not re.search(r'\b(through|prior to|and earlier|up to|at least)\b', text):
        k = key(before[0])
        if len(k) > 1 and k <= ours:
            return ''
        return 'fixed in ' + before[0]
    return 'no fixed version yet'


def kernel_check(data):
    m = re.search(r'^\s*CONFIG_LINUX_(\d+)_(\d+)=y', open('.config', encoding='utf-8').read(), re.M)
    if not m:
        raise RuntimeError('kernel version not found in .config')
    branch = f'{m[1]}.{m[2]}'
    text = open(f'target/linux/generic/kernel-{branch}', encoding='utf-8').read()
    ours = branch + re.search(rf'^LINUX_VERSION-{re.escape(branch)}\s*=\s*(\S*)', text, re.M)[1]
    for r in data['releases']:
        if r['version'].startswith(branch + '.'):
            if r['iseol']:
                return ours, 'end of life, no more fixes', True
            behind = ([*key(r['version']), 0][2]) - ([*key(ours), 0][2])
            if behind > 0:
                age = (time.time() - r['released']['timestamp']) / 86400
                return (ours, f'{r["version"]} is out since {r["released"]["isodate"]}',
                        behind > 1 or age > KERNEL_DAYS)
            return ours, '', False
    return ours, f'branch {branch} is no longer listed by kernel.org', True


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--mode', choices=('strict', 'warn'),
                    default=os.environ.get('ZWRT_SECURITY_CHECK', 'strict'))
    ap.add_argument('--report')
    ap.add_argument('--modules', action='store_true', help='look at =m packages, too')
    ap.add_argument('--cache', default=os.path.join(os.environ.get('DL_DIR', 'dl'), '.security'))
    ap.add_argument('--max-age', type=int, default=43200, help='seconds to reuse downloaded data')
    a = ap.parse_args()
    here = os.path.dirname(os.path.abspath(__file__))
    os.chdir(os.path.dirname(here))
    exc = exceptions(os.path.join(here, 'zwrt-security-exceptions.txt'))
    pk, binaries = selected(a.modules)
    os.makedirs(a.cache, exist_ok=True)
    try:
        alpine = {}
        for n in ('alpine-main', 'alpine-community'):
            for p in fetch(n, a.cache, a.max_age)['packages']:
                alpine.setdefault(p['pkg']['name'], {}).update(p['pkg']['secfixes'])
        debian = fetch('debian', a.cache, a.max_age)
        kernel, kernel_open, kernel_bad = kernel_check(fetch('kernel', a.cache, a.max_age))
    except RuntimeError as e:
        print(f'[SECURITY] vulnerability data not available: {e}', file=sys.stderr)
        return 1 if a.mode == 'strict' else 0

    lines, bad, covered = [], 0, 0
    if kernel_open:
        e = exc.get(('linux', '*'))
        if e and e[0] in ('*', kernel):
            lines.append(f'accepted  linux {kernel}: {kernel_open}: {e[1]}')
        elif not kernel_bad:
            lines.append(f'notice    linux {kernel}: {kernel_open}')
        else:
            bad += 1
            lines.append(f'OPEN      linux {kernel}: {kernel_open}')
    for name in sorted(pk):
        path, version = pk[name]
        ours, todo = key(version), {}
        db = 'gcc-' + version.split('.')[0] if name == 'gcc' else DEBIAN.get(name, name)
        al, de = alpine.get(ALPINE.get(name, name)), debian.get(db)
        covered += al is not None or de is not None
        for fixed, ids in (al or {}).items():
            if fixed != '0' and key(fixed) > ours:
                for c in CVE.findall(' '.join(ids)):
                    todo[c] = f'fixed in {fixed}'
        for c, info in (de or {}).items():
            if CVE.fullmatch(c):
                s = debian_state(info, ours)
                if s:
                    todo[c] = s
                elif c in todo and any(r.get('status') == 'resolved' for r in info.get('releases', {}).values()):
                    del todo[c]
        if not todo:
            continue
        have = named_cves(path)
        # A component review covers the exact set of selected binaries.
        scope = name + ':' + ','.join(sorted(binaries.get(name, ())))
        for c in sorted(todo):
            e = exc.get((scope, c)) or exc.get((name, c))
            if c in have:
                lines.append(f'patched   {name} {version} {c}')
            elif e and e[0] in ('*', re.sub(r'-r\d+$', '', version)):
                lines.append(f'accepted  {name} {version} {c}: {e[1]}')
            else:
                bad += 1
                lines.append(f'OPEN      {name} {version} {c}: {todo[c]}')
    head = f'{len(pk)} source packages, {covered} of them in the databases, kernel {kernel}: {bad} open'
    text = '\n'.join([head] + sorted(lines)) + '\n'
    if a.report:
        with open(a.report, 'w', encoding='utf-8') as f:
            f.write(text)
    print('[SECURITY] ' + head)
    for line in sorted(lines):
        if line.startswith('OPEN'):
            print('[SECURITY] ' + line)
    if bad and a.mode == 'strict':
        print('[SECURITY] update or patch these packages, or explain them in '
              'scripts/zwrt-security-exceptions.txt', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
