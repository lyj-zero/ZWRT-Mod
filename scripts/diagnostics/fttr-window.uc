#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode fttr-window.uc ONU-ID [seconds after first online sample]
// Run on the FTTR controller. Start before connection to include the first frames.
// Bind the first seen serial privately and stop if this ONU-ID is reassigned.
// fttr0 deltas include all ONUs and control traffic. Compare with a wired ping.
// A missing or reset counter yields null. No read-clear statistics are used.
'use strict';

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
	const t = clock(true);
	return t[0] * 1000 + t[1] / 1000000;
}

function natural(n, limit) {
	return type(n) === 'int' && n >= 0 && n <= limit ? n : null;
}

function flag(x) {
	return type(x) === 'bool' ? x : null;
}

function read_count(fs, path) {
	const raw = fs.readfile('/sys/class/net/fttr0/' + path);
	if (type(raw) !== 'string')
		return null;
	const s = trim(raw);
	if (!match(s, /^[0-9]{1,19}$/))
		return null;
	const n = int(s, 10);
	return n >= 0 && sprintf('%d', n) === s ? n : null;
}

function traffic(fs) {
	const index = read_count(fs, 'ifindex');
	const rx = read_count(fs, 'statistics/rx_packets');
	const tx = read_count(fs, 'statistics/tx_packets');
	if (!index || read_count(fs, 'ifindex') !== index)
		return null;
	return { index, rx, tx };
}

function delta(a, b, field) {
	if (!a || !b || a.index !== b.index || a[field] === null || b[field] === null ||
	    b[field] < a[field])
		return null;
	return b[field] - a[field];
}

function main(args) {
	if (length(args) < 1 || length(args) > 2)
		stop('arguments');
	const id = number(args[0], 0, 15);
	const span = length(args) === 2 ? number(args[1], 5, 45) : 20;
	const fs = require('fs');
	const bus = require('ubus').connect(null, 2);
	const deadline = ms() + 90000;
	let serial = null, start = null, previous = null, last = null;
	let rows = [];
	warn('最多等 90 秒，目标在线后每秒采样。只读状态，不读取会清零的 ONU 统计。\n');
	warn('mib_last 是守护进程上次公布的值。收发包数为整个 fttr0 的相邻读数差，不能单独证明终端联网。\n');

	while (true) {
		const s = bus.call('zte.fttr', 'status', {});
		if (type(s?.onus) !== 'array' || length(s.onus) > 16 ||
		    length(filter(s.onus, o => type(o) !== 'object')))
			stop('status_unavailable');
		const targets = filter(s.onus, o => o?.onu_id === id);
		if (length(targets) > 1)
			stop('ambiguous_id');
		const o = targets[0];
		const sample = traffic(fs);
		const now = ms();
		// An offline entry can be recycled during the wait. Bind on first sight.
		if (o) {
			if (type(o.sn) !== 'string' || !length(trim(o.sn)) ||
			    length(filter(s.onus, other => other?.sn === o.sn)) !== 1)
				stop('ambiguous_target');
			if (serial !== null && serial !== o.sn)
				stop('target_changed');
			serial = o.sn;
			if (start === null && o.online === true)
				start = now;
		}
		if (start !== null) {
			const state = o?.state;
			const auth = o?.auth_state;
			const model = o?.omci_model;
			push(rows, [
				now - start, flag(o?.online), natural(o?.uptime_s, 4294967295),
				state in ['OFFLINE', 'O3_SERIAL', 'O4_RANGING', 'O5_OPERATION',
				          'OMCI_SYNCED', 'ROGUE_ISOLATED'] ? state : null,
				flag(o?.service_open),
				auth in ['pending', 'ok', 'rejected', 'open'] ? auth : null,
				model in ['stock', 'usual'] ? model : null,
				natural(o?.mib_data_sync, 255), natural(s.online_count, 16),
				flag(s.hw_upstream_active), natural(s.relocks, 4294967295),
				delta(previous, sample, 'rx'), delta(previous, sample, 'tx'),
				last === null ? null : now - last
			]);
			if (length(rows) > span)
				break;
		}
		else if (now >= deadline)
			stop('target_not_online');
		// A preceding offline sample may include the very first received frames.
		previous = sample;
		last = now;
		sleep(1000);
	}
	return {
		columns: ['ms', 'online', 'uptime_s', 'state', 'service_open', 'auth', 'model',
		          'mib_last', 'online_count', 'hw_up', 'relocks', 'fttr0_rx_packets', 'fttr0_tx_packets', 'interval_ms'],
		rows
	};
}

try {
	print(main(ARGV), '\n');
} catch (e) {
	if (error === 'arguments')
		warn('参数为 ONU-ID (0..15) [在线后采样秒数 (5..45，默认 20)]\n');
	print({ error }, '\n');
	exit(1);
}
