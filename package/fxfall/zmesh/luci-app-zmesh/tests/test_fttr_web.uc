'use strict';
/*
 * Host harness for the FTTR slave web address in luci.zmesh.
 * Run by tests/test_fttr_web.sh: the stub has the ubus import replaced by a
 * fake bus (zte.fttr status from the fixture), the lease, ARP and FTTR FDB
 * paths pointed at fixture files, and the helpers exported in global.__t.
 *
 *   ucode tests/test_fttr_web.uc <stub luci.zmesh> <fixture dir>
 */
import { cursor } from 'uci';
import { readfile } from 'fs';

const dir = ARGV[1];
global.system = function() { return 0; };
global.__fake_fttr = json(readfile(`${dir}/fttr_status.json`));
global.__webRead = function(path) {
	if (path == '/sys/kernel/debug/nnp/fttr_fdb')
		return global.__nnp;
	if (path == '/sys/kernel/debug/zx279133-fttr-fdb')
		return global.__legacy;
	die('Unexpected FTTR FDB path: ' + path);
};

loadfile(ARGV[0])();
const t = global.__t;
let fails = 0;
function check(name, got, want) {
	if (got == want)
		print(`ok   ${name}\n`);
	else {
		print(`FAIL ${name}: got ${got} want ${want}\n`);
		fails++;
	}
}

/* MAC derivation as macaddr_setbit_la(macaddr_add(mac, 8)) */
check('la_add', t.fttr_mac_la_add('00:00:5e:00:53:10', 8), '02:00:5e:00:53:18');
check('la_add carry', t.fttr_mac_la_add('00:00:5e:ff:ff:fc', 8), '02:00:5e:00:00:04');
check('la_add invalid', t.fttr_mac_la_add('zz', 8), '');

/* Management VLAN of the fixture uci (custom subnet, LAN access on) */
const uci = cursor(`${dir}/config`);
const mg = t.fttr_mgmt_net(uci);
check('mgmt reachable', mg.reachable, true);
check('mgmt net', mg.net, (198 << 24) | (51 << 16) | (100 << 8));

const st = global.__fake_fttr;
const by_sn = {};
for (let o in st.onus)
	by_sn[o.sn] = o;

/* Only the legacy driver is available. Its age is in seconds. */
const bare = '00:00:5e:00:53:40 vid=0 gem=0x0103 onu=3';
const stockIp = () => t.fttr_onu_web(by_sn.TSTB00000004, t.fttr_read_web_maps(), mg).ip;
global.__nnp = null;
global.__legacy = null;
check('neither FDB readable', t.fttr_read_web_maps().fdb === null, true);
global.__legacy = bare + ' age=43200 hw=1';
check('legacy age limit', stockIp(), '192.0.2.34');
global.__legacy = bare + ' age=43201 hw=1';
check('expired legacy entry', stockIp(), '');
global.__legacy = bare;
check('legacy without age', stockIp(), '192.0.2.34');

/* An empty, expired or malformed NNP table must not revive the old row. */
const slot = 'slot[  3] mac=' + bare + ' hw=1 dirty=0 age_ms=';
for (let text in [ '', slot + '43200001', slot + 'invalid', 'slot[  3] mac=' + bare ]) {
	global.__nnp = text;
	check('no stock link for ' + text, stockIp(), '');
}
global.__nnp = 'slot[1] onu=3 age_ms=300000 gem=0x0103 vid=0 mac=00:00:5e:00:53:40';
check('reordered NNP fields', stockIp(), '192.0.2.34');
global.__nnp = 'active=2\n' + global.__nnp;
check('truncated NNP table', stockIp(), '');
global.__nnp = replace(slot + '1', 'gem=0x0103', 'gem=0x0102');
check('inconsistent NNP data GEM', stockIp(), '');
global.__nnp = slot + '43200000';
check('NNP age limit', stockIp(), '192.0.2.34');
global.__nnp = slot + '300001';
check('NNP entry retained past freshness cutoff', t.fttr_read_web_maps().fdb[0]?.age > 300, true);
global.__nnp = readfile(`${dir}/fdb`);
const maps = t.fttr_read_web_maps();
check('NNP slot age in seconds', maps.fdb[3]?.age, 300);
check('NNP slot MAC', maps.fdb[3]?.mac, '00:00:5e:00:53:40');
check('NNP slot GEM', maps.fdb[3]?.gem, 259);
check('NNP slot ONU', maps.fdb[3]?.onu, 3);
check('NNP slot VLAN', maps.fdb[5]?.vid, 4000);

