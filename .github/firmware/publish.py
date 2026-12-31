#!/usr/bin/env python3
"""publish.py <run id> <directory of the firmware-* artifacts> [--dry-run]

Publishes the packages of one run of firmware-build.yml as one GitHub release that is
never marked as latest. Used by .github/workflows/firmware-publish.yml. A run that was
repeated in part (Re-run failed jobs) updates the release it already has.

--dry-run writes the assets and the notes to ./release and changes nothing on GitHub.
"""
import argparse
import datetime
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tarfile
import time

REPO = os.environ.get("GITHUB_REPOSITORY", "vhu231/ZWRT-Mod")
OUT = pathlib.Path("release")
DETAILS = "build-details.tar.gz"
NAMES = {  # packages of our own devices, listed first and in this order
    "g7606v6-full": "G7606V6 Full",
    "g7606v6-lite": "G7606V6 Lite",
    "g7606v6-transit": "G7606V6 过渡镜像（从原厂刷机用）",
    "g7615av5-full": "G7615AV5 Full（主路由 / FTTR 主猫）",
    "g7615av5-lite": "G7615AV5 Lite（FTTR 从猫）",
    "g7615av5-transit": "G7615AV5 过渡镜像（从原厂刷机用）",
    "g100p-full": "G100P-17N3 Full",
    "g100p-lite": "G100P-17N3 Lite（有线 Mesh 从节点）",
    "g100p-migrate": "G100P-17N3 过渡镜像（从原厂刷机用）",
    "g100p-zttl": "G100P-17N3 免拆套件",
    "f7005mv3-full": "F7005MV3 Full",
    "f7005mv3-lite": "F7005MV3 Lite（精简版，桥接需自行配置）",
    "f7005mv3-transit": "F7005MV3 过渡镜像（从原厂刷机用）",
}


def gh(*args, tries=1):
    for n in range(tries):
        r = subprocess.run(["gh", *args], capture_output=True, text=True, encoding="utf-8")
        if r.returncode == 0:
            return r.stdout
        print(f"gh {args[0]} {args[1]}: {r.stderr.strip()}", file=sys.stderr)
        if n + 1 < tries:
            time.sleep(10 * (n + 1))
    raise SystemExit("::error::gh " + " ".join(args[:3]) + " failed")


def api(path):
    return json.loads(gh("api", path, tries=4))


def pages(path, key=None):
    items, page = [], 1
    while True:
        part = api(f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}")
        part = part[key] if key else part
        items += part
        if len(part) < 100:
            return items
        page += 1


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def info(directory):
    """Version, source commit and device profile from the build-info of a package"""
    values = {}
    for f in directory.glob("*.build-info.txt"):
        for line in f.read_text(encoding="utf-8").splitlines():
            key, _, value = line.partition(" ")
            values.setdefault(key, value.strip())
    return values


