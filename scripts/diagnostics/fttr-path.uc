#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode fttr-path.uc ONU-ID. Local Mod controller only. No raw output or writes.
// Every GET is bounded by status checks. An unreadable attribute stays null.
'use strict';

let error = 'unavailable';
function stop(reason) {
	error = reason;
	die('stop');
}

function now() {
	let t = clock(true);
	if (type(t) !== 'array') stop('clock_unavailable');
	return t[0] * 1000 + t[1] / 1000000;
}

function call(s, method, args) {
	if (now() >= s.deadline) stop('deadline');
	let reply = s.bus.call('zte.fttr', method, args);
	if (now() >= s.deadline) stop('deadline');
	return reply;
}

// The daemon and ucode use the same monotonic clock. A status call can
// straddle a second tick. Retain only a private serial and registration bounds.
function verify(s) {
	let before = now() / 1000;
	let rows = call(s, 'status', {})?.onus;
	let after = now() / 1000;
	if (type(rows) !== 'array' || length(rows) > 16) stop('bad_status');
	let matches = filter(rows, row => row?.onu_id === s.id);
	if (length(matches) !== 1) stop('target_unavailable');
	let o = matches[0];
	if (o.online !== true || o.state !== 'OMCI_SYNCED' || o.service_open !== true)
		stop('not_ready');
	if (type(o.sn) !== 'string' || !length(trim(o.sn)) ||
	    length(filter(rows, row => row?.sn === o.sn)) !== 1 ||
	    type(o.uptime_s) !== 'int' || o.uptime_s < 1 || o.uptime_s > after)
		stop('session_unverified');
	if (o.data_gem !== s.gem || !(o.omci_model in ['stock', 'usual']))
		stop('unsupported_model');
	if (!s.serial) {
		s.serial = o.sn;
		s.lo = before - o.uptime_s;
		s.hi = after - o.uptime_s;
		s.model = o.omci_model;
		s.device = o.model;
		s.stockSlave = o.stock_slave;
		s.stock = s.model === 'stock';
		// Never infer this profile from the serial, device alias or G1612-C.
		s.reference = s.stock && o.stock_slave === true &&
			(o.model === 'G1612' || o.model === 'ZXHN G1612');
	}
	s.lo = max(s.lo, before - o.uptime_s);
	s.hi = min(s.hi, after - o.uptime_s);
	if (s.serial !== o.sn || s.lo > s.hi || s.model !== o.omci_model ||
	    s.device !== o.model || s.stockSlave !== o.stock_slave)
		stop('session_changed');
}

// Fixed ME, instance, mask and attribute widths. Pointers from a response
// cannot select arbitrary instances. No Get Next, PM or vendor attributes.
function layout(s, me, inst) {
	if (me === 47 && (inst === 0x0101 || inst === 0xa101 ||
	    (!s.stock && inst in [0x2101, 0x2102])))
		return [0xf000, [2, 1, 1, 2]];
	if (me === 266 && inst === s.gem) return [0xe200, [2, 1, 2, 2]];
	if (me === 268 && inst === s.gem) return [0xf200, [2, 2, 1, 2, 2]];
	if (me === 262 && inst >= 0x8001 && inst <= 0x8008) return [0x8000, [2]];
	if (me === 277 && inst >= 0x8000 && inst <= 0x803f) return [0x0400, [2, 2]];
	if (me === 171 && s.stock && inst === 0xf001) return [0xba00, [1, 2, 2, 1, 2]];
	if (me === 11 && inst in [0x0101, 0x0102]) return [0x4600, [1, 1, 1]];
	return null;
}

