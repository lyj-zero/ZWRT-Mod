#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode -S scripts/diagnostics/tests/test_fttr_path.uc. All replies are artificial. No real ubus import.
'use strict';

const source = require('fs').readfile(sourcepath(0, true) + '/../fttr-path.uc');
assert(type(source) === 'string' && length(source) > 0);
const run = loadstring(source);
const report = print;
let cases = 0;

// Independently specified response payloads in network byte order. The
// synthetic NNI data GEM varies with the target. No captured packets.
function fixture(stock, gem) {
	let g = sprintf('%04x', gem);
	return {
		'47/257':   [0xf000, (stock ? '00010105' : '00014005') + g],
		'47/41217': [0xf000, stock ? '0001a10b0501' : '0001200b0101'],
		'47/8449':  [0xf000, '000101010101'],
		'47/8450':  [0xf000, '000102010102'],
		'262/32769': [0x8000, g],
		'277/32775': [0x0400, '80010007'],
		'277/32768': [0x0400, '80010000'],
		'171/61441': [0xba00, '008100810000a101'],
		'11/257': [0x4600, '2f0002'],
		'11/258': [0x4600, '2f0100'],
		iw: [0xe200, g + (stock ? '0100010fff' : '0100010001')],
		ctp: [0xf200, g + (stock ? '80010380070007' : '80010380000001')]
	};
}

function check(args, test, expected, reads) {
	let id = length(args) ? int(args[0], 10) : 0;
	let gem = 0x100 + id, stock = test !== 'usual' && test !== 'same_uni';
	let data = fixture(stock, gem);
	let secret = 'DO_NOT_DISCLOSE';
	let now = 100950, stats = 0, gets = 0, imports = 0, bad = false;
	let code = 0, stdout = '', stderr = '';
	let seen = {};
	function call(name, method, a) {
		now += test === 'deadline' ? 2500 : 70;
		if (name !== 'zte.fttr') bad = true;
		if (method === 'status') {
			if (length(keys(a)) || stats !== gets) bad = true;
			stats++;
			let row = {
				onu_id: id, data_gem: gem, sn: secret, uptime_s: now / 1000 - 60,
				online: true, state: 'OMCI_SYNCED', service_open: true,
				omci_model: stock ? 'stock' : 'usual', stock_slave: stock,
				model: test === 'variant' ? 'G1612-C' : 'G1612', alias: secret, loid: secret
			};
			let other = { onu_id: 7, sn: 'other' };
			if (test === 'missing') return { onus: [other] };
			if (test === 'duplicate') other.onu_id = id;
			if (test === 'ambiguous') other.sn = secret;
			if (test === 'disabled') row.service_open = false;
			if (test === 'unknown') row.omci_model = secret;
			if (test === 'wrong_gem') row.data_gem++;
			if (test === 'fresh') row.uptime_s = 0;
			if (test === 'no_serial') delete row.sn;
			if (stats === 3) {
				if (test === 'changed') row.sn = 'swapped';
				if (test === 'rereg') row.uptime_s = 1;
				if (test === 'model_change') row.model = 'G1612-C';
				if (test === 'stock_change') row.stock_slave = false;
				if (test === 'mode') row.omci_model = 'usual';
				if (test === 'offline') row.online = false;
			}
			return { onus: [other, row], private: secret };
		}
		if (method !== 'omci_get' || length(keys(a)) !== 5 || a.action !== 73 ||
		    a.onu_id !== id || stats !== gets + 1) bad = true;
		gets++;
		let key = sprintf('%d/%d', a.me, a.inst);
		if (a.me === 266 && a.inst === gem) key = 'iw';
		if (a.me === 268 && a.inst === gem) key = 'ctp';
		if (!data[key] || data[key][0] !== a.mask || seen[key] ||
		    (stock && (key === '47/8449' || key === '47/8450')) ||
		    (!stock && a.me === 171)) {
			bad = true;
			return null;
		}
		seen[key] = true;
		let body = data[key][1];
		if (test === 'same_uni' && key === '47/8450') body = '000102010101';
		if (test === 'broken') {
			if (key === '47/257') body = '000101050110';
			if (key === 'iw') body = '01100100010fff';
			if (key === 'ctp') body = '011080010280070007';
			if (a.me === 262) body = '0110';
			if (a.me === 277) body = '80020007';
			if (a.me === 171) body = '008100810000a102';
			if (key === '47/41217') body = '0001a10b0502';
		}
		if (key === 'ctp' && test === 'outside') body = '0100ffff03fffe0007';
		if (key === 'ctp' && test === 'rate') body = '010080010380010007';
		let raw = sprintf('00%04X', a.mask) + body;
		while (length(raw) < 64) raw += '00';
		let r = { ok: true, onu_id: id, me: a.me, inst: a.inst, result: 0,
		          mask: a.mask, raw, extra: secret };
		if (key === 'iw') {
			if (test === 'wrong_id') r.onu_id++;
			if (test === 'wrong_me') r.me++;
			if (test === 'wrong_inst') r.inst++;
			if (test === 'throw') die(secret);
			if (test === 'busy') return { ok: false, error: secret };
			if (test === 'timeout') return null;
			if (test === 'refused') r.result = 5;
			if (test === 'partial') r.mask = 0x8000;
			if (test === 'raw_result') r.raw = '05' + substr(raw, 2);
			if (test === 'raw_mask') r.raw = '008000' + substr(raw, 6);
			if (test === 'short') r.raw = substr(raw, 0, 62);
			if (test === 'nonhex') r.raw = 'zz' + substr(raw, 2);
			if (test === 'zero') r.raw = substr(raw, 0, 6) + substr('000000000000000000000000000000000000000000000000000000000000', 0, 58);
		}
		return r;
	}
	global.ARGV = args;
	global.clock = mono => {
		if (mono !== true) bad = true;
		return [now / 1000, now % 1000 * 1000000];
	};
	global.require = name => {
		imports++;
		if (name !== 'ubus') bad = true;
		return { connect: (path, timeout) => {
			if (path !== null || timeout !== 3) bad = true;
			return { call };
		} };
	};
	global.print = (...s) => stdout += join('', s);
	global.warn = (...s) => stderr += join('', s);
	global.exit = rc => code = rc;
	run();
	let value = json(stdout);
	assert(!bad && imports === (expected === 'arguments' ? 0 : 1), test);
	assert(gets === reads && code === (expected ? 1 : 0) && value.error === expected, test);
	assert(index(stdout + stderr, secret) === -1 && index(stdout, 'G1612') === -1, test);
	if (expected)
		assert(length(keys(value)) === 1, test);
	else {
		assert(stats === gets + 1 && value.omci_model === (stock ? 'stock' : 'usual'), test);
		assert(length(value.unis) === 2, test);
		for (let field in keys(value))
			if (field !== 'omci_model' && field !== 'unis')
				assert(value[field] === null || type(value[field]) === 'bool', test);
		for (let port in value.unis)
			for (let field in keys(port))
				assert(port[field] === null || type(port[field]) === 'bool', test);
	}
	cases++;
	return value;
}

