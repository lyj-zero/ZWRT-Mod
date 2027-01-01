'use strict';
/* Run by tests/test_quick_rpc.sh: ucode test_quick_rpc.uc <luci.zmesh stub> <dir> */
import { mkdir, readfile, rmdir, unlink, writefile } from 'fs';
import { cursor } from 'uci';

global.__router = true;
global.__sched = {};
global.__sched_reload = 0;
global.__sync = 0;
global.__ensure = 0;
global.__kick = 0;
global.__resume = 0;
global.__leds = [];

const D = ARGV[1];
let rpc = replace(readfile(ARGV[0]), '/var/run/zmesh/guest-end', D + '/guest-end');
rpc = replace(rpc, 'function resume_zmesh_agent() {', 'function resume_zmesh_agent() { global.__resume++; return;');
const m = loadstring(rpc)()['luci.zmesh'];
let fails = 0;

function check(got, want, what) {
	const g = sprintf('%J', got), w = sprintf('%J', want);
	print((g == w) ? `ok    ${what}\n` : `FAIL  ${what}: ${g}, want ${w}\n`);
	if (g != w) fails++;
}

function conf(more) {
	writefile(D + '/etc/zmesh', "config zmesh 'global'\n\toption enabled '1'\n\toption role 'controller'\n" +
		"\toption onboard_state 'configured'\n\toption ssid 'Home'\n\toption passphrase 'pass-2g-1234'\n" + (more || ''));
}

function glob_opt(o) {
	const u = cursor(D + '/etc', D + '/save');
	return u.get('zmesh', 'global', o);
}

function quick(p) {
	return m.save_quick.call({ args: { payload: {
		enabled: true, role: 'controller', ssid: 'Home', key: 'pass-2g-1234', encryption: 'sae-mixed',
		smart_connect: true, ...p
	} } });
}

/* Commands zmesh-ctl got that change something */
function sent() {
	return filter(split(trim(readfile(D + '/ctl.args') || ''), '\n'), (l) => index(l, 'node-action') == 0);
}

/* The native wireless page only receives the link decision. */
function wifi_hint(extra, role, enabled) {
	writefile(D + '/etc/zmesh', "config zmesh 'global'\n\toption enabled '" + (enabled ?? '1') +
		"'\n\toption role '" + (role || 'controller') + "'\n\toption bridge 'test-hint'\n" + (extra || ''));
	return m.get_wifi_hint.call({});
}

check(wifi_hint("option arch_mode 'zmesh_hybrid'\noption onboard_state 'standalone'\n"), { show: false }, 'wireless hint: untouched controller');
check(wifi_hint("option arch_mode 'easymesh_std'\n"), { show: true }, 'wireless hint: EasyMesh selected');
check(wifi_hint("option onboard_state 'configured'\n"), { show: true }, 'wireless hint: configured controller');
check(wifi_hint("config node 'peer'\n"), { show: true }, 'wireless hint: adopted node');
writefile(D + '/etc/zte_fttr', "config fttr 'global'\noption enabled '1'\n");
check(wifi_hint(), { show: true }, 'wireless hint: FTTR master before profile setup');
check(wifi_hint(null, 'main'), { show: true }, 'wireless hint: legacy controller');
check(wifi_hint(null, 'controller', '0'), { show: false }, 'wireless hint: Mesh disabled');
for (let role in [ 'master', 'auto', 'agent', 'slave', 'unknown' ])
	check(wifi_hint(null, role), { show: false }, 'wireless hint: no controller link for ' + role);
check(wifi_hint("option user_disabled '1'\n"), { show: false }, 'wireless hint: paused');
check(wifi_hint("option fttr_slave '1'\n"), { show: false }, 'wireless hint: FTTR slave');
check(wifi_hint("config wlan_profile 'ac'\noption enabled '0'\n"), { show: false }, 'wireless hint: AC owns Wi-Fi');
writefile(D + '/etc/network', "config interface 'lan'\noption fttr_slave '1'\n");
check(wifi_hint(), { show: false }, 'wireless hint: legacy FTTR slave');
writefile(D + '/etc/network', '');
writefile(D + '/etc/zte_fttr', '');