function get(s, me, inst) {
	let spec = layout(s, me, inst);
	if (!spec) return null;
	let mask = spec[0];
	let r = call(s, 'omci_get', { onu_id: s.id, action: 73, me, inst, mask });
	if (r?.ok !== true) stop('get_unavailable');
	if (r.onu_id !== s.id || r.me !== me || r.inst !== inst) stop('wrong_reply');
	verify(s);
	// raw holds 32 octets: result, mask (big endian), then attributes.
	let raw = r.raw;
	if (r.result !== 0 || r.mask !== mask || type(raw) !== 'string' ||
	    length(raw) !== 64 || !match(raw, /^[0-9a-fA-F]{64}$/) ||
	    int(substr(raw, 0, 2), 16) !== 0 || int(substr(raw, 2, 4), 16) !== mask)
		return null;
	let values = [], at = 6, seen = false;
	for (let width in spec[1]) {
		let v = int(substr(raw, at, width * 2), 16);
		push(values, v);
		if (v !== 0) seen = true;
		at += width * 2;
	}
	// Some ONUs acknowledge unsupported attributes with all-zero values.
	return seen ? values : null;
}

function bridge(p, port, kind, target) {
	if (!p) return null;
	return p[0] === 1 && p[1] === port && p[2] === kind &&
		(target === null ? p[3] !== 0 && p[3] !== 65535 : p[3] === target);
}

function main(args) {
	if (length(args) !== 1) stop('arguments');
	let id = int(args[0], 10);
	if (type(id) !== 'int' || id < 0 || id > 15 || sprintf('%d', id) !== args[0])
		stop('arguments');
	let s = { id, gem: 0x100 + id, deadline: now() + 25000 };
	s.bus = require('ubus').connect(null, 3);
	if (!s.bus) stop('unavailable');
	verify(s);
	let ani = get(s, 47, 0x0101);
	let iw = get(s, 266, s.gem);
	let ctp = get(s, 268, s.gem);
	let alloc = ctp ? get(s, 262, ctp[1]) : null;
	let q = ctp && ctp[3] !== ctp[1] ? get(s, 277, ctp[3]) : null;
	let veip = get(s, 47, 0xa101);
	let vlan = s.stock ? get(s, 171, 0xf001) : null;
	let ports = [], first = null;
	for (let i = 0; i < 2; i++) {
		// stock bridges the VEIP only. usual learns UNI instances from MIB.
		let p = s.stock ? null : get(s, 47, 0x2101 + i);
		let uni = s.reference ? 0x0101 + i : p && p[2] === 1 ? p[3] : null;
		// Two distinct UNI bridge ports cannot describe the same TP.
		// We cannot tell which port the duplicate pointer belongs to.
		if (!s.stock && i && uni !== null && uni === first && uni > 0 && uni < 65535) {
			ports[0] = { bridge_match: false, link_up: null };
			push(ports, { bridge_match: false, link_up: null });
			continue;
		}
		if (!i) first = uni;
		let link = uni !== null ? get(s, 11, uni) : null;
		push(ports, {
			bridge_match: bridge(p, i + 1, 1, null),
			link_up: link && link[0] && (link[1] === 0 || link[1] === 1) ? link[1] === 0 : null
		});
	}
	return {
		omci_model: s.model,
		ani_bridge_match: bridge(ani, s.stock ? 1 : 0x40, 5, s.gem),
		iw_match: iw ? iw[0] === s.gem && iw[1] === 1 && iw[2] === 1 &&
			iw[3] === (s.stock ? 0x0fff : 1) : null,
		gem_port_match: ctp ? ctp[0] === s.gem : null,
		bidirectional: ctp ? ctp[2] === 3 : null,
		alloc_match: alloc ? alloc[0] === s.gem : null,
		queue_tcont_match: q ? q[0] === ctp[1] : null,
		veip_bridge_match: bridge(veip, s.stock ? 0xa1 : 0x20, 11, null),
		veip_target_reference: s.reference && veip ? veip[3] === 0x0501 : null,
		queues_reference: s.reference && ctp ? ctp[1] === 0x8001 && ctp[3] === 0x8007 && ctp[4] === 7 : null,
		veip_vlan_match: vlan ? vlan[0] === 0 && vlan[1] === 0x8100 && vlan[2] === 0x8100 &&
			vlan[3] === 0 && vlan[4] === 0xa101 : null,
		unis: ports
	};
}

try {
	warn('仅核对配置及端口状态。null 表示未知或不适用，匹配也不能证明实际转发。\n');
	print(main(ARGV), '\n');
} catch (e) {
	if (error === 'arguments') warn('请指定一个十进制 ONU-ID (0..15)。\n');
	print({ error }, '\n');
	exit(1);
}
