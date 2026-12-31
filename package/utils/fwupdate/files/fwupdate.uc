#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
//
// Look for a newer firmware among the GitHub releases of this build and
// install it.
//
// Releases are scanned for an image that matches this device's model. Two ways
// to name them are understood:
//
//  - The release tag has the date and the commit, v2026.12.29-1144-2d7fe85ee1 or
//    v2026.12.29-2d7fe85ee1, and the image is a "sysupgrade" one, for example
//    zwrt-g7615av5-full-squashfs-sysupgrade-v2026.12.29-2d7fe85ee1.bin or
//    zwrt-zte-zx279133-skyworth_sk-d840n-squashfs-sysupgrade.bin. The commit time
//    says which build is newer: a build has it in OPENWRT_BUILD_DATE, a tag in its
//    hour and minute (UTC+8), and GitHub is asked for the commit if those are
//    missing. A build of another branch counts by its commit time as well, even if
//    it lacks changes of an older release.
//  - The image name ends in the revision the build reports in DISTRIB_REVISION,
//    for example zwrt-zte-zx279133-skyworth_sk-d840n-r38035-d301503f3e.bin. The
//    number after the "r" counts the commits of the tree, so a larger number is a
//    newer firmware; the tag and the title of the release are free text.
//
// The model is taken from /tmp/sysinfo/board_name and /tmp/sysinfo/model, or
// from the single keyword in UCI fwupdate.main.device_match when set. Without
// UCI fwupdate.main.repo the repository is chosen by the board. A Lite firmware
// only finds Lite images, and any other firmware never does.
//
//   fwupdate status              what is known, as JSON
//   fwupdate check               ask GitHub for the latest release for this model
//   fwupdate download            fetch and verify the image of that release
//   fwupdate cancel              stop a running download
//   fwupdate verify              check the downloaded image before installing
//   fwupdate upgrade [-n]        install it (-n: do not keep the settings)
//   fwupdate ignore [revision]   do not announce this release (none: undo)
//   fwupdate daemon              check once a day (run by procd)

'use strict';

let fs = require('fs');
let uci = require('uci');
let math = require('math');

const STATE_DIR = '/tmp/fwupdate';
const CHECK_FILE = STATE_DIR + '/check.json';
const DOWNLOAD_FILE = STATE_DIR + '/download.json';
const IMAGE = STATE_DIR + '/firmware.bin';
const SOURCE_REPO = 'vhu231/ZWRT-Mod';
// Devices with a repository of their own, and what they are called in it
const DEVICE_REPOS = {
	zte_g7615av5: { repo: 'vhu231/ZWRT-G7615AV5', key: 'g7615av5' },
	zte_g100s_17n3: { repo: 'vhu231/ZWRT-G100P-17N3', key: 'g100p' },
	zte_f7005mv3: { repo: 'vhu231/ZWRT-F7005MV3', key: 'f7005mv3' }
};
const CHECK_INTERVAL = 86400;
const RETRY_INTERVAL = 3600;

function config() {
	let c = uci.cursor();
	let s = c.get_all('fwupdate', 'main') || {};

	return {
		auto_check: s.auto_check != '0',
		repo: s.repo,
		prerelease: s.prerelease == '1',
		api_url: s.api_url,
		mirror: s.mirror,
		proxy: s.proxy,
		device_match: s.device_match ? trim(s.device_match) : '',
		ignore: s.ignore
	};
}

// Normalize board_name ("skyworth,sk-d840n"), model ("Skyworth SK-D840N") and
// image names ("zwrt-zte-zx279133-skyworth_sk-d840n-r...bin") to the same form.
function normalize_model(s) {
	let v = replace(lc(s || ''), /[^a-z0-9]+/g, '_');

	return replace(replace(v, /^_+/, ''), /_+$/, '');
}

function read_first_line(path) {
	let lines = split(fs.readfile(path) || '', '\n');

	return length(lines) ? trim(lines[0]) : '';
}

