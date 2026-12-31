#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// From the repository root: ucode scripts/diagnostics/tests/test_fttr_traffic.uc
// Run the unmodified program in memory with a fake bus, clock and console.
'use strict';

const run = loadstring(require('fs').readfile(sourcepath(0, true) + '/../fttr-traffic.uc'));
const report = print;
let cases = 0;

function check(args, scenario, error, reads) {
	let now = 100000, id = int(args[0], 10), status = 0, stats = 0, connects = 0;
	let stdout = '', stderr = '', code = 0, bad = false;
	let mode = scenario === 'lag' ? 'hw' : 'static';
	let secret = 'DO_NOT_PRINT';
	if (scenario === 'tick') now += 950;
	function call(name, method, arg) {
		if (name !== 'zte.fttr')
			bad = true;
		if (method === 'status') {
			let row = {
				onu_id: id, online: true, uptime_s: now / 1000 - 95,
				sn: secret, alias: secret, loid: secret, mgmt_mac: secret,
				state: 'OMCI_SYNCED', service_open: true
			};
			let s = { dba_mode_active: mode, onus: [{ onu_id: 7, sn: 'other' }, row] };
			status++;
			if (scenario === 'unknown') {
				s.dba_mode_active = secret;
				row.state = secret;
				row.service_open = secret;
			}
			if (scenario === 'tick')
				now += 150;
			if (status === 1) {
				if (scenario === 'duplicate_id') s.onus[0].onu_id = id;
				if (scenario === 'duplicate_sn') s.onus[0].sn = secret;
				if (scenario === 'missing_sn') row.sn = '   ';
				if (scenario === 'new') row.uptime_s = 0;
				if (scenario === 'no_status') return null;
				if (scenario === 'missing') pop(s.onus);
			}
			if (status === 3) {
				if (scenario === 'offline') row.online = false;
				if (scenario === 'restart') row.uptime_s = 8; // grew from 5, but 10 s passed
				if (scenario === 'no_uptime') delete row.uptime_s;
				if (scenario === 'dba_changed') s.dba_mode_active = 'hw';
				if (scenario === 'service_changed') row.service_open = false;
			}
			if (status === 6 && scenario === 'swapped') row.sn = 'replacement';
			return s;
		}
		if (method !== 'onu_stats' || arg.onu_id !== id || length(keys(arg)) !== 1 ||
		    status !== 2 * stats + 1 || stats >= 3)
			bad = true;
		let i = stats++;
		let row = {
			onu_id: id, extra: secret,
			up_gem_bytes: [9999, 100, 80][i], down_payload_bytes: [999, 50, 20][i],
			down_gem_frames: [100, 9, 0][i],
			tcont: { source: mode === 'hw' ? 'poll' : 'read', omcc_payload_raw: [-16, 4, 10][i] }
		};
		if (scenario === 'lag') row.tcont.omcc_payload_raw = [0, 120, 120][i];
		if (scenario === 'high') row.tcont.omcc_payload_raw = [2147483647, -2147483648, -2147483647][i];
		if (scenario === 'reset') row.tcont.omcc_payload_raw = [800, 0, 8][i];
		if (scenario === 'slow') now += 1800;
		if (i === 1) {
			if (scenario === 'throw') die(secret);
			if (scenario === 'wrong_id') row.onu_id = 7;
			if (scenario === 'no_stats') return null;
			if (scenario === 'no_tcont') delete row.tcont;
			if (scenario === 'mixed') row.tcont.source = 'poll';
			if (scenario === 'malformed') {
				row.up_gem_bytes = secret;
				row.down_payload_bytes = -1;
				row.down_gem_frames = { path: secret };
				row.tcont.omcc_payload_raw = 4294967296;
			}
		}
		return row;
	}
	global.ARGV = args;
	global.require = name => {
		if (name !== 'ubus') bad = true;
		connects++;
		if (scenario === 'unavailable') die(secret);
		return { connect: () => ({ call }) };
	};
	global.clock = mono => {
		if (mono !== true) bad = true;
		return [now / 1000, (now % 1000) * 1000000];
	};
	global.sleep = delay => now += scenario === 'short' ? delay - 1 : delay;
	global.print = (...s) => stdout += join('', s);
	global.warn = (...s) => stderr += join('', s);
	global.exit = c => code = c;
	run();
	let result = json(stdout);
	assert(!bad && stats === reads && connects === (error === 'arguments' ? 0 : 1), scenario);
	assert(index(stdout + stderr, secret) === -1, scenario);
	assert(result.error === error && code === (error ? 1 : 0), scenario);
	if (error)
		assert(length(keys(result)) === 1, scenario);
	else {
		assert(status === 6 && length(result.windows) === 2, scenario);
		if (scenario === 'unknown')
			assert(result.dba === null && result.omci_synced === null && result.service_open === null, scenario);
		else
			assert(result.dba === mode && result.omci_synced === true && result.service_open === true, scenario);
		assert(length(keys(result)) === 4 && length(keys(result.windows[0])) === 6, scenario);
		assert(index(stderr, '第 1 段') >= 0 && index(stderr, '第 2 段') >= 0, scenario);
	}
	cases++;
	return result.windows;
}

