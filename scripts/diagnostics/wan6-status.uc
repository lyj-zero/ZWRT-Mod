#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// Local snapshot only. Never emit addresses, device names, raw replies or exceptions.
'use strict';

function uint32(v) {
	return type(v) === 'int' && v >= 0 && v <= 4294967295 ? v : null;
}

function flag(v) {
	return type(v) === 'bool' ? v : null;
}

function count(rows) {
	return type(rows) === 'array' ? length(rows) : null;
}

function lifetimes(rows) {
	if (type(rows) !== 'array')
		return null;

	// Keep every entry, including withdrawals and unbounded lifetimes.
	return map(rows, p => ({
		preferred: uint32(p?.preferred),
		valid: uint32(p?.valid)
	}));
}

function defaults(routes) {
	if (type(routes) !== 'array')
		return null;

	let total = 0, untagged = 0;
	for (let r in routes) {
		if (type(r) !== 'object' || type(r.target) !== 'string' ||
		    uint32(r.mask) === null || r.mask > 128)
			return null;
		if (r.target !== '::' || r.mask !== 0)
			continue;
		total++;
		if (!('table' in r))
			untagged++;
	}
	return { total, untagged };
}

function device(i) {
	const dev = 'l3_device' in i ? i.l3_device : i.device;
	if (type(dev) !== 'string' || !length(dev) || length(dev) > 15)
		return null;
	const m = match(dev, /^[A-Za-z0-9_][A-Za-z0-9_.-]*$/);
	return m && m[0] === dev ? dev : null;
}

function read_client(bus, dev, method) {
	try {
		const reply = bus.call('odhcp6c.' + dev, method, {});
		if (type(reply) === 'object')
			return reply;
	}
	catch (e) {}
	return null;
}

function client(bus, interfaces, i) {
	const out = {
		status: 'unavailable', state: null,
		dhcp_renew: null, dhcp_rebind: null, dhcp_reply: null,
		dhcp_transmit_failures: null
	};
	if (i.proto !== 'dhcpv6') {
		if (type(i.proto) === 'string' && length(i.proto))
			out.status = 'not_dhcpv6';
		return out;
	}
	const dev = device(i);
	if (!dev) {
		out.status = 'no_device';
		return out;
	}

	// The ubus client object belongs to a netdev, not a logical interface.
	// Also check nonstandard DHCPv6 names. A PPPoE parent is not a client.
	for (let other in interfaces) {
		if (other.interface === i.interface)
			continue;
		if (type(other.proto) === 'string' && length(other.proto) && other.proto !== 'dhcpv6')
			continue;
		if (other.device === dev || other.l3_device === dev) {
			out.status = 'ambiguous';
			return out;
		}
	}

	const stats = read_client(bus, dev, 'get_statistics');
	const counters = ['dhcp_renew', 'dhcp_rebind', 'dhcp_reply', 'dhcp_transmit_failures'];
	let seen = 0;
	for (let key in counters) {
		const v = stats?.[key];
		if (type(v) === 'int' && v >= 0) {
			out[key] = v;
			seen++;
		}
	}
	if (seen)
		out.status = seen === length(counters) ? 'ok' : 'partial';

	// The full get_state result also contains private addresses and options.
	const state = read_client(bus, dev, 'get_state')?.DHCPV6_STATE;
	const allowed = [
		'INIT', 'SOLICIT', 'SOLICIT_PROCESSING', 'ADVERT', 'REQUEST',
		'REQUEST_PROCESSING', 'REPLY', 'BOUND', 'BOUND_PROCESSING', 'BOUND_REPLY',
		'RECONF', 'RECONF_PROCESSING', 'RECONF_REPLY', 'RENEW', 'RENEW_PROCESSING',
		'RENEW_REPLY', 'REBIND', 'REBIND_PROCESSING', 'REBIND_REPLY', 'INFO',
		'INFO_PROCESSING', 'INFO_REPLY', 'EXIT'
	];
	for (let known in allowed)
		if (state === known)
			out.state = known;
	return out;
}

function summarize(bus, interfaces, i) {
	const routes = defaults(i.route);
	return {
		up: flag(i.up), pending: flag(i.pending), available: flag(i.available),
		uptime: uint32(i.uptime),
		dhcpv6: type(i.proto) === 'string' && length(i.proto) ? i.proto === 'dhcpv6' : null,
		ipv6_addresses: count(i['ipv6-address']),
		ipv6_prefixes: lifetimes(i['ipv6-prefix']),
		default_routes: routes?.total,
		default_routes_without_table: routes?.untagged,
		// netifd omits the errors array when it is empty.
		errors: 'errors' in i ? count(i.errors) : 0,
		odhcp6c: client(bus, interfaces, i)
	};
}

function snapshot() {
	if (length(ARGV))
		return { error: 'arguments' };

	let bus, dump;
	try {
		bus = require('ubus').connect(null, 2);
		dump = bus?.call('network.interface', 'dump', {});
	}
	catch (e) { return { error: 'ubus_unavailable' }; }
	if (!dump)
		return { error: 'ubus_unavailable' };
	if (type(dump) !== 'object' || type(dump.interface) !== 'array')
		return { error: 'invalid_dump' };

	const found = { wan6: null, wan_6: null };
	for (let i in dump.interface) {
		if (type(i) !== 'object' || type(i.interface) !== 'string' || !length(i.interface))
			return { error: 'invalid_dump' };
		if (i.interface !== 'wan6' && i.interface !== 'wan_6')
			continue;
		if (found[i.interface])
			return { error: 'invalid_dump' };
		found[i.interface] = i;
	}
	if (!found.wan6 && !found.wan_6)
		return { error: 'no_standard_wan6' };
	for (let name in ['wan6', 'wan_6'])
		if (found[name])
			found[name] = summarize(bus, dump.interface, found[name]);
	return found;
}

const result = snapshot();
print(result, '\n');
if (result.error)
	exit(1);