// The manual keyword is a plain substring; automatic candidates must sit on
// a left token boundary and be followed by an image/revision token (or end)
// so a base board like "sr1010" does not match a variant like "sr1010-max".
function model_matches(name, keys, strict) {
	let norm = normalize_model(name);

	for (let k in keys) {
		if (!k)
			continue;

		if (strict) {
			if (match(norm, regexp('(^|_)' + k + '(_(full|lite))?(_(squashfs|sysupgrade|factory|ubifs|initramfs|ext4|jffs2|combined|owrt|zwrt|firmware|kernel|rootfs|r[0-9]+)(_|$)|$)')))
				return true;
		}
		else if (index(norm, k) >= 0)
			return true;
	}

	return false;
}

// Prefer the read-only image to settings restored from another edition.
function edition(board) {
	// F7005MV3 has no Mesh. Its original Full images have no marker.
	if (board == 'zte_f7005mv3')
		return read_first_line('/rom/etc/zwrt-edition') == 'lite' ? 'lite' : 'full';

	for (let file in [ '80-zwrt-zmesh-edition', '91-zmesh-edition' ]) {
		let m = match(fs.readfile('/rom/etc/uci-defaults/' + file) || '', /edition='(full|lite)'/);

		if (m)
			return m[1];
	}

	return (uci.cursor().get('zmesh', 'global', 'edition') == 'lite') ? 'lite' : 'full';
}

function device_model(cfg) {
	let board = read_first_line('/tmp/sysinfo/board_name');
	let id = normalize_model(board);
	let own = DEVICE_REPOS[id];
	let common = { repo: own?.repo ?? SOURCE_REPO, edition: edition(id), has_editions: own != null };

	if (cfg.device_match) {
		let key = normalize_model(cfg.device_match);

		return { ...common, display: cfg.device_match, source: 'manual', keys: key ? [ key ] : [] };
	}

	let model = read_first_line('/tmp/sysinfo/model');
	let keys = [];

	for (let cand in [ board, model, own?.key ]) {
		let key = normalize_model(cand);
		let seen = false;

		for (let existing in keys)
			if (existing == key)
				seen = true;

		if (key && !seen)
			push(keys, key);
	}

	return {
		...common,
		display: model || board || '',
		source: 'auto',
		keys: keys
	};
}

function parse_revision(rev) {
	let m = match(rev, /^r([0-9]+)(\+([0-9]+))?-([0-9a-f]+)$/);

	if (!m)
		return null;

	return { revision: rev, count: +m[1] + +(m[3] ?? 0), hash: m[4] };
}

function utc(year, mon, mday, hour, min, sec) {
	return timegm({
		year: int(year, 10), mon: int(mon, 10), mday: int(mday, 10),
		hour: int(hour, 10), min: int(min, 10), sec: int(sec, 10)
	});
}

// The time format of the GitHub API
function parse_time(s) {
	let m = match(s || '', /^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$/);

	return m ? utc(m[1], m[2], m[3], m[4], m[5], m[6]) : null;
}

function parse_tag(tag) {
	let m = match(tag || '',
		/^v([0-9]{4})\.([0-9]{2})\.([0-9]{2})(-([0-9]{2})([0-9]{2}))?-([0-9a-f]{7,40})(-|$)/);

	if (!m)
		return null;

	return {
		revision: tag,
		hash: m[7],
		time: m[4] ? utc(m[1], m[2], m[3], m[5], m[6], '0') - 8 * 3600 : null
	};
}

function name_revision(name) {
	let m = match(name, /-(r[0-9]+(\+[0-9]+)?-[0-9a-f]+)\.bin$/);

	return m ? parse_revision(m[1]) : null;
}