def collect(source):
    """Images to OUT, everything else into one archive. Returns {package: [image, ...]}"""
    images = {}
    details = OUT.parent / "details"
    for d in (OUT, details):
        shutil.rmtree(d, ignore_errors=True)
        d.mkdir()
    for directory in sorted(source.glob("firmware-*")):
        package = directory.name[len("firmware-"):]
        sums = {}
        for line in (directory / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
            digest, name = line.split(maxsplit=1)
            sums[name.lstrip("*")] = digest
        files = [f for f in directory.iterdir() if f.is_file() and f.name != "SHA256SUMS"]
        if {f.name for f in files} != set(sums):
            raise SystemExit(f"::error::{package}: the files are not the ones in SHA256SUMS")
        for f in sorted(files):
            if sha256(f) != sums[f.name]:
                raise SystemExit(f"::error::{package}: wrong checksum of {f.name}")
            detail = f.name.endswith((".manifest", ".config", ".build-info.txt"))
            target = (details if detail else OUT) / f.name
            if target.exists():
                raise SystemExit(f"::error::Two packages have a file named {f.name}")
            shutil.copyfile(f, target)
            if not detail:
                images.setdefault(package, []).append(f.name)
    if images:
        with tarfile.open(OUT / DETAILS, "w:gz") as tar:
            for f in sorted(details.iterdir()):
                tar.add(f, arcname=f"build-details/{f.name}")
        (OUT / "SHA256SUMS.txt").write_text("".join(
            f"{sha256(f)}  {f.name}\n" for f in sorted(OUT.iterdir())), encoding="utf-8", newline="\n")
    return images


def changes(commit):
    """Subjects of commits since the latest published release."""
    releases = pages(f"repos/{REPO}/releases")
    base = next((release["tag_name"] for release in releases
                 if not release["draft"] and not release["prerelease"]), "")
    if not base:
        return "", []
    r = subprocess.run(["gh", "api", f"repos/{REPO}/compare/{base}...{commit}"],
                       capture_output=True, text=True, encoding="utf-8")
    if r.returncode:
        return "", []
    data = json.loads(r.stdout)
    if data["status"] != "ahead":
        return "", []
    subjects = [c["commit"]["message"].splitlines()[0] for c in data["commits"] if len(c["parents"]) < 2]
    # No accidental mentions from commit subjects
    return base, [s.replace("@", "@\u200b") for s in subjects if not s.startswith("docs:")]


def patch_status(directory):
    files = sorted(pathlib.Path(directory).rglob("custom-patch-status.md")) if directory else []
    contents = [path.read_text(encoding="utf-8").strip() for path in files]
    contents = [content for content in contents if content]
    if not contents:
        return "本次构建没有生成补丁应用记录。"
    if len(set(contents)) != 1:
        raise SystemExit("::error::Custom patch application status differs between firmware jobs")
    return contents[0]


def notes(run, tag, images, failed, version, commit, patch_state, changelog):
    link = f"https://github.com/{REPO}/releases/download/{tag}/"

    def cell(names):
        if len(names) == 1:
            return f"[下载]({link}{names[0]})"
        return "<br>".join(f"[{n}]({link}{n})" for n in names) or "—"

    def table(packages, own):
        if not packages:
            return []
        rows = ["", "### 自有机型" if own else "### 其他机型", "",
                "| 机型 | 升级 / 刷写镜像 | 内存启动镜像 |", "| :--- | :--- | :--- |"]
        for p in packages:
            ram = [n for n in images[p] if "initramfs" in n]
            rows.append(f"| {NAMES.get(p, p)} | {cell([n for n in images[p] if n not in ram])} | {cell(ram)} |")
        return rows

    own = [p for p in NAMES if p in images]
    text = ["GitHub Actions 编译完成后自动发布，**这些镜像没有在设备上验证过**。建议升级时不保留数据。",
            *table(own, True), *table([p for p in sorted(images) if p not in NAMES], False), "",
            "没有刷写镜像的机型只能从内存启动。"]
    if failed:
        text += ["", "**编译失败、没有收录：** " + "、".join(failed)]
    text += ["", patch_state]
    text += ["", "### 上游更新日志", "",
             changelog.strip() or "本次没有上游 changelog 更新。"]
    base, subjects = changes(commit)
    if subjects:
        text += ["", f"### 相对 {base} 的其他提交", "", *(f"- {s}" for s in subjects[-30:])]
        if len(subjects) > 30:
            text.append(f"- 另有 {len(subjects) - 30} 条，见 [完整对比](https://github.com/{REPO}/compare/{base}...{commit})")
    text += ["", f"版本 `{version}`，源码 [`{commit[:10]}`](https://github.com/{REPO}/tree/{commit})，"
             f"[编译记录]({run['html_url']})。校验值见 `SHA256SUMS.txt`；软件包清单、编译配置和来源见 `{DETAILS}`。"]
    return "\n".join(text) + "\n"


def release(tag):
    """The release of this tag, drafts included, or None"""
    return next((r for r in pages(f"repos/{REPO}/releases") if r["tag_name"] == tag), None)


def publish(tag, commit, body):
    if not release(tag):
        # Normally the "tag" job of firmware-build.yml made the tag when the run started.
        # The workflow token may not name a commit whose workflow files differ from those of
        # the default branch, not even as the target of a tag that exists already
        tagged = subprocess.run(["gh", "api", f"repos/{REPO}/commits/refs%2Ftags%2F{tag}", "-q", ".sha"],
                                capture_output=True, text=True, encoding="utf-8")
        exists = tagged.returncode == 0
        if exists and tagged.stdout.strip() != commit:
            raise SystemExit(f"::error::Tag {tag} is on another commit")
        if not exists:
            print(f"If this is refused: create the tag {tag} on {commit} by hand and run this again")
        gh("release", "create", tag, "--repo", REPO, "--draft",
           *([] if exists else ["--target", commit]),
           "--title", f"ZWRT-Mod {tag}", "--notes-file", body)
    for f in sorted(OUT.iterdir()):
        gh("release", "upload", tag, str(f), "--repo", REPO, "--clobber", tries=4)
        print("uploaded", f.name, flush=True)
    found = {a["name"]: a for a in pages(f"repos/{REPO}/releases/{release(tag)['id']}/assets")}
    for f in OUT.iterdir():
        asset = found.get(f.name)
        if not asset or asset["size"] != f.stat().st_size or \
                (asset.get("digest") or "sha256:" + sha256(f)) != "sha256:" + sha256(f):
            raise SystemExit(f"::error::{f.name} did not arrive as built; the release stays as it is")
    gh("release", "edit", tag, "--repo", REPO, "--draft=false", "--latest=false",
       "--notes-file", body, tries=4)
    release_id = release(tag)["id"]
    gh("api", "-X", "PATCH", f"repos/{REPO}/releases/{release_id}",
       "-F", "prerelease=false", "-f", "make_latest=false", tries=4)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_id")
    parser.add_argument("packages")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--patch-status-dir")
    parser.add_argument("--changelog-file")
    args = parser.parse_args()
    if not re.fullmatch(r"\d+", args.run_id):
        raise SystemExit(__doc__)
    run = api(f"repos/{REPO}/actions/runs/{args.run_id}")
    images = collect(pathlib.Path(args.packages))
    if not images:
        print("::notice::This run built no package, nothing to publish")
        return
    infos = [i for i in (info(d) for d in pathlib.Path(args.packages).glob("firmware-*")) if i]
    commits, versions = {i["Source"] for i in infos}, {i["Version"] for i in infos}
    if len(commits) != 1 or len(versions) != 1:
        raise SystemExit(f"::error::The packages are not one build: {commits} {versions}")
    commit, version = commits.pop(), versions.pop()
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise SystemExit(f"::error::Unexpected source {commit}")

    failed = []
    for job in pages(f"repos/{REPO}/actions/runs/{args.run_id}/jobs?filter=latest", "jobs"):
        name = job["name"].removeprefix("Build ")
        if (name != job["name"]) and job.get("conclusion") not in ("success", "skipped") and name not in images:
            failed.append(name)

    # The time of the commit, not of the run, so that a repeated run finds its release and the
    # releases page has the newest first. The "tag" job of firmware-build.yml computes the same name
    committed = api(f"repos/{REPO}/commits/{commit}")["commit"]["committer"]["date"]
    when = datetime.datetime.fromisoformat(committed.replace("Z", "+00:00")) + datetime.timedelta(hours=8)
    tag = f"v{when:%Y.%m.%d-%H%M}-{commit[:10]}-ci{run['run_number']}"
    body = "release-notes.md"
    changelog = pathlib.Path(args.changelog_file).read_text(encoding="utf-8") \
        if args.changelog_file and pathlib.Path(args.changelog_file).is_file() else ""
    body_text = notes(run, tag, images, sorted(failed), version, commit,
                      patch_status(args.patch_status_dir), changelog)
    pathlib.Path(body).write_text(body_text,
                                  encoding="utf-8", newline="\n")
    print(f"{tag}: {len(images)} packages, {len(failed)} failed")
    if not args.dry_run:
        publish(tag, commit, body)
        print(f"::notice::https://github.com/{REPO}/releases/tag/{tag}")


if __name__ == "__main__":
    main()
