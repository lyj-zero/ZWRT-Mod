#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// No live device, network, subprocess or real clock.
'use strict';

const run = loadstring(require('fs').readfile(sourcepath(0, true) + '/../gpon-registration.uc'));
const report = print;
const secret = 'SYNTHETIC_PRIVATE_MARKER';
let tests = 0;

function check(scenario, args, error) {
	let stamp = 0, reads = 0, closed = 0, code = 0, bad = false;
	let stdout = '', stderr = '', stop;

	function access(path) {
		if (!(path in ['/sys/module/nnp', '/sys/module/npu_pon']))
			bad = true;
		if (scenario === 'both') return true;
		if (scenario === 'unknown') return false;
		if (scenario === 'during' && reads === 1 && stamp === 0)
			return path === '/sys/module/nnp';
		if (scenario === 'nnp' || (scenario === 'switch' && stamp > 0))
			return path === '/sys/module/nnp';
		return path === '/sys/module/npu_pon';
	}

	function popen(cmd, mode) {
		if (cmd !== 'exec /bin/busybox timeout -s KILL 4 /usr/sbin/zte-ponctl status-json 2>/dev/null' || mode !== 'r')
			bad = true;
		const i = reads++;
		const enabled = scenario === 'churn' ? (i % 2 === 1) : i >= 2;
		let d = {
			present: true, initialized: '1', mode: 'gpon', onu_state_num: i ? 5 : 3,
			rx_los: '0', service_ready: enabled ? '1' : '0', flow_count: enabled ? 3 : 0,
			deactivate_cnt: i ? '21' : '10', disable_sn_cnt: '0', omci_fifo_recoveries: 0,
			o5_stall_recoveries: 0, omci_rx_cnt: '136', omci_tx_cnt: '130',
			loid: secret, sn: secret, regid: secret, onu_id: secret
		};
		if (scenario === 'both' || scenario === 'unknown') bad = true;
		if (scenario === 'off') d.initialized = '0';
		if (scenario === 'missing') d.present = false;
		if (scenario === 'other') d.mode = secret;
		if (scenario === 'null') d.deactivate_cnt = null;
		if (scenario === 'empty_field') d.deactivate_cnt = '';
		if (scenario === 'negative') d.o5_stall_recoveries = -1;
		if (scenario === 'overflow') d.omci_rx_cnt = '4294967296';
		if (scenario === 'too_many') d.flow_count = 33;
		if (scenario === 'invalid') d.service_ready = secret;
		if (scenario === 'boolean') d.rx_los = false;
		if (scenario === 'wrap' && i >= 2) d.deactivate_cnt = '1';
		if (scenario === 'recover' && i === 1) d.omci_fifo_recoveries = 1;
		if (scenario === 'max') d.omci_tx_cnt = '4294967295';
		if (scenario === 'already') {
			d.onu_state_num = 5; d.service_ready = '1'; d.flow_count = 1;
		}
		if (scenario === 'no_flows') d.flow_count = 0;
		if (scenario === 'not_o5') d.onu_state_num = 3;
		function read(limit) {
			if (limit !== 131073) bad = true;
			if (scenario === 'empty') return '';
			if (scenario === 'read') die(secret);
			if (scenario === 'long') {
				let raw = secret;
				while (length(raw) < limit) raw += raw;
				return substr(raw, 0, limit);
			}
			if (scenario === 'garbled' || (scenario === 'gap' && i === 1)) return secret;
			return sprintf('%J', { schema_version: 2, driver: d, serial: secret });
		}
		return { read, close: () => { closed++; return scenario === 'timeout' ? 137 : 0; } };
	}

	global.ARGV = args ?? ['21'];
	global.require = name => {
		if (name !== 'fs') bad = true;
		return { access, popen, stdout: { flush: () => true } };
	};
	global.clock = mono => {
		if (mono !== true) bad = true;
		return [int(stamp / 1000), (stamp % 1000) * 1000000];
	};
	global.signal = (sig, fn) => { if (sig === 'TERM') stop = fn; };
	global.sleep = ms => {
		if (ms < 1 || ms > 10000 || stamp > 43200000) die(secret);
		stamp += ms;
		if (scenario === 'stop') stop();
	};
	global.print = (...s) => stdout += join('', s);
	global.warn = (...s) => stderr += join('', s);
	global.exit = c => code = c;
	run();
	assert(!bad && reads === closed && !length(stderr), scenario);
	for (let s in [secret, 'onu_id', 'loid', 'serial', 'regid', 'schema_version'])
		assert(index(stdout, s) < 0, scenario);
	let rows = map(split(trim(stdout), '\n'), s => json(s));
	assert(length(rows) <= 33, scenario);
	const summary = pop(rows);
	if (error === 'arguments')
		assert(code === 1 && summary.reason === error && !reads && !stamp, scenario);
	else if (error) {
		assert(code === 1 && summary.failed && summary.stats.errors === 3, scenario);
		assert(summary.stats.last_valid === null && summary.stats.last_error.reason === error, scenario);
	}
	else
		assert(code === 0 && !summary.failed && summary.event === 'summary', scenario);
	tests++;
	return summary;
}

for (let args in [['0'], ['01'], ['1.0'], ['-1'], ['43201'], [secret], ['1', '2']])
	check('arguments', args, 'arguments');
for (let x in ['null','empty_field','negative','overflow','too_many','invalid','boolean'])
	check(x, null, 'fields');
for (let x in ['both','unknown']) check(x, null, 'module');
for (let x in ['read','timeout']) check(x, null, 'command');
for (let x in ['off','missing']) check(x, null, 'inactive');
check('other', null, 'mode');
check('long', null, 'oversize');
check('garbled', null, 'schema');
check('empty', null, 'empty');
let r = check('legacy').stats;
assert(r.valid === 3 && r.ready_edges === 1 && r.lost_edges === 0);
assert(r.latest_transition.previous.deact === 21 && r.latest_transition.previous.ready === 0);
assert(r.first_configured.current.flows === 3 && r.last_valid.module === 'npu_pon');
assert(check('nnp').stats.last_valid.module === 'nnp');
assert(check('max').stats.last_valid.omci_tx === 4294967295);
assert(check('already').stats.first_configured.previous === null);
for (let x in ['no_flows', 'not_o5']) assert(check(x).stats.first_configured === null);
for (let x in ['wrap', 'recover', 'switch']) assert(check(x).stats.breaks === 1);
r = check('during').stats;
assert(r.errors === 1 && r.last_error.reason === 'module');
r = check('gap').stats;
assert(r.errors === 1 && !r.ready_edges && r.first_configured.previous === null);
r = check('churn', ['801']).stats;
assert(r.ready_edges === 40 && r.lost_edges === 40 && r.omitted === 49);
assert(r.latest_transition.event === 'lost' && r.latest_transition.current.ms === 800000);
assert(check('short', ['1']).elapsed_ms === 1000);
assert(check('stop', []).interrupted);
report('gpon-registration: ', tests, ' cases passed\n');
