// The notice of view/zmesh/overview.js for a node the join gate refuses: which
// nodes get one, that their names stay text, what the button sends. Also
// verify FTTR agent actions and both controller and agent pairing windows.
// Run: node package/fxfall/zmesh/luci-app-zmesh/tests/admit_ui_test.js
const fs = require('fs');
const path = require('path');
const src = fs.readFileSync(path.join(__dirname, '..', 'htdocs', 'luci-static', 'resources', 'view', 'zmesh', 'overview.js'), 'utf8');
let fails = 0;
const check = (c, w) => { console.log((c ? 'PASS ' : 'FAIL ') + w); if (!c) fails++; };
String.prototype.format = function(...a) { return this.replace(/%[sd]/g, () => a.shift()); };
const E = (tag, attr, kids) => ({ tag, attr, kids });
let writable = true, modal = null, sent = null;
let reply = { ok: true }, notices = [], refreshed = 0;
const shared = require('./load_luci').loadModule(
	path.join(__dirname, '../htdocs/luci-static/resources/zmesh/api.js'),
	{ rpc: { declare: () => () => Promise.resolve({}) } });
const api = new Proxy({
	safeErrorText: shared.safeErrorText,
	confirmModal(title, msg, label, ok) { modal = { title, msg, label, ok }; },
	meshAction(p) { sent = p; return reply instanceof Error ? Promise.reject(reply) : Promise.resolve(reply); }
}, { get: (o, k) => o[k] || (() => '') });
const view = new Function('view', 'dom', 'poll', 'ui', 'api', 'floorplan', 'L', 'E', '_', 'window', src)(
	{ extend: o => o }, {}, {}, { addTimeLimitedNotification(_, n, ms, type) { notices.push([ type, n.kids ]); } }, api,
	new Proxy({}, { get: () => () => '' }),
	{ hasViewPermission: () => writable, url: s => s }, E, s => s, {});
Object.assign(view, { refresh() {}, syncTopoWrapUi() {}, renderRoamingEngineCard: () => '', renderGlobalClientsCard: () => '' });

const walk = (n, f) => { if (Array.isArray(n)) n.forEach(k => walk(k, f)); else if (n && n.tag) { f(n); walk(n.kids, f); } };
const render = (nodes, state = {}) => {
	const r = { btns: [], actions: [], text: [], html: [] };
	walk(view.renderContent({ enabled: true, role: 'controller', nodes, ...state }, null), n => {
		if (n.tag === 'button' && n.kids === 'Allow to Join') r.btns.push(n);
		if (n.tag === 'button') r.actions.push(n.kids);
		if (Array.isArray(n.kids)) r.text.push(...n.kids.filter(k => typeof k === 'string'));
		else if (typeof n.kids === 'string') r.html.push(n.kids);
	});
	return r;
};
const EVIL = '<img src=x onerror=alert(1)>', MAC = '02:00:00:00:00:81';

(async () => {
	let r = render([ { node_id: MAC, alias: EVIL, need_admit: true }, { node_id: '02:00:00:00:00:82', need_admit: false }, { node_id: '02:00:00:00:00:83' } ]);
	check(r.btns.length === 1, 'one notice, for the waiting node only');
	check(r.text.some(t => t.includes(EVIL) && t.includes(MAC)), 'the notice names the node and its MAC');
	check(!r.html.some(t => t.includes('<img')), 'a node name is never passed as HTML');
	check(r.btns[0].attr.disabled === null, 'the button is active');
	r.btns[0].attr.click();
	check(modal && modal.msg.includes(MAC) && sent === null, 'the button asks first');
	await modal.ok();
	check(sent && sent.cmd === 'admit_node' && sent.node_id === MAC, 'confirmed: admit_node for exactly this node');
	const join = 'Join Controller as Agent (120s)', unbind = 'Unbind & Restore Standalone Router';
	const agent = { role: 'agent', fttr_slave: true, service_running: true };
	check(render([], agent).actions.includes(join), 'bridged agent with zmeshd keeps manual pairing');
	check(render([]).actions.includes('Start Pairing (120s)'), 'controller keeps manual pairing');
	const adopted = { ...agent, fttr_agent: true };
	for (const enabled of [ false, true ]) {
		r = render([], { ...adopted, enabled });
		check(r.text.includes('Running · zmesh-agent') && !r.html.includes('Running · zmesh-agent'),
			'FTTR agent running label is text with enabled=' + enabled);
		check(!r.actions.includes(join) && r.actions.filter(s => s === unbind).length === 1,
			'FTTR agent can unbind without a zmeshd pairing button, enabled=' + enabled);
	}
	r = render([], { ...adopted, service_running: false });
	check(r.text.includes('Not running · zmesh-agent') && !r.html.includes('Not running · zmesh-agent'),
		'stopped FTTR agent is not starting zmeshd');
	r = render([], { ...adopted, enabled: false, fttr_unbound: true, service_running: false });
	check(r.actions.includes('Resume Automatic Join'), 'explicitly paused FTTR agent can resume');
	check(render([], { ...agent, fttr_unbound: true, enabled: false }).actions.includes('Resume Automatic Join'),
		'a bridged PON alone cannot hide resume after an unbind');
	r = render([], { ...adopted, fttr_cascade_needed: true });
	check(r.html.some(t => t.includes('FTTR Optical Cascade')), 'relay without cascade gets a hint');
	check(!render([], adopted).html.some(t => t.includes('FTTR Optical Cascade')), 'no cascade hint for ordinary FTTR agents');
	check(!render([ { node_id: MAC, need_admit: true } ], adopted).btns.length,
		'a stale node list cannot offer controller-side admission after FTTR adoption');
	r = render([], { enabled: false });
	check(r.text.includes('Disabled') && !r.html.includes('Disabled'), 'disabled controller stays disabled');
	view.refresh = () => refreshed++;
	for (const mode of [ 'agent_onboard', 'wps' ]) {
		let close;
		walk(view.renderPairPanel({ pair_mode: mode }, 40, null), n => {
			if (n.tag === 'button') close = n.attr.click;
		});
		notices = []; refreshed = 0;
		reply = { ok: true, warning: 'WPS still active' };
		await close();
		check(sent.cmd === 'stop_pair' && notices.some(([t, msg]) => t === 'warning' && msg[0] === reply.warning) &&
			refreshed === 1, mode + ': partial WPS cancellation is visible');
		notices = [];
		reply = { ok: false, error: 'waiting for daemon' };
		await close();
		check(notices.some(([t, msg]) => t === 'danger' && msg[0] === reply.error) && refreshed === 2,
			mode + ': stop failure shown and state refreshed');
	}
	notices = [];
	reply = { ok: true, warning: 'Mesh only' };
	await view.triggerWpsPair(null, 'controller');
	check(sent.cmd === 'wps_press' && notices.some(([t, msg]) => t === 'warning' && msg[0] === reply.warning) &&
		!notices.some(([t]) => t === 'notice'), 'partial start does not announce working WPS');
	notices = [];
	reply = new Error('transport');
	await view.triggerWpsPair(null, 'agent');
	check(!view.busy && notices.some(([t]) => t === 'danger'), 'RPC failure visible and pairing can be retried');
	writable = false;
	check(render([ { node_id: MAC, need_admit: true } ]).btns[0].attr.disabled === 'disabled', 'read-only session: button disabled');
	check(render([]).btns.length === 0, 'nothing without nodes');
	process.exit(fails ? 1 : 0);
})();