/* 1. Guest Wi-Fi: only where the unit routes; the auto-off time starts again */
conf();
global.__router = false;
let r = quick({ guest_enabled: true, guest_ssid: 'Visitors' });
check([ r.ok, glob_opt('guest_enabled') ], [ false, null ], 'no router: guest refused');
check(quick({}).ok, true, 'no router: saving without guest');
check(m.get_config.call({}).guest_supported, false, 'no router: the page is told');
global.__router = true;
const guest = { guest_enabled: true, guest_ssid: 'Visitors', guest_duration_hours: 2 };
const until = (v) => { const u = cursor(D + '/etc', D + '/save'); u.set('zmesh', 'global', 'guest_until', v); u.commit('zmesh'); };
r = quick(guest);
check([ r.ok, glob_opt('guest_enabled'), glob_opt('guest_duration_hours') ], [ true, '1', '2' ], 'guest with auto-off');
until('1000'); quick(guest);
check(glob_opt('guest_until'), '1000', 'auto-off: another save does not extend it');
quick({ ...guest, guest_duration_hours: 4 });
check(glob_opt('guest_until'), null, 'auto-off: a new time starts now');
until('1000'); quick({ ...guest, guest_enabled: false });
check(glob_opt('guest_until'), null, 'auto-off: gone with the guest');
check(global.__sched_reload > 0, true, 'the schedule service is told');

/* 2. What is off by schedule, and what zmesh-sched asks for */
global.__sched = { all: true, guest: false, led: true, guest_left: 90 };
const d = m.get_dashboard.call({});
check([ d.sched_mute_all, d.sched_mute_guest, d.sched_mute_led, d.guest_remaining_sec ], [ true, false, true, 90 ], 'dashboard: schedule');
global.__sched = {};
const S = '02:00:00:00:00:21', C = '02:00:00:00:00:22';
const node = (mac, led) => ({ al_mac: mac, online: true, proto_id: 'zmesh_ext', capabilities: { led } });
writefile(D + '/nodes', sprintf('%J', { jsonrpc: '2.0', result: { nodes: [ node(S, true), node(C, false) ] } }));
const apply = (a) => { writefile(D + '/ctl.args', ''); global.__leds = []; m.sched_apply.call({ args: a }); return sent(); };
check([ apply({ led: false, nodes: true }), global.__leds ], [ [ `node-action ${S} led_off` ], [ [ false, false ] ] ], 'schedule: LEDs off, not stored');
check([ apply({ led: true }), global.__leds ], [ [], [ [ true, false ] ] ], 'schedule: LEDs of this unit only');
writefile(D + '/ctl.args', ''); global.__leds = [];
r = m.mesh_action.call({ args: { payload: { cmd: 'all_leds_off' } } });
check([ r.ok, r.affected_remote, sent(), global.__leds ], [ true, 1, [ `node-action ${S} led_off` ], [ [ false, true ] ] ], 'all LEDs off: stored');

/* 3. MAC list: a client blocked by hand is on the local APs too; MLO is told */
conf();
global.__sync = 0;
r = m.client_action.call({ args: { payload: { mac: C, action: 'block' } } });
check([ r.ok, r.acl_mode, r.count, glob_opt('acl_mac'), global.__sync ], [ true, 'deny', 1, [ C ], 1 ], 'client blocked: list written, APs synced');
check(index(r.warning, '网线') >= 0, true, 'blocked client without Wi-Fi: warned');
const cli = (...ct) => {
	const nn = map(ct, (t, i) => ({ ...node([ S, '02:00:00:00:00:23' ][i], true), clients: [ { mac: C, conn_type: t } ] }));
	writefile(D + '/nodes', sprintf('%J', { jsonrpc: '2.0', result: { nodes: nn } }));
	return index(m.client_action.call({ args: { payload: { mac: C, action: 'ban' } } }).warning, '网线') >= 0;
};
check([ cli('wifi'), cli('wired'), cli('wired', 'wifi'), cli('wifi', 'wired') ], [ false, true, false, false ], 'only a client that is not on Wi-Fi: warned');
global.__sync = 0;
r = m.client_action.call({ args: { payload: { mac: C, action: 'unban' } } });
check([ r.ok, r.count, glob_opt('acl_mac'), global.__sync ], [ true, 0, null, 1 ], 'client unblocked');
/* The list saved on the page: nodes without it are told what changed, before zmeshd restarts */
const X = '02:00:00:00:00:24', Y = '02:00:00:00:00:25';
const bnode = (mac, proto, block) => ({ al_mac: mac, online: true, proto_id: proto, capabilities: { block } });
writefile(D + '/nodes', sprintf('%J', { jsonrpc: '2.0', result: { nodes: [
	bnode(S, 'zte_oem', true), bnode(X, 'zmesh_ext', true), bnode(Y, 'easymesh', false) ] } }));
