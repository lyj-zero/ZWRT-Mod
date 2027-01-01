#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode scripts/diagnostics/tests/test_wan6_status.uc. No live ubus or network.
'use strict';

const run = loadstring(require('fs').readfile(sourcepath(0, true) + '/../wan6-status.uc'));
const report = print;
const secret = 'SYNTHETIC_PRIVATE_MARKER';
const dev = 'pppoe-fixture';
const addr = '2001:db8:abcd::1234';
let cases = 0;

function iface(name, netdev) {
	return {
		interface: name, proto: 'dhcpv6', device: 'fixture.41', l3_device: netdev,
		up: true, pending: false, available: true, uptime: 182,
		'ipv6-address': [{ address: addr, mask: 64 }],
		'ipv6-prefix': [
			{ address: addr, preferred: 20, valid: 40 },
			{ address: addr, valid: 0 },
			{ address: addr, preferred: 0 }
		],
		route: [
			{ target: '::', mask: 0, nexthop: addr, source: secret },
			{ target: '::', mask: 0, table: 100 },
			{ target: '::', mask: 0, table: 0 },
			{ target: '::', mask: 64 },
			{ target: '0.0.0.0', mask: 0 }
		],
		inactive: { route: [{ target: '::', mask: 0 }] },
		data: { duid: secret, username: secret }, errors: [{ code: secret }]
	};
}

function check(name, rows, devices, error) {
	let stdout = '', stderr = '', status = 0, bad = false;
	let loads = 0, connects = 0, dumps = 0;
	const calls = [];
	function call(obj, method, args) {
		if (type(args) !== 'object' || length(keys(args)))
			bad = true;
		if (obj === 'network.interface' && method === 'dump') {
			dumps++;
			if (name === 'dump_exception') die(secret);
			if (name === 'no_reply') return null;
			return { interface: rows, status: secret };
		}
		if (dumps !== 1)
			bad = true;
		push(calls, [obj, method]);
		if (method === 'get_statistics') {
			if (name === 'stats_exception') die(secret);
			if (name === 'unavailable') return null;
			if (name === 'partial') return { dhcp_renew: 0, dhcp_reply: 12 };
			if (name === 'invalid_stats')
				return { dhcp_renew: -1, dhcp_rebind: true, dhcp_reply: '1',
				         dhcp_transmit_failures: 2.5, error: secret };
			return { dhcp_renew: obj === 'odhcp6c.' + dev ? 1 : 2, dhcp_rebind: 0,
			         dhcp_reply: 4294967300, dhcp_transmit_failures: 4, private: secret };
		}
		if (method === 'get_state') {
			if (name === 'state_exception') die(secret);
			if (name === 'unavailable') return null;
			return {
				DHCPV6_STATE: name === 'unknown_state' ? secret : 'BOUND_PROCESSING',
				PREFIXES: [{ target: addr }], SERVER: [addr], PASSTHRU: secret
			};
		}
		bad = true;
		die(secret);
	}
	function connect(path, timeout) {
		connects++;
		if (path !== null || timeout !== 2)
			bad = true;
		if (name === 'connect_exception') die(secret);
		return name === 'no_bus' ? null : { call };
	}
	global.ARGV = name === 'args' ? [secret] : [];
	global.require = mod => {
		loads++;
		if (mod !== 'ubus') bad = true;
		if (name === 'no_module') die(secret);
		return { connect };
	};
	global.warn = (...args) => stderr += join('', args);
	global.print = (...args) => stdout += join('', args);
	global.exit = code => status = code;
	run();
	assert(!bad && !length(stderr) && length(split(trim(stdout), '\n')) === 1, name);
	for (let marker in [secret, dev, addr, 'fixture.41', 'odhcp6c.', '0.0.0.0'])
		assert(index(stdout, marker) < 0, name);
	assert(loads === (name === 'args' ? 0 : 1), name);
	assert(connects === (name in ['args', 'no_module'] ? 0 : 1), name);
	assert(dumps === (name in ['args', 'no_module', 'no_bus', 'connect_exception'] ? 0 : 1), name);
	assert(length(calls) === 2 * length(devices), name);
	for (let n in devices)
		for (let m in ['get_statistics', 'get_state'])
			assert(length(filter(calls, c => c[0] === 'odhcp6c.' + n && c[1] === m)) === 1, name);

	const out = json(stdout);
	if (error)
		assert(status === 1 && length(keys(out)) === 1 && out.error === error, name);
	else {
		assert(status === 0 && length(keys(out)) === 2 && 'wan6' in out && 'wan_6' in out, name);
		for (let row in values(out)) {
			if (row === null) continue;
			assert(length(keys(row)) === 11 && length(keys(row.odhcp6c)) === 6, name);
			for (let p in row.ipv6_prefixes || [])
				assert(length(keys(p)) === 2 && 'preferred' in p && 'valid' in p, name);
		}
	}
	cases++;
	return out;
}

