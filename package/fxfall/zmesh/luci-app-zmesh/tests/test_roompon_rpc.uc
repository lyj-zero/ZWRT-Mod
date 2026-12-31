'use strict';
/*
 * Host harness for the luci.zmesh RoomPON methods (roompon_query,
 * roompon_call, roompon_result, roompon_apply) and of switching Mesh off with
 * RoomPON on, against a fake zmesh-ctl. Run by
 * tests/test_roompon_rpc.sh.
 *
 *   ucode tests/test_roompon_rpc.uc <luci.zmesh stub> <dir>
 */
import { readfile, unlink, writefile } from 'fs';

const m = loadfile(ARGV[0])()['luci.zmesh'];
const D = ARGV[1];
let fails = 0;

function check(c, what) {
	print((c ? 'ok    ' : 'FAIL  ') + what + '\n');
	if (!c) fails++;
}

function last_args() {
	return trim(readfile(D + '/ctl.args') || '');
}

/* the JSON zmesh-ctl got after "mod-call zte_oem" */
function last_params() {
	const a = last_args();
	const i = index(a, 'mod-call zte_oem ');
	return i < 0 ? null : json(substr(a, i + 17));
}

function reply(txt) {
	writefile(D + '/ctl.reply', txt);
}

reply('{"jsonrpc":"2.0","result":{"status":0,"data":{"listening":true}}}');
let r = m.roompon_query.call({ args: { op: 'status' } });
check(r.status == 0 && r.data.listening == true, 'query status: answer passed on');
check(last_params()?.op == 'status' && length(last_params()) == 1, 'query status: zmesh-ctl mod-call zte_oem {op}');

r = m.roompon_query.call({ args: { op: 'reboot', args: { mac: 'x', confirm: 'reboot' } } });
check(r.status == 3, 'query: a write op is refused (read ACL)');
r = m.roompon_call.call({ args: { op: 'status' } });
check(r.status == 3, 'call: only the slave ops');
r = m.roompon_call.call({ args: { op: 'nosuch' } });
check(r.status == 3, 'call: unknown op refused');
r = m.roompon_call.call({ args: { op: 'reset', args: { mac: 'x', confirm: 'reset' } } });
check(r.status == 3, 'call: reset (factory reset) not offered to LuCI');
r = m.roompon_call.call({ args: { op: 'push', args: { mac: 'x' } } });
check(r.status == 3, 'call: push (raw frames) not offered to LuCI');

reply('{"jsonrpc":"2.0","result":{"status":0,"ticket":5}}');
r = m.roompon_call.call({ args: { op: 'clients', args: { mac: 'aa:bb:cc:dd:ee:ff', op: 'reboot' } } });
check(r.ticket == 5, 'call clients: ticket passed on');
let a = last_params();
check(a.op == 'clients' && a.mac == 'aa:bb:cc:dd:ee:ff', 'call: args go along, op cannot be overridden');

reply('{"jsonrpc":"2.0","result":{"status":0,"pending":true}}');
r = m.roompon_result.call({ args: { ticket: 5 } });
check(r.pending == true && last_params()?.op == 'result' && last_params()?.ticket == 5, 'result: ticket asked for');
r = m.roompon_result.call({ args: {} });
check(r.status == 2, 'result without a ticket refused');

writefile(D + '/rp/1.json', '{"big":"x"}');
reply(sprintf('{"jsonrpc":"2.0","result":{"status":0,"file":"%s/rp/1.json"}}', D));
r = m.roompon_result.call({ args: { ticket: 6 } });
check(r.status == 0 && r.data.big == 'x' && readfile(D + '/rp/1.json') == null,
	'big answer read from its file, the file removed');
reply(sprintf('{"jsonrpc":"2.0","result":{"status":0,"file":"%s/rp/../ctl.reply"}}', D));
r = m.roompon_result.call({ args: { ticket: 6 } });
check(r.status == 9 && r.data == null, 'answer file outside the RoomPON dir refused');
reply('{"jsonrpc":"2.0","error":{"code":-32601,"message":"no such module"}}');
r = m.roompon_query.call({ args: { op: 'list' } });
check(r.status == 9 && r.error == 'no such module', 'zmeshd error passed on as status 9');
reply('{"jsonrpc":"2.0","error":{"code":-32002,"message":"management-only mode (Mesh off)"}}');
r = m.get_dashboard.call({ args: {} });
check(r.service_running == false, 'dashboard: a management-only zmeshd is not a running Mesh');