function image_fits(name, dev) {
	if (!model_matches(name, dev.keys, dev.source != 'manual'))
		return false;

	let ed = match(normalize_model(name), /_(full|lite)_(squashfs|sysupgrade|r[0-9]+)(_|$)/)?.[1];

	// A custom model keyword must not override the image's edition. On our
	// boards an unmarked image is Full, also for names with a revision.
	if (name_revision(name)) {
		if (dev.has_editions)
			return (ed ?? 'full') == dev.edition;
		// Other boards can use the word as part of their model name.
		return dev.source == 'manual' || !ed || ed == dev.edition;
	}

	return match(name, /-sysupgrade(-v[0-9.]+-[0-9a-f]+)?\.bin$/) != null && (ed ?? 'full') == dev.edition;
}

function read_json(path) {
	let data = fs.readfile(path);

	if (data == null)
		return null;

	try {
		return json(data);
	}
	catch (e) {
		return null;
	}
}

// Write through a temporary file, so that a reader never sees half of it.
function write_json(path, data) {
	fs.mkdir(STATE_DIR);
	fs.writefile(path + '.tmp', sprintf('%J\n', data));
	fs.rename(path + '.tmp', path);
}

function shell_quote(s) {
	return "'" + replace(s, "'", "'\\''") + "'";
}

function running_firmware() {
	let fw = {};

	for (let line in split(fs.readfile('/etc/openwrt_release') || '', '\n')) {
		let m = match(line, /^(DISTRIB_[A-Z]+)='(.*)'$/);

		if (m)
			fw[m[1]] = m[2];
	}

	return {
		description: fw.DISTRIB_DESCRIPTION,
		revision: fw.DISTRIB_REVISION,
		parsed: parse_revision(fw.DISTRIB_REVISION),
		built: +match(fs.readfile('/usr/lib/os-release') || '', /OPENWRT_BUILD_DATE="([0-9]+)"/)?.[1] || null
	};
}

// Whether the running firmware fw is older than an image of a release
function compare(fw, img) {
	if (img.count != null) {
		if (!fw.parsed)
			return 'unknown';

		if (img.count != fw.parsed.count)
			return (img.count > fw.parsed.count) ? 'available' : 'newer';

		return (img.hash == fw.parsed.hash) ? 'current' : 'different';
	}

	if (fw.parsed && substr(fw.parsed.hash, 0, 7) == substr(img.hash, 0, 7))
		return 'current';

	if (!fw.built || !img.time)
		return 'unknown';

	// A tag has no seconds. The test builds of GitHub Actions report the commit of
	// OpenWrt they are based on, so for them the time is the only match.
	let diff = int(img.time / 60) - int(fw.built / 60);

	return diff ? ((diff > 0) ? 'available' : 'newer') : 'current';
}

// curl with the configured proxy; the last line it complains with is the error.
function curl(cfg, args) {
	let errfile = STATE_DIR + '/curl.err';
	let argv = [ 'curl', '-fsS', '-L', '--stderr', errfile, '-A', 'fwupdate' ];

	if (cfg.proxy)
		push(argv, '-x', cfg.proxy);

	push(argv, ...args);
	fs.mkdir(STATE_DIR);

	let rc = system(argv);
	let err = null;

	if (rc != 0) {
		let lines = filter(split(trim(fs.readfile(errfile) || ''), '\n'), length);

		err = length(lines) ? lines[-1] : sprintf('curl exited with code %d', rc);
	}

	fs.unlink(errfile);

	return err;
}

function release_image(rel, dev) {
	for (let a in rel.assets || []) {
		let name = a.name || '';
		let parsed = name_revision(name) ?? parse_tag(rel.tag_name);

		if (!parsed || !image_fits(name, dev))
			continue;

		let sha256 = match(a.digest || '', /^sha256:([0-9a-f]{64})$/);

		return {
			name: name,
			url: a.browser_download_url,
			size: a.size,
			sha256: sha256 ? sha256[1] : null,
			parsed
		};
	}

	return null;
}

function is_test_build(rel) {
	return rel.prerelease || match(rel.tag_name || '', /-ci[0-9]+$/) != null;
}

