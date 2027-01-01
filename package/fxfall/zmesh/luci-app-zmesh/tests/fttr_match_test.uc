// SPDX-License-Identifier: GPL-2.0-only
'use strict';
/* ucode tests/fttr_match_test.uc root/usr/share/rpcd/ucode/luci.zmesh */
import { readfile } from 'fs';

let code = readfile(ARGV[0] || 'root/usr/share/rpcd/ucode/luci.zmesh');
if (!code)
	die('Cannot read luci.zmesh\n');
code = replace(code, "import { cursor } from 'uci';", 'const cursor = () => global.__uci;');
code = replace(code, "import { connect } from 'ubus';", 'const connect = () => global.__ubus;');
code = replace(code, 'popen(', 'global.__pipe(');
code = replace(code, 'readfile(', 'global.__read(');
code = replace(code, 'function read_dhcp_arp_maps() {',
	'function read_dhcp_arp_maps() { return { ip_by_mac: {}, host_by_mac: {}, arp_alive: {} };');
code = replace(code, 'function read_bridge_fdb(bridge) {', 'function read_bridge_fdb(bridge) { return {};');
code = replace(code, 'function read_local_wireless(', 'function read_local_wireless_orig(');
code = replace(code, 'function read_local_ports(', 'function read_local_ports_orig(');
code = replace(code, 'function read_bridge_ipv4(bridge) {', "function read_bridge_ipv4(bridge) { return '192.0.2.1';");
code = replace(code, 'function has_panel_leds() {', 'function has_panel_leds() { return false;');
code = replace(code, 'function read_openwrt_fw_version() {', "function read_openwrt_fw_version() { return 'test';");
code = replace(code, 'function build_topology_nodes(',
	'function read_local_wireless() { return { driver: "nl80211", radios: [], wifi_clients: [] }; }\n' +
	'function read_local_ports() { return { ports: [], speed_by_if: {} }; }\n' +
	'function build_topology_nodes(');
code = replace(code, "return { 'luci.zmesh': methods };",
	"global.__topo = build_topology_nodes;\nreturn { 'luci.zmesh': methods };");

global.__pipe = () => null;
global.__read = (path) => path == '/sys/kernel/debug/nnp/fttr_fdb' ? global.__nnp : null;
global.__ubus = {
	call: (obj, op) => obj == 'zte.fttr' && op == 'status' ? global.__fttr : null,
	list: () => []
};
global.__uci = {
	load: () => true, foreach: () => {}, get_all: () => null,
	get: (c, s, o) => (c == 'network' && s == 'lan' && o == 'ipaddr') ? '192.0.2.1' : null
};
loadstring(code)();

const CTRL = '02:00:00:00:00:01';
const A = '02:00:00:00:00:aa';
const B = '02:00:00:00:00:bb';
const CLIENT = '02:00:00:00:00:cc';
const a = { al_mac: A, online: true, backhaul_port: 'FTTR0', backhaul_type: 'wired' };
const b = { ...a, al_mac: B };
const x = { sn: 'TEST01234567', onu_id: 0, data_gem: 256, online: true, unis: [] };
const y = { ...x, sn: 'DEMO01234567', onu_id: 1, data_gem: 257 };
const z = { ...x, sn: 'TEST00000003', onu_id: 2, data_gem: 258 };

function check(cond, name) {
	if (!cond)
		die('FAIL ' + name + '\n');
	print('PASS ' + name + '\n');
}

function row(mac, id, age, vid) {
	return sprintf('mac=%s vid=%d gem=0x%04x onu=%d hw=1 dirty=0 age_ms=%d',
		mac, vid || 0, 256 + id, id, age ?? 8);
}

function topo(agents, onus, rows) {
	global.__fttr = { running: true, onus };
	global.__nnp = null;
	if (rows != null) {
		global.__nnp = sprintf('comp_port=1 link_up=0 up_hw_active=1 active=%d hw_installed=1\n', length(rows));
		for (let i = 0; i < length(rows); i++)
			global.__nnp += sprintf('slot[%3d] %s\n', i, rows[i]);
	}
	const res = global.__topo(global.__uci, { bridge: 'br-lan', role: 'controller' },
		{ al_mac: CTRL, role: 'controller' }, agents, 'disabled', [], null);
	const out = { list: res.nodes, standalone: 0 };
	for (let n in res.nodes) {
		out[n.node_id] = n;
		if (n.is_fttr_onu)
			out.standalone++;
	}
	if (res.fttr.onu_count != length(onus) ||
	    length(res.nodes) != 1 + length(agents) + out.standalone ||
	    out.standalone + length(filter(res.nodes, (n) => n.fttr_merged)) != length(onus))
		die('Missing or duplicated ONU records\n');
	return out;
}