/* zmeshd service: run <call> with this RoomPON state, return the commands */
function service_calls(mark, section, sock, fn) {
	writefile(D + '/etc/zmesh', "config zmesh 'global'\n\toption enabled '1'\n\toption role 'controller'\n" +
		(section || ''));
	unlink(D + '/mark');
	if (mark)
		writefile(D + '/mark', '');
	unlink(D + '/sock');
	if (sock)
		writefile(D + '/sock', '');
	global.calls = [];
	const res = fn();
	return { res, cmds: join('\n', filter(global.calls, (c) => index(c, '/etc/init.d/zmeshd') >= 0)) };
}
const ON = "config roompon 'roompon'\n\toption enabled '1'\n";
const OFF = "config roompon 'roompon'\n\toption enabled '0'\n";
const NOOPT = "config roompon 'roompon'\n";
const mesh_off = () => m.save_quick.call({ args: { payload: { enabled: false, ssid: 'Mesh-Test' } } });
const apply = () => m.roompon_apply.call({ args: {} });

let s = service_calls(true, ON, true, mesh_off).cmds;
check(index(s, 'zmeshd enable ') >= 0 && index(s, 'zmeshd restart') >= 0 && index(s, 'disable') < 0,
	'Mesh off, RoomPON on: zmeshd stays enabled');
s = service_calls(true, NOOPT, true, mesh_off).cmds;
check(index(s, 'zmeshd restart') >= 0 && index(s, 'disable') < 0,
	'Mesh off, RoomPON without the option: on by default, zmeshd stays enabled');
for (let c in [ [ true, OFF, 'off' ], [ true, null, 'not configured' ], [ false, ON, 'not built in' ] ]) {
	s = service_calls(c[0], c[1], true, mesh_off).cmds;
	check(index(s, 'zmeshd disable') >= 0 && index(s, 'zmeshd stop') >= 0 && index(s, 'restart') < 0,
		'Mesh off, RoomPON ' + c[2] + ': zmeshd disabled and stopped');
}
s = service_calls(true, ON, false, apply);
check(s.res.enabled == true && index(s.cmds, 'zmeshd enable ') >= 0 && index(s.cmds, 'zmeshd reload') >= 0,
	'apply: RoomPON on, zmeshd not running: enabled and started');
for (let section in [ ON, OFF ]) {
	s = service_calls(true, section, true, apply);
	check(s.res.enabled === (section == ON) && s.cmds == '/etc/init.d/zmeshd reload >/dev/null 2>&1',
		'apply: reload running zmeshd once without enabling or restarting it, RoomPON ' +
		(section == ON ? 'on' : 'off'));
}
s = service_calls(true, OFF, false, apply);
check(s.res.enabled == false && s.cmds == '', 'apply: RoomPON off: nothing started');

/* EasyMesh WDS can run without the 802.11s helper. */
const policy = (mode, extra) => m.save_advanced.call({ args: { payload: { backhaul_mode: mode, ...(extra || {}) } } });
const have = () => m.get_config.call({ args: {} });
const reloads = () => length(filter(global.calls, (c) => index(c, '/etc/init.d/zmesh-backhaul reload') >= 0));
reply('{"jsonrpc":"2.0","result":{"ok":true}}');
service_calls(false, "\toption mesh_id 'KeepThis'\n\toption backhaul_channel '149'\n\toption mesh_rssi_threshold '-71'\n", true, () => {
	check(have().backhaul_available === false, 'backhaul: package missing is shown');
	check(policy('auto').ok && have().backhaul_mode == 'auto', 'backhaul: allow WDS without the 802.11s package');
	check(policy('wireless').ok && have().backhaul_mode == 'wireless', 'backhaul: wireless WDS only');
	check(policy('wired').ok && have().backhaul_mode == 'wired', 'backhaul: turn WDS off again');
	let cfg = have();
	check(cfg.mesh_id == 'KeepThis' && cfg.mesh_rssi_threshold == -71 && cfg.backhaul_channel == '149',
		'backhaul: WDS leaves stored 802.11s settings alone');
	check(reloads() == 0, 'backhaul: no watcher without the helper');
	writefile(D + '/backhaul', '');
	check(!policy('auto', { backhaul_channel: '52' }).ok, 'backhaul: 802.11s still rejects a new DFS channel');
	check(have().backhaul_available === true && policy('auto').ok !== false && have().backhaul_mode == 'auto',
		'backhaul: auto with the package');
	check(reloads() == 1 && policy('auto').ok && reloads() == 1, 'backhaul: start the watcher once');
	check(policy('wired').ok && reloads() == 2, 'backhaul: switching to wired removes mesh0');
	check(policy('auto').ok && reloads() == 3, 'backhaul: switching back starts the watcher');
	check(mesh_off().ok && reloads() == 4 && mesh_off().ok && reloads() == 4,
		'backhaul: stop the watcher once when Mesh is disabled');
	const on = (role) => m.save_quick.call({ args: { payload: {
		enabled: true, role, ssid: 'Mesh-Test', smart_connect: true, encryption: 'none'
	} } });
	check(on('controller').ok && reloads() == 5, 'backhaul: re-enabling Mesh resumes the watcher');
	check(on('agent').ok && reloads() == 6 && on('agent').ok && reloads() == 6,
		'backhaul: the controller releases mesh0 once when becoming an agent');
	check(on('controller').ok && reloads() == 7, 'backhaul: returning to controller resumes the watcher');
	const env = getenv;
	global.getenv = (k) => k == 'ZMESH_DRY_RUN' ? '1' : env(k);
	check(policy('wired').ok && policy('auto').ok && mesh_off().ok && on('controller').ok && reloads() == 7,
		'backhaul: dry runs never touch the watcher');
	global.getenv = env;
	unlink(D + '/backhaul');
	check(policy('auto').ok !== false, 'backhaul: package removed later, the rest can still be saved');
	return {};
});

