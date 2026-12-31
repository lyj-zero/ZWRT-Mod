#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode nnp-flow-window.uc TCP-PORT [seconds] < one line: CLIENT-IP SERVER-IP
// nf_flowtable_hw v1 has adjacent directions but no connection generation ID.
'use strict';

const header = 'version=1 retry_unit=ms directions=original,reply';
const fields = split('priority dir iif family proto src dst sport dport hw_mask state errno stats_errno attempts failures retry_ms pending dying closing teardown', ' ');
const counters = ['stat_pkts', 'stat_bytes', 'stat_err', 'smmu_err'];
let error = 'arguments';

function number(s, minval, maxval) {
	const n = int(s, 10);
	if (type(n) !== 'int' || n < minval || n > maxval || sprintf('%d', n) !== s)
		die('invalid');
	return n;
}

function address(s, family) {
	const a = iptoarr(s);
	if (!match(s, /^[0-9a-fA-F:.]{2,45}$/) ||
	    (length(a) !== 4 && length(a) !== 16) ||
	    (family && family !== (length(a) === 4 ? '2' : '10')))
		die('address');
	return join('.', a);
}

function row(line, dir) {
	// Ignore the kernel's escaped free text, even if it contains field names.
	const end = index(line, ' reason="');
	if (end < 0 || substr(line, -1) !== '"')
		die('format');
	const tokens = split(substr(line, 0, end), ' ');
	let r = {};
	if (length(tokens) !== length(fields))
		die('fields');
	for (let i = 0; i < length(fields); i++) {
		const key = fields[i], at = length(key) + 1;
		if (substr(tokens[i], 0, at) !== key + '=')
			die('field');
		r[key] = substr(tokens[i], at);
	}
	if (r.dir !== dir || !(r.family in ['2', '10']))
		die('direction');
	r.hw_mask = number(r.hw_mask, 0, 3);
	r.proto = number(r.proto, 0, 255);
	return r;
}

function status(r) {
	if (!(r.state in ['installed', 'retry', 'unsupported', 'removed', 'quarantined', 'untried', 'disabled']))
		die('state');
	return { state: r.state, errno: number(r.errno, -4095, 0),
	         stats_errno: number(r.stats_errno, -4095, 0), hw_mask: r.hw_mask };
}

function identity(r) {
	for (let k in ['pending', 'dying', 'closing', 'teardown'])
		number(r[k], 0, 1);
	return join('/', [number(r.priority, -2147483648, 2147483647), number(r.iif, 1, 2147483647),
	                  r.family, r.src, r.dst, r.sport, r.dport]);
}

function snapshot(fs, target, port) {
	const raw = fs.readfile('/proc/net/nf_flowtable_hw', 2097153);
	if (type(raw) !== 'string' || length(raw) > 2097152 || substr(raw, -1) !== '\n')
		return { issue: 'unreadable' };
	const lines = split(substr(raw, 0, length(raw)-1), '\n');
	if (lines[0] !== header || length(lines) % 2 !== 1)
		return { issue: 'incomplete' };
	let hit = null;
	for (let i = 1; i < length(lines); i += 2) {
		const a = row(lines[i], 'original'), b = row(lines[i+1], 'reply');
		if (a.proto !== b.proto || a.family !== b.family || a.priority !== b.priority || a.hw_mask !== b.hw_mask)
			return { issue: 'inconsistent' };
		if (a.proto !== 6)
			continue;
		for (let r in [a, b]) {
			r.sport = number(r.sport, 1, 65535);
			r.dport = number(r.dport, 1, 65535);
			r.src = address(r.src, r.family);
			r.dst = address(r.dst, r.family);
		}
		const orig = a.src === target[0] && a.dst === target[1] && a.dport === port;
		const back = b.src === target[1] && b.sport === port;
		if (!orig && !back)
			continue;
		if (!orig || !back || hit)
			return { issue: hit ? 'ambiguous' : 'asymmetric_or_ambiguous' };
		hit = {
			key: identity(a) + '/' + identity(b),
			asymmetric: a.src !== b.dst || a.sport !== b.dport,
			pending: a.pending === '1' || b.pending === '1',
			// A single direction can fall back while its peer stays installed.
			restricted: (a.state in ['removed', 'quarantined']) ||
			            (b.state in ['removed', 'quarantined']),
			rows: { original: status(a), reply: status(b) },
			attempts: [number(a.attempts, 0, 4294967295), number(b.attempts, 0, 4294967295)]
		};
		for (let r in [a, b])
			if (r.dying === '1' || r.closing === '1' || r.teardown === '1')
				return { issue: 'inactive' };
	}
	return hit || { issue: 'not_seen' };
}

function counters_read(fs) {
	const raw = fs.readfile('/sys/kernel/debug/nnp/ft_stats', 65537);
	if (type(raw) !== 'string' || length(raw) > 65536 || substr(raw, -1) !== '\n')
		return null;
	let data = {};
	for (let line in split(raw, '\n')) {
		if (index(line, 'enabled=') !== 0)
			continue;
		if (length(keys(data)))
			return null;
		for (let tok in split(line, ' ')) {
			const k = split(tok, '=')[0];
			if (!(k in counters) && !(k in ['enabled', 'gen4', 'epoch']))
				continue;
			if (exists(data, k))
				return null;
			data[k] = number(substr(tok, length(k)+1), 0, 9223372036854775807);
		}
	}
	return data.enabled === 1 && length(keys(data)) === 7 ? data : null;
}

function stats(fs) {
	try { return counters_read(fs); }
	catch (e) { return null; }
}

function main(args) {
	if (length(args) < 1 || length(args) > 2)
		die('arguments');
	const port = number(args[0], 1, 65535);
	const seconds = length(args) === 2 ? number(args[1], 3, 10) : 5;
	const fs = require('fs');
	const line = fs.stdin.read('line');
	if (type(line) !== 'string' || length(line) > 96)
		die('input');
	const pair = split(trim(line), /[ \t]+/);
	if (length(pair) !== 2)
		die('input');
	const target = [address(pair[0]), address(pair[1])];
	if (target[0] === target[1] || length(iptoarr(pair[0])) !== length(iptoarr(pair[1])))
		die('input');

	error = 'unavailable';
	const first = snapshot(fs, target, port), before = stats(fs);
	sleep(1000 * seconds);
	const last = snapshot(fs, target, port), after = stats(fs);
	let scope = first.issue || last.issue;
	if (!scope && (first.key !== last.key || first.attempts[0] > last.attempts[0] ||
	               first.attempts[1] > last.attempts[1]))
		scope = 'changed';
	if (scope)
		return { observation: scope };

	let delta = null, activity = 'unavailable';
	if (first.asymmetric || first.pending || last.pending || first.restricted || last.restricted)
		activity = 'not_compared';
	else if (before && after) {
		activity = 'reset';
		if (before.gen4 === after.gen4 && before.epoch === after.epoch &&
		    !length(filter(counters, k => after[k] < before[k]))) {
			delta = {};
			for (let k in counters)
				delta[k] = after[k] - before[k];
			activity = delta.stat_pkts || delta.stat_bytes ? 'global_activity' : 'no_traffic_delta';
		}
	}
	const hw_changed = first.rows.original.hw_mask !== last.rows.original.hw_mask;
	const observation = first.asymmetric ? 'nat_or_asymmetric' :
	                    (first.pending || last.pending ? 'pending' : 'same_tuple');
	return { observation, first: first.rows, last: last.rows, hw_changed, activity, global_delta: delta };
}

try {
	print(main(ARGV), '\n');
} catch (e) {
	print({ error }, '\n');
	exit(1);
}