// Newer than the best one so far? Images are published after their commit.
function is_newer(img, published, best) {
	let old = best.image.parsed;

	if (img.parsed.count != null && old.count != null)
		return img.parsed.count > old.count;

	return (img.parsed.time ?? parse_time(published)) > (old.time ?? parse_time(best.published));
}

function commit_time(cfg, hash) {
	let out = STATE_DIR + '/commit.json';
	let err = curl(cfg, [ '--connect-timeout', '5', '--max-time', '8',
		'-H', 'Accept: application/vnd.github+json', '-o', out,
		sprintf('https://api.github.com/repos/%s/commits?per_page=1&sha=%s', SOURCE_REPO, hash) ]);
	let body = err ? null : read_json(out);

	fs.unlink(out);

	return (type(body) == 'array') ? parse_time(body[0]?.commit?.committer?.date) : null;
}

// Where a check looks; its result is of no use for another place
function check_source(cfg, dev) {
	return (cfg.api_url || cfg.repo || dev.repo) + (cfg.prerelease ? '+prerelease' : '');
}

function fetch_releases(cfg, dev) {
	let out = STATE_DIR + '/releases.json';
	// Our own releases have many files each: ask for no more than arrives in time
	let url = cfg.api_url || sprintf('https://api.github.com/repos/%s/releases?per_page=%d',
		cfg.repo || dev.repo, cfg.repo ? 100 : 30);
	let err = curl(cfg, [ '--connect-timeout', '10', '--max-time', '20',
		'-H', 'Accept: application/vnd.github+json', '-o', out, url ]);
	let body = err ? null : read_json(out);

	fs.unlink(out);

	if (err)
		return { error: err, releases: [] };

	if (type(body) == 'array')
		return { error: null, releases: body };

	if (type(body) == 'object')
		return { error: null, releases: [ body ] };

	return { error: 'GitHub sent something that is not a release', releases: [] };
}

function check() {
	let cfg = config();
	let dev = device_model(cfg);
	let prev = read_json(CHECK_FILE) || {};
	let source = check_source(cfg, dev);
	let keep_prev = !prev.error && prev.model == dev.display && prev.model_source == dev.source &&
		prev.source == source;
	let result = {
		time: time(),
		error: null,
		notice: null,
		release: keep_prev ? prev.release : null,
		model: dev.display,
		model_source: dev.source,
		source
	};

	if (!length(dev.keys)) {
		result.error = cfg.device_match
			? 'device_match has no usable characters; set a model keyword in /etc/config/fwupdate'
			: 'Cannot determine the device model; set device_match in /etc/config/fwupdate';
		write_json(CHECK_FILE, result);

		return result;
	}

	let res = fetch_releases(cfg, dev);

	if (res.error) {
		result.error = res.error;
	}
	else {
		let best = null;
		let tests = 0;

		for (let rel in res.releases) {
			if (rel.draft)
				continue;

			let img = release_image(rel, dev);

			if (!img)
				continue;

			if (is_test_build(rel) && !cfg.prerelease) {
				tests++;
				continue;
			}

			if (!best || is_newer(img, rel.published_at, best))
				best = {
					tag: rel.tag_name,
					name: rel.name || rel.tag_name,
					url: rel.html_url,
					published: rel.published_at,
					notes: rel.body,
					image: img
				};
		}

		let parsed = best?.image?.parsed;

		if (parsed && parsed.count == null && !parsed.time && compare(running_firmware(), parsed) == 'unknown') {
			let old = keep_prev ? prev.release : null;

			parsed.time = (old?.tag == best.tag) ? old.image?.parsed?.time : null;
			parsed.time ??= commit_time(cfg, parsed.hash);

			// The status stays "unknown", so that an older build is never offered
			if (!parsed.time)
				result.error = sprintf('GitHub did not tell the time of commit %s', parsed.hash);
		}

		if (best)
			result.release = best;
		else if (tests) {
			result.only_tests = true;
			result.notice = sprintf('Only test builds have firmware for model "%s"; set prerelease in /etc/config/fwupdate to see them',
				dev.display);
		}
		else
			result.notice = sprintf('No firmware for model "%s" found in the latest %d releases',
				dev.display, length(res.releases));
	}

	write_json(CHECK_FILE, result);

	return result;
}

