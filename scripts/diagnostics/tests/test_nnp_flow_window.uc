#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode scripts/diagnostics/tests/test_nnp_flow_window.uc
'use strict';

const run = loadstring(require('fs').readfile(sourcepath(0, true) + '/../nnp-flow-window.uc'));
const report = print;
const secret = 'SECRET_SERIAL_91';
const header = 'version=1 retry_unit=ms directions=original,reply\n';
const args5 = ['46171'];
let cases = 0;
const directional = ['removed', 'reverse_removed', 'quarantined', 'removed_teardown',
                     'removed_first', 'removed_last', 'quarantined_dying'];

function check(scenario, expected, args) {
	let client = '192.0.2.10', server = '198.51.100.20', family = 2;
	if (scenario === 'ipv6') {
		client = '2001:db8::1'; server = '2001:db8::2'; family = 10;
	}
	const nat = '203.0.113.30', mac = '02:0a:0b:0c:0d:0e';
	let step = 0, reads = 0, inputs = 0, code = 0, stdout = '', stderr = '', bad = false;
	function input(mode) {
		inputs++;
		if (mode !== 'line') bad = true;
		if (scenario === 'input') return secret + ' ' + server + '\n';
		if (scenario === 'ipv6') return '2001:db8:0:0:0:0:0:1\t' + server + '\n';
		return client + ' ' + server + '\n';
	}
	function read(path, limit) {
		reads++;
		if (path === '/sys/kernel/debug/nnp/ft_stats') {
			if (limit !== 65537) bad = true;
			if (scenario === 'nostats') die(secret);
			if (scenario === 'off') return 'enabled=0 state=uninitialized\n';
			let s = 'ddr_tier=0\nenabled=1 gen4=1 epoch=1 smmu_err=3 stat_pkts=42 stat_bytes=4294967298 stat_err=1 stat_priv=0\nstat_raw0=' + secret + '\n';
			if (!step || scenario === 'idle') return s;
			if (scenario === 'counter') return replace(s, 'stat_err=1', 'stat_err=' + secret);
			if (scenario === 'reset') return replace(s, 'gen4=1', 'gen4=2');
			if (scenario === 'backward') return replace(s, 'smmu_err=3', 'smmu_err=2');
			if (scenario === 'epoch') return replace(s, 'epoch=1', 'epoch=2');
			if (scenario === 'dup_counter') return replace(s, 'stat_err=1', 'stat_err=1 stat_err=1');
			return replace(replace(s, '42 ', '46 '), '4294967298', '4294967998');
		}
		if (path !== '/proc/net/nf_flowtable_hw' || limit !== 2097153) bad = true;
		if (scenario === 'throw') die(secret);
		if (scenario === 'absent') return header;
		let a = 'priority=0 dir=original iif=9 family=' + family + ' proto=6 src=' + client + ' dst=' + server + ' sport=45671 dport=46171';
		let b = 'priority=0 dir=reply iif=7 family=' + family + ' proto=6 src=' + server + ' dst=' + client + ' sport=46171 dport=45671';
		let tail = step || scenario === 'steady' || (scenario in directional) ? ' hw_mask=3 state=installed errno=0' : ' hw_mask=0 state=retry errno=-22';
		tail += ' stats_errno=-11 attempts=3 failures=0 retry_ms=0 pending=0 dying=0 closing=0 teardown=0 reason="' + secret + ' ' + mac + ' errno=-23"\n';
		a += tail; b += tail;
		if ((scenario in directional) && !(scenario === 'removed_first' && step) &&
		    !(scenario === 'removed_last' && !step)) {
			if (scenario === 'reverse_removed') {
				a = replace(a, 'hw_mask=3', 'hw_mask=1');
				b = replace(replace(b, 'hw_mask=3', 'hw_mask=1'), 'installed', 'removed');
			}
			else if (scenario in ['quarantined', 'quarantined_dying'])
				a = replace(a, 'installed errno=0', 'quarantined errno=-5');
			else {
				a = replace(replace(a, 'hw_mask=3', 'hw_mask=2'), 'installed', 'removed');
				b = replace(b, 'hw_mask=3', 'hw_mask=2');
			}
			if (scenario === 'removed_teardown') {
				a = replace(a, 'teardown=0', 'teardown=1');
				b = replace(b, 'teardown=0', 'teardown=1');
			}
			if (scenario === 'quarantined_dying') a = replace(a, 'dying=0', 'dying=1');
		}
		if (scenario === 'nat' || (step && scenario === 'remap')) b = replace(b, client, nat);
		if (scenario === 'bad_reply') b = replace(b, 'sport=46171', 'sport=46172');
		if (scenario === 'other_client') a = replace(a, client, nat);
		if (scenario === 'other_server') return header + replace(a, server, nat) + replace(b, server, nat);
		if (scenario === 'udp') return header + replace(a, 'proto=6', 'proto=17') + replace(b, 'proto=6', 'proto=17');
		if (scenario === 'duplicate') return header + a+b + a+b;
		if (scenario === 'one') return header + a;
		if (scenario === 'vanished' && step) return header;
		if (scenario === 'truncated') return header + a + substr(b, 0, length(b)-1);
		if (scenario === 'inactive') a = replace(a, 'closing=0', 'closing=1');
		if (scenario === 'pending') a = replace(a, 'pending=0', 'pending=1');
		if (scenario === 'missing') b = replace(b, ' stats_errno=-11', '');
		if (scenario === 'mask' && step) b = replace(b, 'hw_mask=3', 'hw_mask=2');
		if (scenario === 'state' && step) a = replace(a, 'installed', secret);
		if (scenario === 'errno') a = replace(a, 'errno=-22', 'errno=-22' + secret);
		if (scenario === 'reused' && step) b = replace(b, 'attempts=3', 'attempts=1');
		if (scenario === 'changed' && step) return header + replace(a, '45671', '45672') + replace(b, '45671', '45672');
		return header + a+b;
	}

	global.ARGV = args === null ? args5 : args;
	global.require = name => {
		if (name !== 'fs') bad = true;
		return { readfile: read, stdin: { read: input } };
	};
	global.sleep = ms => {
		if (ms !== (length(global.ARGV) === 2 ? int(global.ARGV[1])*1000 : 5000)) bad = true;
		step++;
	};
	global.print = (...s) => stdout += join('', s);
	global.warn = (...s) => stderr += join('', s);
	global.exit = c => code = c;
	run();
	const d = json(stdout);
	assert(!bad && !length(stderr), scenario);
	for (let s in [secret, client, server, nat, mac, '45671', '46171', 'reason', 'priority', '4294967298'])
		assert(index(stdout, s) < 0, scenario);
	assert(inputs === (scenario === 'invalid' ? 0 : 1), scenario);
	if (expected === 'arguments' || expected === 'unavailable') {
		assert(code === 1 && d.error === expected && length(keys(d)) === 1, scenario);
		if (expected === 'arguments') assert(!reads && !step, scenario);
	}
	else {
		assert(!code && step === 1 && reads === 4 && d.observation === expected, scenario);
		if (expected in ['same_tuple', 'nat_or_asymmetric', 'pending']) {
			const stable = scenario in ['steady', 'removed', 'reverse_removed', 'quarantined'];
			assert(d.hw_changed === !stable && length(keys(d)) === 6, scenario);
			for (let pair in [d.first, d.last]) {
				assert(length(keys(pair)) === 2, scenario);
				for (let r in [pair.original, pair.reply])
					assert(length(keys(r)) === 4 && r.stats_errno === -11, scenario);
			}
			if (!(scenario in directional)) {
				if (!stable) assert(d.first.original.state === 'retry' && d.first.original.errno === -22 && d.first.original.hw_mask === 0, scenario);
				assert(d.last.reply.state === 'installed' && d.last.reply.errno === 0 && d.last.reply.hw_mask === 3, scenario);
			}
		}
		else assert(length(keys(d)) === 1, scenario);
	}
	cases++;
	return d;
}