/* ZWRT slave, LAN address only in ARP (no lease), zmeshd down */
let w = t.fttr_onu_web(by_sn.TSTA00000001, maps, mg);
check('arp-only ip', w.ip, '192.0.2.47');
check('arp-only source', w.source, 'lan');
check('arp-only path', w.path, '/cgi-bin/luci/');
check('arp-only zwrt', w.zwrt, true);

/* ZWRT slave whose br-lan MAC was changed: lease found by DUID-LL */
w = t.fttr_onu_web(by_sn.TSTA00000002, maps, mg);
check('duid ip', w.ip, '192.0.2.66');
check('duid source', w.source, 'lan-duid');

/* ZWRT slave with no LAN address: management lease (LAN may reach it) */
w = t.fttr_onu_web(by_sn.TSTA00000003, maps, mg);
check('mgmt ip', w.ip, '198.51.100.30');
check('mgmt source', w.source, 'mgmt');

/* br-lan MAC in ARP but not in the FTTR FDB (copper-learned / aged) */
w = t.fttr_onu_web(by_sn.TSTA00000006, maps, mg);
check('no-fdb ip', w.ip, '192.0.2.78');

/* Same with LAN access off: no link */
w = t.fttr_onu_web(by_sn.TSTA00000003, maps, { reachable: false, net: mg.net, mask: mg.mask });
check('mgmt unreachable', w.ip, '');

/* Stock slave: the lease behind its ONU whose hostname holds the model */
w = t.fttr_onu_web(by_sn.TSTB00000004, maps, mg);
check('stock ip', w.ip, '192.0.2.34');
check('stock path', w.path, '/');
check('stock source', w.source, 'stock-lan');

/* Hostile values from the daemon never come out as an address */
w = t.fttr_onu_web(by_sn.TSTA00000005, maps, mg);
check('hostile ip', w.ip, '');
check('non-object', t.fttr_onu_web(null, maps, mg).ip, '');

/* Whole topology, zmeshd down: OMCI rows carry the address */
uci.load('zmesh');
const g = uci.get_all('zmesh', 'global') || {};
by_sn.TSTA00000001.onu_tx_dbm = 2;
by_sn.TSTA00000002.onu_rx_dbm = 0;
by_sn.TSTA00000003.onu_rx_dbm = -29;
by_sn.TSTB00000004.onu_rx_dbm = ' ';
by_sn.TSTA00000005.onu_rx_dbm = false;
by_sn.TSTA00000006.onu_rx_dbm = -40;
let topo = t.build_topology_nodes(uci, g, {}, [], 'disabled', []);
const rows = {};
for (let n in topo.nodes)
	if (n.fttr_sn)
		rows[n.fttr_sn] = n;
check('missing RX', rows.TSTA00000001.onu_rx_dbm === null, true);
check('TX only', rows.TSTA00000001.onu_tx_dbm, 2);
check('missing RX health', rows.TSTA00000001.optical_health, 'unknown');
check('real RX zero', rows.TSTA00000002.onu_rx_dbm === 0, true);
check('overload RX', rows.TSTA00000002.optical_health, 'overload');
check('no light', rows.TSTA00000006.optical_health, 'no_light');
check('weak count including no light', topo.fttr.weak_count, 2);
check('missing TX', rows.TSTA00000002.onu_tx_dbm === null, true);
check('weak RX', rows.TSTA00000003.optical_health, 'weak');
check('empty RX', rows.TSTB00000004.onu_rx_dbm === null, true);
check('boolean RX', rows.TSTA00000005.onu_rx_dbm === null, true);
check('row arp-only ip', rows.TSTA00000001?.ip, '192.0.2.47');
check('row arp-only proto', rows.TSTA00000001?.proto, 'fttr-omci');
check('row arp-only zwrt', rows.TSTA00000001?.fttr_zwrt, true);
check('row stock ip', rows.TSTB00000004?.ip, '192.0.2.34');
check('row stock zwrt', rows.TSTB00000004?.fttr_zwrt, false);
check('row hostile ip', rows.TSTA00000005?.ip, '');

/* zmeshd up: an agent with no reported IP merges by its br-lan AL MAC and
 * gets the LAN address; one with a reported IP keeps it
 */