const save = (mode, ...macs) => {
	writefile(D + '/ctl.args', '');
	const res = m.save_advanced.call({ args: { payload: { acl_mode: mode, acl_macs: macs } } });
	return res.ok ? sent() : res;
};
const acl_req = (act, mac) => `node-action ${S} ${act} ` + sprintf('%J', { sta_mac: mac });
check(save('deny', C, X), [ acl_req('block', C), acl_req('block', X) ], 'list saved: new entries sent');
check(save('deny', C), [ acl_req('unblock', X) ], 'entry taken off: unblocked');
check(save('deny', C), [], 'same list: nothing sent');
check(save('disabled', C), [ acl_req('unblock', C) ], 'list off: unblocked');
conf("config node\n\toption node_id '" + Y + "'\n\toption alias 'Attic'\n");
r = m.client_action.call({ args: { payload: { mac: C, action: 'ban' } } });
check([ r.ok, r.remote_dispatched, index(r.warning, '：Attic') >= 0 ], [ true, 2, true ], 'a node that cannot block: named');
/* While a whitelist is on, zmeshd reports block false for all of these */
writefile(D + '/nodes', sprintf('%J', { jsonrpc: '2.0', result: { nodes: [
	bnode(X, 'easymesh', false), bnode(S, 'tplink_tpds', false) ] } }));
save('allow', C);
check(save('deny', C), [ acl_req('block', C) ], 'whitelist to blacklist: TP-Link told');
/* zmeshd takes the list of an ac_guard section, which the upgrade makes, before the one in global */
conf("config ac_guard 'security'\n\toption acl_mode 'deny'\n\tlist acl_macs '" + X + "'\n");
const guard = () => { const u = cursor(D + '/etc', D + '/save'); return [ u.get('zmesh', 'security', 'acl_mode'), u.get('zmesh', 'security', 'acl_macs') ]; };
m.client_action.call({ args: { payload: { mac: C, action: 'ban' } } });
check(guard(), [ 'deny', [ C ] ], 'client blocked: in the guard list too');
m.client_action.call({ args: { payload: { mac: C, action: 'unban' } } });
check(guard(), [ 'deny', null ], 'client unblocked: off the guard list');
save('deny', C, X);
check(guard(), [ 'deny', [ C, X ] ], 'list saved: guard list the same');
/* The security page */
writefile(D + '/ctl.args', '');
r = m.save_ac_guard.call({ args: { payload: { acl_mode: 'deny', acl_macs: [ X ] } } });
check([ r.ok, guard(), glob_opt('acl_mac'), sent() ], [ true, [ 'deny', [ X ] ], [ X ], [ acl_req('unblock', C) ] ], 'security page: every guard section, nodes told');
check(m.get_config.call({}).acl_mlo, false, 'no MLO AP');
writefile(D + '/etc/wireless', "config wifi-iface 'mlo'\n\toption mode 'ap'\n\tlist device 'radio0'\n\tlist device 'radio1'\n");
check(m.get_config.call({}).acl_mlo, true, 'MLO AP: the page warns');

/* 3b. A form filled from wireless has not configured the Mesh profile. */
const fresh = "config zmesh 'global'\n\toption enabled '1'\n\toption role 'controller'\n\toption ssid 'ZMesh'\n";
const source = () => m.get_config.call({}).wifi_profile_source;
writefile(D + '/etc/zmesh', fresh);
check(source(), 'default', 'no local SSID to prefill');
writefile(D + '/etc/wireless', "config wifi-iface 'home'\n\toption mode 'ap'\n\toption network 'lan'\n" +
	"\toption ssid 'Local'\n\toption key 'local-test-key'\n\toption encryption 'psk2'\n");