for (let args in [[], ['-1'], ['16'], ['1.5'], ['01'], ['0x1'], ['x'], ['0', '1']])
	check(args, 'arguments', 'arguments', 0);
let r = check(['0'], 'stock', null, 9);
assert(r.ani_bridge_match && r.iw_match && r.gem_port_match && r.bidirectional &&
	r.alloc_match && r.queue_tcont_match && r.veip_bridge_match && r.veip_target_reference &&
	r.queues_reference && r.veip_vlan_match);
assert(r.unis[0].bridge_match === null && r.unis[0].link_up === true && r.unis[1].link_up === false);
r = check(['15'], 'usual', null, 10);
assert(r.ani_bridge_match && r.iw_match && r.alloc_match && r.queue_tcont_match &&
	r.veip_bridge_match && r.queues_reference === null && r.veip_vlan_match === null);
assert(r.unis[0].bridge_match && r.unis[1].bridge_match && r.unis[0].link_up === true);
r = check(['0'], 'same_uni', null, 9);
assert(r.unis[0].bridge_match === false && r.unis[1].bridge_match === false);
assert(r.unis[0].link_up === null && r.unis[1].link_up === null);
r = check(['0'], 'variant', null, 7);
assert(r.veip_target_reference === null && r.queues_reference === null && r.unis[0].link_up === null);
r = check(['0'], 'broken', null, 9);
for (let field in ['ani_bridge_match', 'iw_match', 'gem_port_match', 'bidirectional',
                   'alloc_match', 'queue_tcont_match', 'veip_target_reference', 'veip_vlan_match'])
	assert(r[field] === false, field);
r = check(['0'], 'outside', null, 7);
assert(r.alloc_match === null && r.queue_tcont_match === null && r.queues_reference === false);
r = check(['0'], 'rate', null, 8);
assert(r.alloc_match && r.queue_tcont_match === null);
for (let test in ['refused', 'partial', 'raw_result', 'raw_mask', 'short', 'nonhex', 'zero'])
	assert(check(['0'], test, null, 9).iw_match === null, test);
for (let test in ['missing', 'duplicate'])
	check(['0'], test, 'target_unavailable', 0);
for (let test in ['ambiguous', 'no_serial', 'fresh'])
	check(['0'], test, 'session_unverified', 0);
for (let test in ['wrong_gem', 'unknown'])
	check(['0'], test, 'unsupported_model', 0);
for (let test in ['changed', 'rereg', 'mode', 'model_change', 'stock_change'])
	check(['0'], test, 'session_changed', 2);
for (let test in ['wrong_id', 'wrong_me', 'wrong_inst'])
	check(['0'], test, 'wrong_reply', 2);
check(['0'], 'disabled', 'not_ready', 0);
check(['0'], 'offline', 'not_ready', 2);
check(['0'], 'throw', 'unavailable', 2);
check(['0'], 'busy', 'get_unavailable', 2);
check(['0'], 'timeout', 'get_unavailable', 2);
check(['0'], 'deadline', 'deadline', 5);
report('fttr-path: ', cases, ' offline scenarios passed\n');