/* The user already runs an 802.11s iface. Saving unrelated settings must
 * neither switch it off nor install a second mesh0 policy over it. */
const preset = "\toption mesh_id 'Preset'\n\toption mesh_key 'preset-test'\n" +
	"\toption backhaul_channel '149'\n\toption mesh_rssi_threshold '-71'\n";
service_calls(false, preset, true, () => {
	const manual = "config wifi-device 'radio1'\n\toption channel '100'\n" +
		"config wifi-iface 'user_mesh'\n\toption mode 'mesh'\n\toption device 'radio1'\n" +
		"\toption mesh_id 'Custom'\n\toption key 'manual-test'\n\toption mesh_rssi_threshold '-65'\n";
	writefile(D + '/etc/wireless', manual);
	check(have().uci_mesh_backhaul && !have().backhaul_available, 'backhaul: existing UCI mesh without helper');
	const saved = m.save_advanced.call({ args: { payload: { roam_11r_mode: '0' } } });
	check(saved.ok && have().uci_mesh_backhaul && readfile(D + '/etc/wireless') == manual,
		'backhaul: unrelated save preserves the manual mesh');
	check(!policy('auto').ok && have().uci_mesh_backhaul && readfile(D + '/etc/wireless') == manual,
		'backhaul: no automatic takeover of a manual mesh without the helper');
	check(policy('wireless').ok && have().mesh_id == 'Custom' && have().mesh_rssi_threshold == -65 &&
		readfile(D + '/etc/wireless') == manual, 'backhaul: omitted fields preserve manual settings');
	writefile(D + '/backhaul', '');
	const before = readfile(D + '/etc/zmesh');
	for (let ch in [ '100', '36' ])
		check(!policy('auto', { backhaul_channel: ch, mesh_id: 'Custom', mesh_rssi_threshold: -65 }).ok &&
			readfile(D + '/etc/zmesh') == before && readfile(D + '/etc/wireless') == manual && have().uci_mesh_backhaul,
			'backhaul: helper never takes over an active UCI mesh on channel ' + ch);
	check(policy('wireless').ok && have().uci_mesh_backhaul && have().backhaul_channel == '100' &&
		readfile(D + '/etc/wireless') == manual, 'backhaul: installing the helper leaves the manual channel alone');
	check(policy('wireless', { backhaul_channel: '100', mesh_id: 'Updated', mesh_rssi_threshold: -68 }).ok &&
		have().uci_mesh_backhaul && have().mesh_id == 'Updated' && have().mesh_rssi_threshold == -68,
		'backhaul: existing manual mesh can still be edited');
	/* Older clients submit the manual fields on the first save. On a second
	 * save the manual interface is already disabled and the form omits them. */
	const current = have();
	check(policy('wired', { mesh_id: current.mesh_id, mesh_key: current.mesh_key,
		mesh_rssi_threshold: current.mesh_rssi_threshold }).ok && !have().uci_mesh_backhaul,
		'backhaul: selecting wired explicitly disables the manual interface');
	const kept = () => {
		const cfg = have();
		return cfg.mesh_id == 'Preset' && cfg.mesh_key == 'preset-test' &&
			cfg.backhaul_channel == '149' && cfg.mesh_rssi_threshold == -71;
	};
	check(kept(), 'backhaul: manual values never replace mesh0 presets');
	check(policy('wired').ok && kept(), 'backhaul: a second wired save keeps the presets too');
	check(reloads() == 0, 'backhaul: no mesh0 watcher for a manual mesh');
	unlink(D + '/backhaul');
	return {};
});

print(fails + ' failure(s)\n');
exit(fails ? 1 : 0);