const form = m.get_config.call({});
check([ form.wifi_profile_source, form.ssid, glob_opt('ssid'), glob_opt('passphrase') ],
      [ 'prefill', 'Local', 'ZMesh', null ], 'prefill leaves Mesh untouched');
const saved = quick({ role: 'main' });
check([ saved.role, saved.wifi_profile_source, source() ], [ 'controller', 'mesh', 'mesh' ], 'successful save replaces prefill and returns the role');
conf("\toption local_wifi 'local-signature'\n");
check(source(), 'mesh', 'a saved profile imported from local APs is not a form prefill');
check(quick({ ssid: 'ZMesh', key: '', encryption: 'none' }).wifi_profile_source, 'default', 'open default still has no profile');
writefile(D + '/etc/zmesh', fresh + "\toption key 'legacy-test-key'\n");
check(source(), 'mesh', 'legacy Mesh key counts as configured');
writefile(D + '/etc/zmesh', fresh + "config wlan_profile 'staff'\n\toption ssid 'Staff'\n\toption enabled '0'\n");
check([ source(), quick({}).wifi_profile_source ], [ 'ac', 'ac' ], 'named AC profile owns Wi-Fi even while disabled');

/* A failed off-to-on save must not wake an unbound agent or lose its pause. */
const failed = loadstring(replace(rpc, /uci\.commit\('zmesh'\)/g, 'false'))()['luci.zmesh'];
writefile(D + '/etc/zmesh', replace(fresh, "enabled '1'", "enabled '0'") +
	"\toption user_disabled '1'\n\toption unbound_role 'agent'\n");
writefile(D + '/etc/zte_mesh', "config zte_mesh 'global'\n\toption user_disabled '1'\n");
writefile(D + '/guest-end', 'active');
const paused = () => cursor(D + '/etc', D + '/save').get('zte_mesh', 'global', 'user_disabled');
global.__ensure = global.__sync = global.__sched_reload = 0;
const denied = failed.save_quick.call({ args: { payload: {
	enabled: true, role: 'controller', ssid: 'Home', key: 'pass-2g-1234', smart_connect: true
} } });
check([ denied.ok, denied.wifi_profile_source, global.__ensure, global.__sync, global.__sched_reload, global.__resume ],
	[ false, null, 0, 0, 0, 0 ], 'failed commit reports no profile and skips Wi-Fi, scheduler and daemons');
check([ glob_opt('enabled'), glob_opt('unbound_role'), glob_opt('user_disabled'), paused(), readfile(D + '/guest-end') ],
	[ '0', 'agent', '1', '1', 'active' ], 'failed commit keeps unbind, both pauses and guest timer');
const retry = quick({});
check([ retry.ok, retry.role, glob_opt('unbound_role'), glob_opt('user_disabled'), paused(), readfile(D + '/guest-end'), global.__resume ],
	[ true, 'agent', null, null, null, null, 1 ], 'successful retry rejoins as agent and clears pauses and guest timer');
unlink(D + '/etc/zte_mesh');

/* 4. An FTTR adoption stops zmeshd even when Mesh is switched back on.
 * A bridged PON alone does not say which service is responsible. */
