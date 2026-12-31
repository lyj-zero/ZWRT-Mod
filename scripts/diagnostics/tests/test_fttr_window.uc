#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode scripts/diagnostics/tests/test_fttr_window.uc
'use strict';

const run = loadstring(require('fs').readfile(sourcepath(0, true) + '/../fttr-window.uc'));
const report = print;
let cases = 0;

function check(args, scenario, error) {
	let secret = 'NOT_FOR_OUTPUT';
	let now = 100000, i = -1, calls = 0, bad = false, code = 0, stdout = '', stderr = '';
	let id = int(args[0], 10);
	function status(name, method, params) {
		if (name !== 'zte.fttr' || method !== 'status' || length(keys(params)))
			bad = true;
		i++;
		if (i > 140 || scenario === 'throw')
			die(secret);
		if (scenario === 'missing')
			return null;
		let o = {
			onu_id: id, online: true, sn: secret, loid: secret, mgmt_mac: secret,
			alias: secret, uptime_s: i, auth_state: 'ok', omci_model: 'stock',
			state: i < 2 ? 'O5_OPERATION' : 'OMCI_SYNCED', service_open: i >= 2
		};
		if (i >= 4)
			o.mib_data_sync = i < 8 ? 23 : 0;
		let s = { onus: [o], online_count: 1, relocks: 0, hw_upstream_active: false };
		if (scenario === 'wait' && i < 3) s.onus = [];
		if (scenario === 'absent') o.online = false;
		if (scenario === 'gap' && i === 2) s.onus = [];
		if (scenario === 'gap' && i === 3) o.online = false;
		if (scenario === 'restart' && i === 3) o.uptime_s = 0;
		if (scenario === 'reused' && i === 4) o.sn += 'changed';
		if (scenario === 'malformed') push(s.onus, secret);
		if (scenario === 'waiting_reuse' || scenario === 'waiting_same') {
			o.online = i >= 2;
			if (i === 1) s.onus = [];
			if (i >= 2 && scenario === 'waiting_reuse') o.sn += 'changed';
		}
		if (scenario === 'empty_name') o.sn = '';
		if (scenario === 'duplicate_id') push(s.onus, { onu_id: id, sn: 'other' });
		if (scenario === 'duplicate_sn') push(s.onus, { onu_id: 1, sn: secret });
		if (scenario === 'shared') {
			push(s.onus, { onu_id: 1, sn: 'other', online: true });
			s.online_count = 2;
		}
		if (scenario === 'unknown') {
			o.state = o.auth_state = o.omci_model = o.service_open = secret;
			o.uptime_s = -1; o.mib_data_sync = 256;
			s.online_count = secret; s.hw_upstream_active = secret; s.relocks = secret;
		}
		return s;
	}
	function read(path) {
		if (path === '/sys/class/net/fttr0/ifindex')
			return scenario === 'recreated' && i >= 2 ? '19\n' : '12\n';
		if (path === '/sys/class/net/fttr0/statistics/tx_packets')
			return sprintf('%d\n', 100 + i);
		if (path !== '/sys/class/net/fttr0/statistics/rx_packets')
			bad = true;
		if (i === 2 && scenario === 'bad') return secret;
		if (i === 2 && scenario === 'reset') return '0\n';
		if (i === 2 && scenario === 'missing_rx') return null;
		return sprintf('%d\n', 4294967292 + min(i, 7) * 4);
	}

	global.ARGV = args;
	global.require = name => {
		calls++;
		if (name === 'fs') return { readfile: read };
		if (name !== 'ubus') bad = true;
		return { connect: () => ({ call: status }) };
	};
	global.clock = mono => {
		if (mono !== true) bad = true;
		return [now / 1000, now % 1000 * 1000000];
	};
	global.sleep = delay => now += delay + (scenario === 'delay' ? 123 : 0);
	global.print = (...s) => stdout += join('', s);
	global.warn = (...s) => stderr += join('', s);
	global.exit = c => code = c;
	run();
	const data = json(stdout);
	assert(!bad && index(stdout + stderr, secret) < 0, scenario);
	assert(calls === (error === 'arguments' ? 0 : 2), scenario);
	if (error)
		assert(code === 1 && data.error === error && length(keys(data)) === 1, scenario);
	else {
		assert(code === 0 && length(keys(data)) === 2, scenario);
		assert(length(data.rows) === 1 + (length(args) < 2 ? 20 : int(args[1])), scenario);
		assert(length(data.columns) === 14 && data.columns[7] === 'mib_last' &&
		       data.columns[11] === 'fttr0_rx_packets' && data.columns[13] === 'interval_ms');
		for (let r in data.rows) assert(length(r) === 14);
	}
	if (scenario === 'absent') assert(i === 90);
	cases++;
	return data.rows;
}

for (let args in [[], ['00'], ['0x1'], ['-1'], ['16'], ['1.5'], ['0','4'], ['0','46'],
                  ['1','5a'], ['1','5','6']])
	check(args, 'invalid', 'arguments');
let rows = check(['0'], 'normal');
assert(rows[0][11] === null && rows[0][12] === null && rows[0][13] === null);
assert(rows[0][3] === 'O5_OPERATION' && rows[0][4] === false && rows[0][7] === null);
assert(rows[4][7] === 23 && rows[7][11] === 4 && rows[8][11] === 0);
assert(rows[8][7] === 0 && rows[8][4] === true && rows[8][3] === 'OMCI_SYNCED');
assert(rows[8][0] === 8000 && rows[8][12] === 1 && rows[8][13] === 1000);
rows = check(['15','5'], 'wait');
assert(rows[0][0] === 0 && rows[0][11] === 4 && rows[0][13] === 1000);
rows = check(['0','45'], 'delay');
assert(rows[45][0] === 50535 && rows[3][13] === 1123);
rows = check(['0'], 'unknown');
for (let j = 2; j <= 10; j++) assert(rows[0][j] === null);
rows = check(['0'], 'gap');
assert(rows[2][1] === null && rows[3][1] === false && rows[4][1] === true);
assert(check(['0'], 'restart')[3][2] === 0);
assert(check(['0'], 'shared')[4][8] === 2);
for (let t in ['bad','missing_rx','reset','recreated']) {
	rows = check(['0'], t);
	assert(rows[2][11] === null && rows[4][11] === 4, t);
	if (t === 'recreated') assert(rows[2][12] === null);
}
check(['0'], 'absent', 'target_not_online');
check(['0'], 'empty_name', 'ambiguous_target');
check(['0'], 'duplicate_sn', 'ambiguous_target');
check(['0'], 'duplicate_id', 'ambiguous_id');
check(['0'], 'reused', 'target_changed');
check(['0'], 'missing', 'status_unavailable');
check(['0'], 'malformed', 'status_unavailable');
check(['0'], 'waiting_reuse', 'target_changed');
assert(check(['0'], 'waiting_same')[0][2] === 2);
check(['0'], 'throw', 'unavailable');
report('fttr-window: ', cases, ' cases passed\n');