const ax = row(A, 0);
const by = row(B, 1);
let t = topo([ { ...a, gpon_sn: 'opaque', serial_number: '5445535401234567' },
	{ ...b, gpon_sn: 'vendor:DEMO01234567' } ], [ y, x ], [ row(A, 1), row(B, 0) ]);
check(t[A].fttr_sn == x.sn && t[B].fttr_sn == y.sn, 'hex and wrapped serials win over misleading FDB rows');
t = topo([ { ...a, gpon_sn: 'test01234567' } ], [ { ...x, sn: '5445535401234567' }, y ]);
check(t[A].fttr_onu_id === 0 && t.standalone == 1, 'reported hex ONU serial matches the text form');
t = topo([ { ...a, gpon_sn: '  CPE.opaque-1 ' }, { ...b, gpon_sn: 'prefixDEMO01234567' } ],
	[ { ...x, sn: 'cpe.OPAQUE-1' }, y ]);
check(t[A].fttr_onu_id === 0 && t[B].fttr_sn == y.sn, 'opaque exact and known prefixed text serials');
t = topo([ { ...a, gpon_sn: 'OTHER:01234567' }, b ], [ x, y ]);
check(t.standalone == 2 && t[A].fttr_unmatched && t[B].fttr_unmatched, 'no suffix or position matching');
t = topo([ a, b ], [ y, x, z ], [ row(CLIENT, 0), by, ax, row(A, 0, 300000, 10) ]);
check(t[A].fttr_sn == x.sn && t[B].fttr_sn == y.sn && t.standalone == 1 &&
      index(sprintf('%J', t.list), CLIENT) < 0, 'unique AL per ONU, repeated VLAN, private unrelated client');
t = topo([ { ...a, gpon_sn: x.sn }, b ], [ x, y ]);
check(t[A].fttr_sn == x.sn && t[B].fttr_unmatched && t.standalone == 1,
      'never pair the remaining agent by elimination after a serial match');
t = topo([ a, b ], [ x, y ], [ ax ]);
check(t[A].fttr_sn == x.sn && t[B].fttr_unmatched && t.standalone == 1,
      'never pair the other agent by elimination after FDB evidence');
t = topo([ a, b ], [ x, y ], [ row(A, 0, 300000), row(B, 1, 300001) ]);
check(t[A].fttr_sn == x.sn && t[B].fttr_unmatched, 'freshness boundary is in milliseconds');
for (let rows in [ [ ax, row(A, 1) ], [ ax, row(B, 0) ], [ row(B, 0), ax ],
	[ row(CLIENT, 0), row(CTRL, 1) ], [ ax, 'truncated' ], [ replace(ax, '0100', '0101') ] ])
	check(topo([ a, b ], [ x, y ], rows).standalone == 2, 'ambiguous or unusable FDB: ' + join(', ', rows));
t = topo([ a, b ], [ { ...x, data_gem: 277 }, y ], [ ax, by ]);
check(t[A].fttr_unmatched && t[B].fttr_sn == y.sn, 'status data GEM must agree');
t = topo([ a, b ], [ { ...x, online: false }, y ], [ ax, by ]);
check(!t[A].fttr_merged && t[B].fttr_sn == y.sn, 'offline ONU is ineligible for FDB matching');
for (let other in [ { online: false }, { hops: 2 }, { backhaul_port: 'LAN1' } ])
	check(topo([ { ...a, ...other }, b ], [ x, y ], [ ax ]).standalone == 2,
	      'only live direct FTTR agents use the FDB');
for (let bh in [ '80211s', 'wds', 'mwds' ])
	check(topo([ { ...a, backhaul_type: bh } ], [ x ], [ ax ]).standalone == 1,
	      'wireless path overrides a stale FTTR port: ' + bh);
const tunnel = { ...a, backhaul_type: 'l2tun' };
t = topo([ tunnel ], [ x ]);
check(t[A].backhaul_type == 'l2tun' && t.standalone == 1,
      'L2TUN never enters the single-pair fallback on a stale FTTR port');