writefile(D + '/etc/network', "config interface 'lan'\n\toption fttr_slave '1'\n");
const agent = (options) => {
	writefile(D + '/etc/zmesh', "config zmesh 'global'\n\toption role 'agent'\n" + options);
	const s = m.get_dashboard.call({});
	return [ s.fttr_slave, s.fttr_agent, s.service_running, s.fttr_cascade_needed ];
};
const adopted = "\toption fttr_slave '1'\n", meshOn = "\toption enabled '1'\n";
global.__agent = false;
check(agent(meshOn), [ true, false, true, false ], 'ordinary bridged agent still uses zmeshd');
check(agent(meshOn + adopted), [ true, true, false, false ], 'zmeshd cannot stand in for an absent FTTR agent');
global.__agent = true;
check(agent(adopted + "\toption enabled '0'\n"), [ true, true, true, false ], 'adoption runs with zmeshd off');
check(agent(adopted + "\toption user_disabled '1'\n"), [ true, true, false, false ], 'user paused adoption');
writefile(D + '/etc/zte_fttr', "config zte_fttr 'global'\n\toption enabled '1'\n");
check(agent(meshOn + adopted), [ true, true, true, true ], 'relay with local FTTR on and cascade off');
check(agent(meshOn + adopted + "\toption fttr_cascade '1'\n"), [ true, true, true, false ], 'cascade explicitly enabled');
writefile(D + '/ctl.args', '');
const pair = m.mesh_action.call({ args: { payload: { cmd: 'wps_press' } } });
check([ pair.ok, index(pair.error || '', 'FTTR') >= 0, readfile(D + '/ctl.args') ],
	[ false, true, '' ], 'adopted FTTR agent never starts or calls zmeshd for pairing');

/* A cascade-only save keeps the existing role, bind, Wi-Fi and pause state. */
const cascade = (on) => m.save_quick.call({ args: { payload: { fttr_cascade: on } } });
global.__ensure = global.__sync = 0;
agent(adopted + "\toption enabled '0'\n\toption onboard_state 'bound'\n\toption ssid 'Keep'\n");
check([ cascade(true).ok, glob_opt('fttr_cascade'), glob_opt('enabled'), glob_opt('role'),
	glob_opt('onboard_state'), glob_opt('ssid'), global.__ensure, global.__sync, global.__kick ],
	[ true, '1', '0', 'agent', 'bound', 'Keep', 0, 0, 1 ], 'cascade-only save keeps the binding and wakes only zmesh-agent');
check([ cascade(true).ok, global.__kick ], [ true, 1 ], 'no action for unchanged cascade');
agent(adopted + meshOn + "\toption user_disabled '1'\n\toption fttr_cascade '1'\n");
check([ cascade(false).ok, glob_opt('fttr_cascade'), glob_opt('enabled'), glob_opt('user_disabled'), global.__kick ],
	[ true, '0', '1', '1', 1 ], 'cascade change does not resume a paused agent');
check([ quick({}).ok, glob_opt('role'), glob_opt('user_disabled') ], [ false, 'agent', '1' ],
	'a stale controller form cannot overwrite an adopted FTTR agent');
conf();
check([ cascade(true).ok, glob_opt('fttr_cascade'), glob_opt('role'), global.__kick ],
	[ false, null, 'controller', 1 ], 'a stale agent form cannot modify a controller');
check(m.get_dashboard.call({}).fttr_cascade_needed, false, 'ordinary FTTR controller is not a relay');

/* zmesh-agent falls back to zte_mesh only if zmesh lacks the option. */
writefile(D + '/etc/zte_mesh', "config zte_mesh 'global'\n\toption user_disabled '1'\n" +
	"\toption agent_disabled '1'\n\toption fttr_cascade '1'\n\toption fttr_slave '1'\n");
const resume = "\toption user_disabled '0'\n", active = "\toption agent_disabled '0'\n";
check(agent(meshOn + resume + active), [ true, false, true, false ], 'legacy slave flag does not stop zmeshd');
check(agent(adopted + resume), [ true, true, false, false ], 'legacy agent_disabled still applies');
writefile(D + '/ctl.args', '');
check(agent(meshOn + adopted + resume + active), [ true, true, true, false ],
	'explicit zeros override legacy pauses, missing cascade uses legacy value');
check([ m.get_dashboard.call({}).nodes, readfile(D + '/ctl.args') ], [ [], '' ],
	'an adopted node does not expose local controller actions or query zmeshd');
check(m.get_config.call({}).fttr_cascade, true, 'Quick Setup shows the effective cascade state');
check([ cascade(false).ok, glob_opt('fttr_cascade'), m.get_dashboard.call({}).fttr_cascade_needed ],
	[ true, '0', true ], 'cascade can override a legacy 1 with an explicit 0');

/* Only the module loader's flags are changed. In particular, no write
 * to sysfs can make an already-probed card attach or detach. */