const raw = [
	{ node_id: '02:00:5e:00:53:18', al_mac: '02:00:5e:00:53:18', proto_id: 'zmesh-ext', role: 'agent', online: true, ip: '' },
	{ node_id: '02:00:5e:00:53:28', al_mac: '02:00:5e:00:53:28', proto_id: 'zmesh-ext', role: 'agent', online: true, ip: '192.0.2.99', gpon_sn: 'TSTA00000002' },
	{ node_id: '02:00:5e:00:53:88', al_mac: '02:00:5e:00:53:88', proto_id: 'zmesh-ext', role: 'agent', online: true, ip: '', gpon_sn: 'TSTA00000003' },
	/* wired Lite slave, no ONU: address by its AL MAC (ARP only) */
	{ node_id: '02:00:5e:00:53:60', al_mac: '02:00:5e:00:53:60', proto_id: 'zmesh-ext', role: 'agent', online: true, ip: '' }
];
topo = t.build_topology_nodes(uci, g, {}, raw, 'disabled', []);
const nodes = {};
for (let n in topo.nodes)
	nodes[n.node_id] = n;
check('merged overload RX', nodes['02:00:5e:00:53:28']?.optical_health, 'overload');
check('merged missing RX', nodes['02:00:5e:00:53:18']?.optical_health, 'unknown');
check('merged by br mac', nodes['02:00:5e:00:53:18']?.fttr_sn, 'TSTA00000001');
check('merged ip', nodes['02:00:5e:00:53:18']?.ip, '192.0.2.47');
check('merged zwrt', nodes['02:00:5e:00:53:18']?.fttr_zwrt, true);
check('agent ip kept', nodes['02:00:5e:00:53:28']?.ip, '192.0.2.99');
/* Merged by SN, AL MAC with no lease or ARP: the ONU's own address */
check('merged fallback ip', nodes['02:00:5e:00:53:88']?.ip, '198.51.100.30');
check('merged fallback source', nodes['02:00:5e:00:53:88']?.ip_source, 'mgmt');
check('wired ip', nodes['02:00:5e:00:53:60']?.ip, '192.0.2.80');
check('wired not merged', nodes['02:00:5e:00:53:60']?.fttr_merged, null);
check('no omci duplicate', rows.TSTA00000001 != null && !length(filter(topo.nodes, (n) => n.node_id == 'fttr-tsta00000001')), true);

/* A remembered ONU may be offline while its agent is reachable over a new
 * backhaul. Keep one node, without the old management address or blocked flag. */
const seen = raw[2];
function moved(kind, port, online, hops) {
	const item = { ...seen, backhaul_type: kind, backhaul_port: port, online, hops };
	const result = t.build_topology_nodes(uci, g, {}, [ item ], 'disabled', []);
	check('one row for the agent on ' + port, length(result.nodes), 2);
	return result.nodes[1];
}
const onu = by_sn.TSTA00000003;
global.__fake_fttr = { running: true, onus: [ onu ] };
check('online FTTR still wins', moved('wifi_4addr', 'phy1-ap0.sta1', true).backhaul_type, 'fttr');
global.__fake_fttr.onus = [ { ...onu, online: false, state: 'OFFLINE', blocked: true } ];
for (let c in [ [ 'wifi_4addr', 'phy1-ap0.sta1', 'wds' ], [ 'mwds', 'wds0', 'mwds' ],
		[ 'wifi_ie', '', 'mwds' ], [ '80211s', 'mesh0', '80211s' ], [ 'wired', 'lan2', 'wired' ] ]) {
	const node = moved(c[0], c[1], true);
	check('active backhaul ' + c[0], node.backhaul_type, c[2]);
	check('active port ' + c[0], node.backhaul_port, uc(c[1]));
	check('no stale FTTR data ' + c[0], !node.fttr_merged && !node.blocked && !node.ip, true);
}
for (let port in [ 'fttr0', 'fttr0.4090', '' ])
	check('no evidence of LAN failover ' + port, moved('wired', port, true).backhaul_type, 'fttr');
check('offline agent still matches the ONU', moved('wifi_4addr', 'phy1-ap0.sta1', false).backhaul_type, 'fttr');

/* Older status replies can have a port but no link type. */
global.__fake_fttr = { running: true, onus: [] };
for (let port in [ 'phy1-ap0.sta1', 'WDS1', 'APCli0', 'radio-wds0', 'br_wds0' ])
	check('4addr fallback on ' + port, moved(null, port, true).backhaul_type, 'wds');
check('explicit wired takes priority over a WDS port', moved('wired', 'phy1-ap0.sta1', true).backhaul_type, 'wired');
check('the first hop is not proof of WDS on a second hop', moved(null, 'phy1-ap0.sta1', true, 2).backhaul_type, 'wired');
check('mesh0 fallback', moved(null, 'mesh0', true).backhaul_type, '80211s');

print(fails ? `FAILED ${fails}\n` : 'ALL OK\n');
exit(fails ? 1 : 0);