t = topo([ tunnel, b ], [ x, y ], [ ax, by ]);
check(t[A].backhaul_type == 'l2tun' && t[B].fttr_sn == y.sn && t.standalone == 1,
      'L2TUN ignores FTTR FDB evidence without disturbing a wired peer');
for (let flag in [ { blocked: true }, { service_open: false }, { service_open: 0 } ]) {
	const closed = { ...x, ...flag };
	check(topo([ a ], [ closed ]).standalone == 1 && topo([ a ], [ closed ], [ ax ]).standalone == 1,
	      'closed ONU cannot match by FDB or single pair');
	check(topo([ b ], [ closed, y ]).standalone == 2, 'closed online ONU still counts for ambiguity');
}
t = topo([ { ...a, gpon_sn: x.sn }, b ], [ { ...y, mac: A }, x ], [ by ]);
check(t[A].fttr_sn == x.sn && t.standalone == 1, 'earlier conflicting direct MAC cannot steal a serial match');
t = topo([ a, b ], [ { ...x, mac: B }, { ...y, mac: A } ]);
check(t[A].fttr_sn == y.sn && t[B].fttr_sn == x.sn, 'direct AL evidence is retained');
t = topo([ a, b ], [ { ...x, mgmt_mac: B }, { ...y, mac: A, mgmt_mac: B } ]);
check(t[A].fttr_sn == y.sn && t[B].fttr_sn == x.sn, 'use the management MAC only if the reported MAC is missing');
check(topo([ { ...a, gpon_sn: y.sn } ], [ x ], [ ax ]).standalone == 1, 'a different complete serial vetoes fallback');
const wrapped = { ...a, gpon_sn: 'vendor:DEMO01234567' };
check(topo([ wrapped ], [ x ]).standalone == 1, 'wrapped serial vetoes single pair');
check(topo([ wrapped ], [ x ], [ ax ]).standalone == 1, 'wrapped serial vetoes FDB');
check(topo([ { ...wrapped, serial_number: x.sn } ], [ x ]).standalone == 1,
      'wrapped serial disagrees with the other field');
check(topo([ { ...a, gpon_sn: x.sn, serial_number: y.sn } ], [ x, y ], [ ax ]).standalone == 2,
      'conflicting serial fields');
check(topo([ { ...a, gpon_sn: x.sn }, { ...b, gpon_sn: x.sn } ], [ x ], [ ax ]).standalone == 1,
      'duplicate agent serial cannot select the last node');

/* A 17-hex 1905 ESN is not a 16-hex GPON SN. The low eight digits
 * alone must never join nodes, even if both tails look unique. */
const esnA = 'aa000000101234567';
const esnB = 'aa000000289abcdef';
const oA = { ...x, sn: '5445535401234567', service_open: true };
const oB = { ...y, sn: '44454d4f89abcdef', service_open: true };
const nA = { ...a, gpon_sn: esnA, serial_number: esnA };
const nB = { ...b, gpon_sn: esnB, serial_number: esnB };
t = topo([ nB, nA ], [ oA, oB ]);
check(t.standalone == 2 && t[A].fttr_unmatched && t[B].fttr_unmatched,
      '17/16 hex without FDB: different prefixes forbid suffix matching');
t = topo([ nA, nB ], [ oB, oA ], [ row(CLIENT, 1), by, ax ]);
check(!t.standalone && t[A].fttr_onu_id === 0 && t[B].fttr_onu_id === 1 &&
      t[A].fttr_sn == oA.sn && t[B].fttr_sn == oB.sn &&
      length(t[A].ports) == 1 && length(t[B].ports) == 1,
      '17/16 hex with distinct live AL addresses: one card per VEIP ONU');
t = topo([ nB, nA ], [ oA, oB ], [ ax, by, row(A, 1) ]);
check(t.standalone == 2, '17/16 hex with overlapping AL evidence remains separate');
t = topo([ { ...a, gpon_sn: 'vendor:5445535401234567' }, b ], [ y, x ]);
check(t[A].fttr_sn == x.sn && t.standalone == 1, 'complete wrapped hex vendor and serial');

const hexAgent = { ...a, gpon_sn: '12345abcd01234567', serial_number: '12345abcd01234567' };
const hexOnu = { ...x, sn: '4142434401234567' };
t = topo([ hexAgent, b ], [ hexOnu, y ]);
check(t.standalone == 2 && t[A].fttr_unmatched,
      '17-hex ESN cannot masquerade as a prefixed ABCD serial');