conf();
const wed_status = () => m.get_config.call({}).woe;
const wed_save = (enable) => m.save_advanced.call({ args: { payload: { woe_hw_offload: enable } } });
check(wed_status().supported, false, 'WED unavailable without a loaded module');
for (let mod in [ 'mt7915e', 'mt7996e' ]) {
	const path = D + '/modules.d/' + mod, marker = D + '/zmesh-woe-off.' + mod;
	const param = D + '/sys/' + mod + '/parameters/wed_enable';
	const pre = '# preserve\nother_module wed_enable=Y\n' + mod + ' extra=2 ';
	writefile(param, 'Y\n');
	writefile(path, pre + 'wed_enable=Y # card\n');
	mkdir(marker + '.tmp');
	check([ wed_save(false).ok, readfile(path), readfile(marker) ],
		[ false, pre + 'wed_enable=Y # card\n', null ], mod + ' no change if ownership cannot be saved');
	rmdir(marker + '.tmp');
	for (let value in [ 'wed_enable', 'zte_woe_en', 'wed-enable', 'zte-woe-en',
		'wed_enable=N wed_enable=Y', 'wed-enable=N wed_enable=Y', 'zte-woe-en=0 wed_enable=Y', 'wed_enable=Y zte_woe_en=0', 'wed_enable=unexpected',
		'wed_enable=N\n' + mod + ' wed_enable=Y' ]) {
		writefile(path, pre + value + '\n');
		check([ wed_status().supported, wed_save(false).ok, readfile(path) ],
			[ false, true, pre + value + '\n' ], mod + ' keeps ambiguous or malformed entries');
	}
	writefile(path, pre + 'wed_enable=Y # card\n');
	const off = wed_save(false);
	check([ off.ok, off.woe_reboot_required, off.woe.configured, readfile(param), readfile(path) ],
		[ true, true, false, 'Y\n', pre + 'wed_enable=N # card\n' ], mod + ' pending change');
	check([ wed_save(true).ok, readfile(path), readfile(marker) ],
		[ true, pre + 'wed_enable=Y # card\n', null ], mod + ' re-enable explicitly');
	for (let value in [ 'wed_enable=0', 'wed_enable=N', 'wed_enable=n', 'wed_enable=off',
		'wed-enable=N', 'zte_woe_en=0', 'zte-woe-en=0', 'zte-woe_en=N' ]) {
		writefile(path, pre + value + '\n');
		check([ wed_status().manual_off, wed_save(true).ok, readfile(path), readfile(marker) ],
			[ true, true, pre + value + '\n', null ], mod + ' keeps manual ' + value);
	}
	writefile(path, pre + 'wed-enable=Y # keep\n');
	check([ wed_save(false).ok, readfile(path) ],
		[ true, pre + 'wed_enable=N # keep\n' ], mod + ' replaces the hyphenated option only once');
	check([ wed_save(true).ok, readfile(path) ],
		[ true, pre + 'wed_enable=Y # keep\n' ], mod + ' restores the canonical option');
	writefile(path, mod + '\n');
	check(wed_status().configured, mod == 'mt7996e', mod + ' default without an option');
	writefile(marker, 'luci-app-zmesh wrote zte_woe_en=0 in ' + path + '\n');
	writefile(path, mod + ' wed_enable=0\n');
	check([ wed_status().manual_off, wed_save(true).ok, readfile(path) ],
		[ true, true, mod + ' wed_enable=0\n' ], mod + ' ignores stale legacy marker on manual edits');
	writefile(path, mod + ' wed_enable=N\n');
	writefile(marker, 'luci-app-zmesh wrote zte_woe_en=0 in ' + path + '\n');
	check([ wed_save(true).ok, readfile(path), readfile(marker) ],
		[ true, mod + ' wed_enable=Y\n', null ], mod + ' recognizes migrated marker');
	wed_save(false);
	writefile(path, pre + 'wed_enable=N\n');
	check([ wed_save(true).ok, readfile(path) ],
		[ true, pre + 'wed_enable=N\n' ], mod + ' leaves later edits alone');
	unlink(marker);
	unlink(param);
}


exit(fails ? 1 : 0);