for (let args in [[], ['0'], ['65536'], ['-1'], ['5x'], ['1','2'], ['1','11'], ['1','5','1']])
	check('invalid', 'arguments', args);
check('input', 'arguments');
for (let name in ['missing', 'throw', 'state', 'errno']) check(name, 'unavailable');
for (let name in ['other_server', 'absent', 'udp', 'vanished']) check(name, 'not_seen');
for (let name in ['bad_reply', 'other_client']) check(name, 'asymmetric_or_ambiguous');
for (let name in ['changed', 'reused', 'remap']) check(name, 'changed');
check('mask', 'inconsistent');
check('duplicate', 'ambiguous');
check('one', 'incomplete');
check('truncated', 'unreadable');
check('steady', 'same_tuple');
for (let name in ['inactive', 'removed_teardown', 'quarantined_dying']) check(name, 'inactive');
for (let name in ['removed', 'reverse_removed', 'quarantined', 'removed_first', 'removed_last']) {
	const d = check(name, 'same_tuple');
	assert(d.activity === 'not_compared' && d.global_delta === null, name);
	for (let i = 0; i < 2; i++) {
		const pair = i ? d.last : d.first;
		const normal = (name === 'removed_first' && i === 1) || (name === 'removed_last' && i === 0);
		const reverse = name === 'reverse_removed', quarantine = name === 'quarantined';
		const mask = normal || quarantine ? 3 : (reverse ? 1 : 2);
		assert(pair.original.hw_mask === mask && pair.reply.hw_mask === mask, name);
		assert(pair.original.state === (normal || reverse ? 'installed' : (quarantine ? 'quarantined' : 'removed')), name);
		assert(pair.original.errno === (quarantine ? -5 : 0), name);
		assert(pair.reply.state === (reverse ? 'removed' : 'installed'), name);
	}
}
for (let name in ['nat', 'pending']) {
	let d = check(name, name === 'nat' ? 'nat_or_asymmetric' : 'pending');
	assert(d.activity === 'not_compared' && d.global_delta === null);
}
for (let name in ['off', 'nostats', 'counter', 'dup_counter', 'reset', 'backward', 'epoch']) {
	let d = check(name, 'same_tuple');
	assert(d.activity === ((name in ['reset', 'backward', 'epoch']) ? 'reset' : 'unavailable') && d.global_delta === null);
}
assert(check('idle', 'same_tuple').activity === 'no_traffic_delta');
for (let name in ['ipv4', 'ipv6']) {
	const d = check(name, 'same_tuple', ['46171', name === 'ipv4' ? '3' : '10']);
	assert(d.activity === 'global_activity' && length(keys(d.global_delta)) === 4);
	assert(d.global_delta.stat_pkts === 4 && d.global_delta.stat_bytes === 700 &&
	       d.global_delta.smmu_err === 0 && d.global_delta.stat_err === 0);
}
report('nnp-flow-window: ', cases, ' synthetic cases passed\n');