function process_alive(pid) {
	return pid && fs.access(sprintf('/proc/%d', pid));
}

function download_state() {
	let st = read_json(DOWNLOAD_FILE);

	if (!st)
		return { state: 'none' };

	if (st.state == 'downloading' || st.state == 'verifying') {
		if (!process_alive(st.pid))
			return { ...st, state: 'failed', error: 'The download stopped' };

		st.received = fs.stat(IMAGE + '.part')?.size ?? 0;
	}

	if (st.state == 'ready' && !fs.access(IMAGE))
		return { state: 'none' };

	return st;
}

// What the overview and the update page show.
function status() {
	let cfg = config();
	let dev = device_model(cfg);
	let fw = running_firmware();
	let chk = read_json(CHECK_FILE);
	let update = 'unknown';

	// A cached release checked for another model, keyword or repository must not be offered.
	if (chk && (chk.model != dev.display || chk.model_source != dev.source ||
	            chk.source != check_source(cfg, dev)))
		chk = null;

	let img = chk?.release?.image;

	if (!chk?.release)
		update = 'unchecked';
	else if (img?.parsed) {
		update = compare(fw, img.parsed);

		if (update == 'available' && img.parsed.revision == cfg.ignore)
			update = 'ignored';
	}

	return {
		firmware: fw,
		auto_check: cfg.auto_check,
		device_match: cfg.device_match,
		model: dev.display,
		model_source: dev.source,
		edition: dev.edition,
		default_repo: dev.repo,
		ignore: cfg.ignore,
		checked: chk?.time,
		error: chk?.error,
		notice: chk?.notice,
		only_tests: chk?.only_tests,
		release: chk?.release,
		update,
		download: download_state()
	};
}

function free_tmp_bytes() {
	let p = fs.popen('df -k /tmp 2>/dev/null', 'r');
	let out = p ? p.read('all') : '';

	p?.close();

	let m = match(out, /\n\S+\s+[0-9]+\s+[0-9]+\s+([0-9]+)/);

	return m ? +m[1] * 1024 : null;
}

function sha256(path) {
	let p = fs.popen('sha256sum ' + shell_quote(path), 'r');
	let out = p ? p.read('all') : '';

	p?.close();

	return match(out, /^[0-9a-f]{64}/)?.[0];
}

function download() {
	let cfg = config();
	let dev = device_model(cfg);
	let img = read_json(CHECK_FILE)?.release?.image;
	let cur = download_state();

	if (cur.state == 'downloading' || cur.state == 'verifying')
		return 'A download is already running';

	if (!img?.url || !img?.sha256)
		return 'The latest release has no image with a version and a SHA-256 digest';

	if (!image_fits(img.name, dev))
		return 'The release image does not match this device model';

	if (cur.state == 'ready' && cur.sha256 == img.sha256)
		return null;

	fs.unlink(IMAGE);
	fs.unlink(IMAGE + '.part');

	// sysupgrade needs room in RAM next to the image as well.
	let free = free_tmp_bytes();

	if (free != null && free < img.size + 16 * 1024 * 1024) {
		let err = sprintf('Not enough free memory: the image needs %d MiB, %d MiB are free',
			img.size / 1048576 + 16, free / 1048576);

		write_json(DOWNLOAD_FILE, { state: 'failed', error: err });

		return err;
	}

	// readfile runs in this process, so /proc/self is the download itself.
	let st = {
		state: 'downloading',
		pid: +split(fs.readfile('/proc/self/stat') || '', ' ')[0] || null,
		revision: img.parsed.revision,
		name: img.name,
		size: img.size,
		sha256: img.sha256,
		started: time()
	};

	write_json(DOWNLOAD_FILE, st);

	let err = curl(cfg, [ '--connect-timeout', '15', '--retry', '2',
		'--speed-limit', '1024', '--speed-time', '60',
		'-o', IMAGE + '.part', (cfg.mirror || '') + img.url ]);

	if (!err) {
		st.state = 'verifying';
		write_json(DOWNLOAD_FILE, st);

		if (sha256(IMAGE + '.part') != img.sha256)
			err = 'The SHA-256 of the downloaded image does not match the release';
	}

	if (err) {
		fs.unlink(IMAGE + '.part');
		write_json(DOWNLOAD_FILE, { ...st, state: 'failed', pid: null, error: err });

		return err;
	}

	fs.rename(IMAGE + '.part', IMAGE);
	write_json(DOWNLOAD_FILE, { ...st, state: 'ready', pid: null, finished: time() });

	return null;
}