const a = iface('wan6', dev);
const b = iface('wan_6', 'fixture.42');
const parent = { interface: 'wan', proto: 'pppoe', l3_device: dev };
const both = check('both', [parent, b, a], [dev, b.l3_device]);
const row = both.wan6;
assert(row.up === true && row.pending === false && row.available === true);
assert(row.uptime === 182 && row.dhcpv6 === true && row.ipv6_addresses === 1 && row.errors === 1);
assert(row.default_routes === 3 && row.default_routes_without_table === 1);
const pd = row.ipv6_prefixes;
assert(length(pd) === 3 && pd[0].preferred === 20 && pd[0].valid === 40);
assert(pd[1].preferred === null && pd[1].valid === 0 && pd[2].preferred === 0 && pd[2].valid === null);
const client = row.odhcp6c;
assert(client.status === 'ok' && client.state === 'BOUND_PROCESSING' && client.dhcp_renew === 1);
assert(client.dhcp_rebind === 0 && client.dhcp_reply === 4294967300 && client.dhcp_transmit_failures === 4);
assert(both.wan_6.odhcp6c.dhcp_renew === 2);

const fallback = { interface: 'wan_6', device: dev, proto: 'dhcpv6',
                   up: false, pending: true, available: true };
const one = check('device', [parent, fallback], [dev]);
assert(one.wan6 === null && one.wan_6.up === false && one.wan_6.pending === true);
assert(one.wan_6.uptime === null && one.wan_6.ipv6_addresses === null && one.wan_6.errors === 0);
assert(one.wan_6.ipv6_prefixes === null && one.wan_6.default_routes === null &&
       one.wan_6.default_routes_without_table === null && one.wan_6.odhcp6c.status === 'ok');
const other = { interface: 'wan6', proto: 'static', device: dev, uptime: 0,
                'ipv6-address': [], 'ipv6-prefix': [], route: [] };
const plain = check('static', [other], []);
assert(plain.wan_6 === null && plain.wan6.dhcpv6 === false && plain.wan6.uptime === 0);
assert(plain.wan6.odhcp6c.status === 'not_dhcpv6' && plain.wan6.ipv6_addresses === 0 &&
       length(plain.wan6.ipv6_prefixes) === 0 && plain.wan6.default_routes === 0);
const shared = check('shared', [fallback, a], []);
assert(shared.wan6.odhcp6c.status === 'ambiguous' && shared.wan_6.odhcp6c.status === 'ambiguous');
const hidden = check('hidden', [a, iface(secret, dev)], []);
assert(hidden.wan6.odhcp6c.status === 'ambiguous' && hidden.wan6.odhcp6c.dhcp_renew === null);
const bad = { interface: 'wan6', up: secret, pending: 'true', available: 1, uptime: -1,
              errors: secret, 'ipv6-address': secret, 'ipv6-prefix': [{ preferred: secret, valid: -2 }],
              route: [{ target: '::', mask: '0' }] };
const malformed = check('malformed', [bad], []).wan6;
assert(malformed.up === null && malformed.pending === null && malformed.available === null &&
       malformed.uptime === null && malformed.dhcpv6 === null && malformed.errors === null);
assert(malformed.ipv6_addresses === null && malformed.ipv6_prefixes[0].preferred === null &&
       malformed.ipv6_prefixes[0].valid === null && malformed.default_routes === null);
for (let unsafe in ['', 'one two', 'x/z', 'x\ny', '../abc', '*', 'a;id', '1234567890123456', 7, null])
	assert(check('unsafe', [iface('wan6', unsafe)], []).wan6.odhcp6c.status === 'no_device');
assert(check('ifnamesiz', [iface('wan6', '123456789012345')], ['123456789012345']).wan6.odhcp6c.status === 'ok');

for (let n in ['stats_exception', 'invalid_stats', 'unavailable']) {
	const c = check(n, [a], [dev]).wan6.odhcp6c;
	assert(c.status === 'unavailable' && c.dhcp_renew === null && c.dhcp_rebind === null &&
	       c.dhcp_reply === null && c.dhcp_transmit_failures === null, n);
	assert(c.state === (n === 'unavailable' ? null : 'BOUND_PROCESSING'), n);
}
const partial = check('partial', [a], [dev]).wan6.odhcp6c;
assert(partial.status === 'partial' && partial.dhcp_renew === 0 && partial.dhcp_reply === 12 &&
       partial.dhcp_rebind === null && partial.dhcp_transmit_failures === null);
for (let n in ['unknown_state', 'state_exception']) {
	const c = check(n, [a], [dev]).wan6.odhcp6c;
	assert(c.status === 'ok' && c.state === null, n);
}

check('args', [a], [], 'arguments');
for (let n in ['no_module', 'connect_exception', 'no_bus', 'dump_exception', 'no_reply'])
	check(n, [a], [], 'ubus_unavailable');
for (let rows in [null, secret, [a, a], [a, null], [{ interface: '' }]])
	check('bad_dump', rows, [], 'invalid_dump');
check('none', [], [], 'no_standard_wan6');
check('custom', [parent, iface(secret, dev)], [], 'no_standard_wan6');
report('wan6-status: ', cases, ' offline scenarios passed\n');