for (let args in [[], [''], ['00'], ['1.5'], ['+1'], ['-1'], ['16'], ['0x1'], ['1\n'],
                  ['0', '0'], ['0', '13'], ['0', 'abc'], ['1', '2', '3']])
	check(args, 'arguments', 'arguments', 0);

let w = check(['0'], 'normal', null, 3);
assert(w[0].elapsed_ms === 10000 && w[1].elapsed_ms === 10000);
assert(w[0].up_gem_bytes === 100 && w[1].up_gem_bytes === 80);
assert(w[0].down_payload_bytes === 50 && w[1].down_payload_bytes === 20);
assert(w[0].down_gem_frames === 9 && w[1].down_gem_frames === 0);
assert(w[0].omcc_delta_bytes === 20 && w[1].omcc_delta_bytes === 6);
assert(w[0].up_non_omcc_est_bytes === 80 && w[1].up_non_omcc_est_bytes === 74);
w = check(['15', '1'], 'high', null, 3);
assert(w[0].elapsed_ms === 1000 && w[0].omcc_delta_bytes === 1);
w = check(['0', '12'], 'lag', null, 3);
assert(w[0].elapsed_ms === 12000 && w[0].omcc_delta_bytes === 120 && w[0].up_non_omcc_est_bytes === null);
assert(w[1].omcc_delta_bytes === 0 && w[1].up_non_omcc_est_bytes === 80);
w = check(['0'], 'reset', null, 3);
assert(w[0].omcc_delta_bytes === null && w[1].omcc_delta_bytes === 8);
for (let scenario in ['no_tcont', 'mixed', 'unknown', 'malformed']) {
	w = check(['0'], scenario, null, 3);
	for (let row in w)
		assert(row.omcc_delta_bytes === null && row.up_non_omcc_est_bytes === null);
}
assert(w[0].up_gem_bytes === null && w[0].down_payload_bytes === null && w[0].down_gem_frames === null);
check(['0'], 'tick', null, 3);
check(['0'], 'short', 'timing_invalid', 2);
check(['0'], 'slow', 'timing_invalid', 2);
check(['0'], 'unavailable', 'unavailable', 0);
check(['0'], 'no_status', 'status_unavailable', 0);
for (let scenario in ['duplicate_id', 'missing'])
	check(['0'], scenario, 'target_unavailable', 0);
for (let scenario in ['duplicate_sn', 'missing_sn', 'new'])
	check(['0'], scenario, 'session_unverified', 0);
for (let scenario in ['no_uptime', 'offline'])
	check(['0'], scenario, 'session_unverified', 1);
for (let scenario in ['restart', 'dba_changed', 'service_changed'])
	check(['0'], scenario, 'session_changed', 1);
check(['0'], 'swapped', 'session_changed', 3);
for (let scenario in ['no_stats', 'wrong_id'])
	check(['0'], scenario, 'stats_unavailable', 2);
check(['0'], 'throw', 'unavailable', 2);
report('fttr-traffic: ', cases, ' cases passed\n');
