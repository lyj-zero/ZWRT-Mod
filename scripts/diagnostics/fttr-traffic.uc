#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode fttr-traffic.uc ONU-ID [seconds per window]
// Only status and the selected ONU's read-to-clear onu_stats. No files.
'use strict';

const MOD = 4294967296;
let error = 'unavailable';

function stop(reason) {
	error = reason;
	die('stop');
}

function number(s, lo, hi) {
	let n = int(s, 10);
	if (type(n) !== 'int' || n < lo || n > hi || sprintf('%d', n) !== s)
		stop('arguments');
	return n;
}

function ms() {
	let t = clock(true);
	return t[0] * 1000 + t[1] / 1000000;
}

// ubus decodes the OMCC u32 as signed, but GEM counters arrive in u64s.
function counter(n, signed) {
	if (type(n) !== 'int' || n >= MOD || n < (signed ? -2147483648 : 0))
		return null;
	return n < 0 ? n + MOD : n;
}

// Bracket every destructive read. Intersect possible registration seconds
// (the daemon and clock(true) use CLOCK_MONOTONIC) even across a second tick.
function verify(bus, id, session) {
	let start = clock(true)[0];
	let s = bus.call('zte.fttr', 'status', {});
	let end = clock(true)[0];
	if (type(s?.onus) !== 'array')
		stop('status_unavailable');
	let rows = filter(s.onus, o => o?.onu_id === id);
	if (length(rows) !== 1)
		stop('target_unavailable');
	let o = rows[0];
	if (o.online !== true || type(o.sn) !== 'string' || !length(trim(o.sn)) ||
	    length(filter(s.onus, row => row?.sn === o.sn)) !== 1 ||
	    counter(o.uptime_s) === null || o.uptime_s < 1 || o.uptime_s > end)
		stop('session_unverified');
	if (!session.sn) {
		session.sn = o.sn;
		session.lo = start - o.uptime_s;
		session.hi = end - o.uptime_s;
		session.mode = s.dba_mode_active;
		session.state = o.state;
		session.open = o.service_open;
	}
	session.lo = max(session.lo, start - o.uptime_s);
	session.hi = min(session.hi, end - o.uptime_s);
	if (session.sn !== o.sn || session.lo > session.hi ||
	    session.mode !== s.dba_mode_active || session.state !== o.state ||
	    session.open !== o.service_open)
		stop('session_changed');
}

function sample(bus, id, session) {
	verify(bus, id, session);
	let start = ms();
	let r = bus.call('zte.fttr', 'onu_stats', { onu_id: id });
	let end = ms();
	if (r?.onu_id !== id)
		stop('stats_unavailable');
	verify(bus, id, session);
	let src = session.mode === 'hw' ? 'poll' : session.mode === 'static' ? 'read' : null;
	return {
		start, end,
		up: counter(r.up_gem_bytes),
		down: counter(r.down_payload_bytes),
		frames: counter(r.down_gem_frames),
		omcc: src && src === r.tcont?.source ? counter(r.tcont.omcc_payload_raw, true) : null
	};
}

function window(a, b, seconds) {
	// 32-bit byte counters can wrap in ~13.8 s at 2.488 Gbit/s.
	let span = b.end - a.start;
	if (b.start - a.end < seconds * 1000 || span > 13000)
		stop('timing_invalid');
	let delta = null;
	if (a.omcc !== null && b.omcc !== null) {
		delta = (b.omcc - a.omcc + MOD) % MOD;
		if (delta > span * 312500) // impossible at line rate, e.g. counter reset
			delta = null;
	}
	// These are read-to-clear, not differences. Require both endpoints.
	let up = a.up === null ? null : b.up;
	return {
		elapsed_ms: b.end - a.end,
		up_gem_bytes: up,
		down_payload_bytes: a.down === null ? null : b.down,
		down_gem_frames: a.frames === null ? null : b.frames,
		omcc_delta_bytes: delta,
		up_non_omcc_est_bytes: up !== null && delta !== null && up >= delta ? up - delta : null
	};
}

function main(args) {
	if (length(args) < 1 || length(args) > 2)
		stop('arguments');
	let id = number(args[0], 0, 15);
	let seconds = length(args) === 2 ? number(args[1], 1, 12) : 10;
	let bus = require('ubus').connect(null, 3);
	let session = {}, windows = [];
	warn('仅对目标读取统计，GEM 等计数读后清零。其他读取者会使结果失真。硬件 DBA 的 OMCC 来自上次轮询，可能滞后。\n');
	warn('上行 GEM 含帧头。非 OMCC 估算不能证明客户能上网。缺值、异常增量或负差记为 null。\n');
	let prev = sample(bus, id, session); // drain once
	for (let i = 0; i < 2; i++) {
		warn(i ? '第 2 段，请让终端尝试联网。\n' : '第 1 段，请保持终端空闲。\n');
		sleep(seconds * 1000);
		let next = sample(bus, id, session);
		push(windows, window(prev, next, seconds));
		prev = next;
	}
	return {
		omci_synced: session.state === 'OMCI_SYNCED' ? true : session.state === 'O5_OPERATION' ? false : null,
		service_open: type(session.open) === 'bool' ? session.open : null,
		dba: session.mode === 'hw' ? 'hw' : session.mode === 'static' ? 'static' : null,
		windows
	};
}

try {
	print(main(ARGV), '\n');
} catch (e) {
	if (error === 'arguments')
		warn('参数为 ONU-ID (0..15) [每段秒数 (1..12，默认 10)]\n');
	print({ error }, '\n');
	exit(1);
}