t = topo([ { ...a, gpon_sn: 'zte12345abcd01234567' }, b ], [ hexOnu, y ]);
check(t.standalone == 2 && t[A].fttr_unmatched,
      'a label before a long hex ESN cannot expose its GPON-looking tail');
t = topo([ { ...a, gpon_sn: 'prefixABCD01234567' }, b ], [ hexOnu, y ]);
check(t[A].fttr_onu_id === 0 && t.standalone == 1,
      'a known vendor serial after a non-hex prefix still matches');
t = topo([ hexAgent, b ], [ hexOnu, y ], [ row(A, 1), row(B, 0) ]);
check(!t.standalone && t[A].fttr_onu_id === 1 && t[B].fttr_onu_id === 0,
      'unique AL mapping wins over coincidental A-F digits');
t = topo([ { ...a, gpon_sn: 'ABCD01234567' }, b ], [ hexOnu, y ]);
check(t[A].fttr_onu_id === 0 && t.standalone == 1,
      'an exact four-letter vendor still matches its eight-byte GPON form');

const uplink = { ifname: 'eth0', role: 'uplink', is_uplink: true };
const lan = { ifname: 'lan1', role: 'lan', speed_mbps: 2500 };
const uni = { port: 1, link: true, speed_mbps: 1000 };
t = topo([ { ...a, ports: [ uplink ] } ], [ x ]);
check(t[A].fttr_merged && length(t[A].ports) == 1 && t[A].ports[0].label == 'FTTR0',
      'only pair with no FDB, VEIP and no real LAN');
for (let unis in [ [], [ uni ] ]) {
	t = topo([ { ...a, ports: [ uplink, lan ] } ], [ { ...x, unis } ]);
	check(length(t[A].ports) == 2 && t[A].ports[1].speed_mbps == 2500,
	      'retain real 1905 LAN without duplicating an OMCI UNI');
}
t = topo([], [ x, { ...y, unis: [ uni ] } ]);
check(length(t['fttr-test01234567'].ports) == 1 && length(t['fttr-demo01234567'].ports) == 2,
      'standalone VEIP and real UNI cards');

check(topo([ a ], [ x ], [ row(A, 1), 'truncated' ]).standalone == 1,
      'damaged snapshots cannot turn a conflicting mapping into a single pair');
check(topo([ a ], [ x ], [ ax + ' onu=1' ]).standalone == 1,
      'duplicate fields cannot select a winner by order');
check(topo([ a ], [ x ], [ row(A, 0, 300001) ]).standalone == 1,
      'a stale AL cannot return via single-pair fallback');
check(topo([ a ], [ x ], []).standalone == 0, 'a complete empty table permits a single pair');
check(topo([ { ...a, gpon_sn: x.sn } ], [ x ], [ 'truncated' ])[A].fttr_merged,
      'direct serial identity survives a malformed table');
t = topo([ a, b ], [ x, y ], [ 'age_ms=17 onu=0 gem=0x0100 mac=' + A, by ]);
check(t[A].fttr_onu_id === 0 && t[B].fttr_onu_id === 1, 'order-independent columns with an active count');
t = topo([ { ...a, backhaul_port: '' } ], [ x ], [ ax ]);
check(t[A].fttr_merged && !topo([ { ...a, backhaul_port: '' } ], [ x ])[A].fttr_merged,
      'an unresolved port needs a live AL match');
check(!topo([ { ...a, backhaul_port: '' } ], [ x ])[A].fttr_unmatched,
      'a missing wired port alone does not identify an FTTR node');
const child = { ...a, al_mac: CLIENT, hops: 2 };
for (let rows in [ [ ax, row(CLIENT, 0, 8, 10), row(CLIENT, 1, 8, 20) ],
                   [ row(CLIENT, 1, 8, 20), row(CLIENT, 0, 8, 10), ax ] ]) {
	t = topo([ a, b, child ], [ x, y ], rows);
	check(t[A].fttr_sn == x.sn && !t[B].fttr_merged && t.standalone == 1,
	      'a child learned on two ONUs across VIDs does not identify the remaining pair');
}
t = topo([ a, b, child ], [ x, y ], [ ax, row(CLIENT, 1, 8, 10), row(CLIENT, 1, 8, 20) ]);
check(t[B].fttr_sn == y.sn && !t[CLIENT].fttr_merged, 'same child on two VIDs of one ONU remains usable');