function cancel() {
	let st = download_state();

	if (st.state != 'downloading' && st.state != 'verifying')
		return 'No download is running';

	// The rpcd plugin starts the download in a session of its own: stop curl too.
	if (system([ 'kill', '-TERM', '-' + st.pid ]) != 0)
		system([ 'kill', '-TERM', '' + st.pid ]);

	fs.unlink(IMAGE + '.part');
	write_json(DOWNLOAD_FILE, { state: 'none' });

	return null;
}

// The image must still be the one the release names, and sysupgrade must accept it.
function verify() {
	let dev = device_model(config());
	let st = download_state();

	if (st.state != 'ready')
		return 'No downloaded image';

	if (st.name && !image_fits(st.name, dev))
		return 'The downloaded image does not match this device model';

	if (sha256(IMAGE) != st.sha256)
		return 'The downloaded image has changed since it was verified';

	if (system([ '/sbin/sysupgrade', '--test', IMAGE ]) != 0)
		return 'sysupgrade does not accept the image';

	return null;
}

function upgrade(keep) {
	let err = verify();

	if (err)
		return err;

	let argv = [ '/sbin/sysupgrade' ];

	if (!keep)
		push(argv, '-n');

	push(argv, IMAGE);

	return (system(argv) == 0) ? null : 'sysupgrade failed';
}

function ignore(rev) {
	let c = uci.cursor();

	if (rev)
		c.set('fwupdate', 'main', 'ignore', rev);
	else
		c.delete('fwupdate', 'main', 'ignore');

	c.commit('fwupdate');

	return null;
}

// Check a few minutes after the start and then once a day, at a time that
// differs from router to router. A check that failed, for example before the
// WAN was up, is repeated after an hour.
function daemon() {
	math.srand(time());
	sleep((300 + math.rand() % 600) * 1000);

	while (true) {
		let last = read_json(CHECK_FILE);
		let due = (last?.time ?? 0) + (last?.error ? RETRY_INTERVAL : CHECK_INTERVAL) - time();

		if (due > 0) {
			sleep((due + math.rand() % 600) * 1000);
			continue;
		}

		if (config().auto_check)
			check();
		else
			sleep(CHECK_INTERVAL * 1000);
	}
}

function result(err) {
	if (err) {
		warn(err, '\n');
		exit(1);
	}

	exit(0);
}

switch (ARGV[0]) {
case 'status':
	print(sprintf('%J\n', status()));
	break;

case 'check': {
	let res = check();

	print(sprintf('%J\n', status()));
	exit(res.error ? 1 : 0);
}

case 'download':
	result(download());

case 'cancel':
	result(cancel());

case 'verify':
	result(verify());

case 'upgrade':
	result(upgrade(ARGV[1] != '-n'));

case 'ignore':
	result(ignore(ARGV[1]));

case 'daemon':
	daemon();
	break;

default:
	warn('usage: fwupdate status|check|download|cancel|verify|upgrade [-n]|ignore [revision]|daemon\n');
	exit(2);
}
