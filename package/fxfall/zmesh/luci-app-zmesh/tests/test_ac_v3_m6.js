// SPDX-License-Identifier: GPL-2.0-only
// M6 Counter-Proof Suite: Enterprise AC views (networks.js, groups.js, nodes.js,
// security.js, overview.js) + strict LuCI 25.12 modal/button/DOM compliance scan
// across ALL 12 production JS files in luci-app-zmesh.
'use strict';
const fs = require('fs');
const path = require('path');

const pkgDir = path.join(__dirname, '..');
const resDir = path.join(pkgDir, 'htdocs', 'luci-static', 'resources');
const jsFiles = [
	path.join(resDir, 'zmesh', 'api.js'),
	path.join(resDir, 'zmesh', 'floorplan.js'),
	path.join(resDir, 'zmesh', 'signal_ie.js'),
	path.join(resDir, 'zmesh', 'coverage.js'),
	path.join(resDir, 'view', 'zmesh', 'overview.js'),
	path.join(resDir, 'view', 'zmesh', 'quick.js'),
	path.join(resDir, 'view', 'zmesh', 'networks.js'),
	path.join(resDir, 'view', 'zmesh', 'groups.js'),
	path.join(resDir, 'view', 'zmesh', 'nodes.js'),
	path.join(resDir, 'view', 'zmesh', 'roompon.js'),
	path.join(resDir, 'view', 'zmesh', 'security.js'),
	path.join(resDir, 'view', 'zmesh', 'advanced.js')
];

let fails = 0;
function assertOk(cond, msg) {
	console.log((cond ? 'PASS ' : 'FAIL ') + msg);
	if (!cond) fails++;
}

/* Strip JS comments without eating '//' inside string/template literals. */
function stripJsComments(src) {
	let out = '', i = 0;
	while (i < src.length) {
		const ch = src[i], nx = src[i + 1];
		if (ch === "'" || ch === '"' || ch === '`') {
			const q = ch;
			out += ch; i++;
			while (i < src.length) {
				const c = src[i];
				out += c; i++;
				if (c === '\\') { if (i < src.length) { out += src[i]; i++; } continue; }
				if (c === q) break;
			}
			continue;
		}
		if (ch === '/' && nx === '/') {
			while (i < src.length && src[i] !== '\n') i++;
			continue;
		}
		if (ch === '/' && nx === '*') {
			i += 2;
			while (i < src.length && !(src[i] === '*' && src[i + 1] === '/')) i++;
			i = Math.min(src.length, i + 2);
			out += ' ';
			continue;
		}
		out += ch; i++;
	}
	return out;
}

/* .childNodes is considered wrapped when read inside Array.from(...) or
 * Array.prototype.<forEach|slice|map>.call(...) on the same statement.
 * Bare `.childNodes` loops/indexing or for-of over raw NodeList stay flagged. */
function countUnwrappedChildNodes(noComments) {
	let count = 0;
	const re = /\.childNodes\b/g;
	let m;
	while ((m = re.exec(noComments))) {
		const prefix = noComments.slice(Math.max(0, m.index - 140), m.index);
		const wrapped = /(?:Array\.from|Array\.prototype\.(?:forEach|slice|map)\.call)\([^;{}\n]*$/.test(prefix);
		if (!wrapped) count++;
	}
	return count;
}

// Counter-proof self-tests of the lint rules themselves (strictness retained).
assertOk(countUnwrappedChildNodes('Array.from(labelLayer.childNodes || []).forEach(fn);') === 0,
	'childNodes lint accepts Array.from wrapper');
assertOk(countUnwrappedChildNodes('Array.prototype.forEach.call(labelLayer.childNodes || labelLayer.children || [], function(lg) {});') === 0,
	'childNodes lint accepts Array.prototype.forEach.call NodeList wrapper');
assertOk(countUnwrappedChildNodes('for (const n of el.childNodes) fn(n);') === 1,
	'childNodes lint still rejects raw for-of over childNodes');
assertOk(countUnwrappedChildNodes('var first = el.childNodes[0];') === 1,
	'childNodes lint still rejects raw childNodes indexing');
assertOk(stripJsComments("const u = 'http://example/x'; // comment\n/* block */ const v = 1;").indexOf('http://example/x') >= 0 &&
	stripJsComments("// only comment\n").trim() === '', 'comment stripper preserves http:// strings and removes comments');

// 1. Strict LuCI 25.12 compliance scan across all 12 JS files in luci-app-zmesh
for (const f of jsFiles) {
	const name = path.basename(f);
	const raw = fs.readFileSync(f, 'utf8');
	const noComments = stripJsComments(raw);

	assertOk(!/\b(?:window\.)?(?:confirm|alert|prompt)\s*\(/.test(noComments), `${name}: 0 confirm/alert/prompt`);
	assertOk(!/\bnew\s+XHR\b|\bXHR\.poll\b/.test(noComments), `${name}: 0 legacy XHR`);
	assertOk(!/_\(\s*['"`]['"`]\s*\)/.test(noComments), `${name}: 0 empty _('')`);
	assertOk(!/['"]cbi-modal\s+[^'"]+['"]/.test(noComments), `${name}: 0 whitespace-joined cbi-modal token`);
	assertOk(countUnwrappedChildNodes(noComments) === 0, `${name}: 0 unwrapped .childNodes without Array.from/forEach.call`);
}

// 2. Render & counter-proof nodes.js uplink anti-lockout port VLAN matrix + offline pre-provision
String.prototype.format = function(...a) { return this.replace(/%[sd]/g, () => a.shift()); };
const kidsOf = k => (Array.isArray(k) ? k.flat(9) : [ k ]).filter(x => x !== '' && x != null);
const E = (tag, attr, kids) => {
	const n = { tag, attr: attr || {}, kids: kidsOf(kids), style: {}, on: {}, checked: !!(attr && attr.checked),
		classList: { add() {}, remove() {} }, setAttribute() {}, removeAttribute() {},
		addEventListener(e, fn) { this.on[e] = fn; } };
	if (tag === 'select') n.value = (n.kids.find(o => o.attr.selected) || { attr: { value: '' } }).attr.value;
	else n.value = n.attr.value || '';
	return n;
};
const walk = (n, fn) => { if (n && n.tag) { fn(n); n.kids.forEach(k => walk(k, fn)); } };
const textOf = n => { const t = []; walk(n, x => t.push(...x.kids.filter(k => typeof k === 'string'))); return t.join('|'); };

let lastModal = null, lastModalClasses = [], savedNodePayload = null;
const ui = {
	showModal(t, k, ...cls) { lastModal = E('div', {}, k); lastModalClasses = cls; },
	hideModal() {},
	createHandlerFn: (ctx, fn) => fn,
	addTimeLimitedNotification() {}
};
const dom = { content(n, k) { n.kids = kidsOf(k); } };
const shared = require('./load_luci').loadModule(
	path.join(__dirname, '../htdocs/luci-static/resources/zmesh/api.js'),
	{ rpc: { declare: () => () => Promise.resolve({}) } });
const api = new Proxy({
	safeErrorText: shared.safeErrorText,
	isOemStockProto: () => false,
	pill: (tone, txt) => E('span', { 'class': 'pill-' + tone }, [ String(txt) ]),
	renderDomainBadges: (doms) => E('div', { 'class': 'doms' }, doms.map(d => E('span', {}, [ d.domain + ':' + d.state ]))),
	saveAcNode: (p) => { savedNodePayload = p; return Promise.resolve({ ok: true }); }
}, { get: (o, k) => o[k] || (() => '') });

const nodesSrc = fs.readFileSync(path.join(resDir, 'view', 'zmesh', 'nodes.js'), 'utf8');
const nodesView = new Function('view', 'dom', 'ui', 'rpc', 'request', 'api', 'L', 'E', '_', 'window', nodesSrc)(
	{ extend: o => o }, dom, ui, {}, {}, api, { url: s => s, resolveDefault: p => Promise.resolve(p) }, E, s => s, { setTimeout() {} });
nodesView.reloadView = () => {};

const acData = {
	uci_groups: [ { id: 'default', name: 'Default Group' }, { id: 'floor2', name: '2F Office' } ],
	devices: [
		{
			al_mac: '02:5a:00:00:00:10',
			name: 'AP-2F-East',
			online: true,
			group_id: 'floor2',
			ports: [
				{ slot: 1, ifname: 'lan1', role: 'uplink', is_uplink: true, up: true, speed_mbps: 2500 },
				{ slot: 2, ifname: 'lan2', role: 'lan', is_uplink: false, up: true, speed_mbps: 1000 }
			],
			domains: [ { domain: 'vap_plan', state: 'applied' }, { domain: 'radio_phy', state: 'clamped' } ]
		},
		{
			al_mac: '02:99:00:00:00:88',
			name: 'Warehouse-PreProv',
			online: false,
			pre_provisioned: true,
			group_id: 'default',
			poe_pse_node: 'local',
			poe_port: 4
		}
	]
};

const rendered = nodesView.renderBody([
	{ enabled: true, local_node_id: '', nodes: [ { node_id: '02:5a:00:00:00:10', role: 'agent', proto: 'zmesh-ext', online: true, radios: [] } ] },
	{},
	acData
], null);
const bodyTxt = textOf(rendered);
assertOk(bodyTxt.includes('Group: floor2') && bodyTxt.includes('vap_plan:applied') && bodyTxt.includes('radio_phy:clamped'),
	'nodes.js renders AP group & 6-domain badges');
assertOk(bodyTxt.includes('Warehouse-PreProv') && bodyTxt.includes('Pre-Provisioned Offline'),
	'nodes.js renders offline pre-provisioned AP card');

nodesView.openAcDeviceModal(acData.devices[0], acData, null);
const modalTxt = textOf(lastModal);
assertOk(lastModalClasses[0] === 'cbi-modal', 'openAcDeviceModal passes standalone cbi-modal token');
assertOk(modalTxt.includes('Uplink Trunk Locked (Anti-Lockout)'), 'uplink port lan1 locked read-only in VLAN matrix');

// Verify only lan2 has a VLAN mode <select> (grpSel is select[0], lan2 modeSel is select[1])
const selects = [];
walk(lastModal, n => { if (n.tag === 'select') selects.push(n); });
assertOk(selects.length === 2, 'only 1 port VLAN mode select rendered (lan1 uplink excluded, lan2 editable)');

// Exercise the save callbacks with a confirmed request, a refusal and legacy replies.
async function checkAcSaveNotices() {
	const form = {
		JSONMap: class {
			section() { return { option: () => ({ value() {}, depends() {} }) }; }
			render() { return Promise.resolve(E('div')); }
			save() { return Promise.resolve(); }
		}
	};
	const modalView = name => new Function('view', 'form', 'ui', 'api', 'E', '_',
		fs.readFileSync(path.join(resDir, 'view', 'zmesh', name + '.js'), 'utf8'))(
		{ extend: o => o }, form, ui, api, E, s => s);
	const profile = { id: 'staff', ssid: 'Staff', has_passphrase: true };
	const cases = [
		[ modalView('groups'), 'openGroupModal', acData.uci_groups[1], 'saveAcGroup', 'AP group policy' ],
		[ modalView('networks'), 'openProfileModal', profile, 'saveAcProfile', 'Wireless network profile' ],
		[ nodesView, 'openAcDeviceModal', acData.devices[0], 'saveAcNode', 'AC device policy' ]
	];
	for (const [ page, open, item, method, subject ] of cases) {
		page.reloadView = () => {};
		for (const ack of [ true, false, undefined, 'true' ]) {
			const reply = { ok: true };
			if (ack !== undefined) reply.daemon_reconciled = ack;
			api[method] = () => Promise.resolve(reply);
			let note, button;
			ui.addTimeLimitedNotification = (t, body, ms, tone) => { note = [ textOf(body), tone ]; };
			await page[open](item, acData, null);
			walk(lastModal, n => {
				if (n.tag === 'button' && /cbi-button-positive/.test(n.attr.class)) button = n;
			});
			await button.attr.click();
			const requested = ack === true;
			const message = subject + (requested ? ' saved. Sync requested.' : ' saved. Sync request unconfirmed.');
			assertOk(note && note[0] === message && note[1] === (requested ? 'notice' : 'warning'),
				method + ' save notice for ' + JSON.stringify(ack));
		}
	}
}

// An adopted FTTR node only needs its local cascade setting. A bridged PON
// without that mark still allows normal Mesh configuration and pairing.
const loadView = name => new Function('view', 'dom', 'ui', 'api', 'L', 'E', '_', 'window',
	fs.readFileSync(path.join(resDir, 'view', 'zmesh', name + '.js'), 'utf8'))(
	{ extend: o => o }, dom, ui, api, { url: s => s, hasViewPermission: () => true }, E, s => s, {});
const quick = loadView('quick'), advanced = loadView('advanced');
let diag = 0;
api.getDiag = () => { diag++; return Promise.resolve({}); };
async function checkFttr(enabled) {
	let sent, note, disabled;
	ui.addTimeLimitedNotification = (t, body, ms, type) => { note = [ textOf(body), type ]; };
	api.saveQuick = p => { sent = p; return Promise.resolve({ ok: true }); };
	const cfg = { role: 'agent', enabled, fttr_cascade: false };
	const dash = { role: 'agent', enabled, fttr_slave: true, fttr_agent: true };
	const form = quick.render([ cfg, dash ]);
	const inputs = [], buttons = [];
	walk(form, n => { if (n.tag === 'input') inputs.push(n); if (n.tag === 'button') buttons.push(n); });
	assertOk(inputs.length === 1 && inputs[0].attr.type === 'checkbox' && buttons.length === 1 &&
		textOf(form).includes('FTTR Optical Cascade') && !textOf(form).includes('Enable Mesh'),
		'FTTR quick settings only offer cascade, enabled=' + enabled);
	inputs[0].checked = true;
	buttons[0].setAttribute = () => { disabled = true; };
	buttons[0].removeAttribute = () => { disabled = false; };
	await buttons[0].attr.click();
	assertOk(JSON.stringify(sent) === '{"fttr_cascade":true}', 'no role or Wi-Fi in the FTTR save, enabled=' + enabled);
	assertOk(note[0] === 'Saved' && !disabled, 'FTTR save confirmed');
	api.saveQuick = () => Promise.reject(new Error('network offline'));
	await buttons[0].attr.click();
	assertOk(note[0].includes('network offline') && note[1] === 'danger' && !disabled,
		'FTTR save reports network errors and allows retry');
	api.saveQuick = () => Promise.reject(new Error('unable to load /etc/config/zmesh'));
	await buttons[0].attr.click();
	assertOk(!note[0].includes('/etc/') && note[0].includes('Operation failed') && note[1] === 'danger' && !disabled,
		'FTTR save omits backend paths on error and allows retry');
	assertOk(textOf(quick.render([ cfg, { ...dash, fttr_unbound: true } ])).includes('Resume Automatic Join'),
		'Quick Setup links paused FTTR agents back to resume');
	const local = { node_id: '02:5a:00:00:00:10', role: 'agent', proto: 'controller', online: true, radios: [] };
	const nodesText = textOf(nodesView.renderBody([ { ...dash, local_node_id: local.node_id, nodes: enabled ? [ local ] : [] }, {} ], null));
	const advText = textOf(advanced.render([ cfg, dash, {} ]));
	assertOk(nodesText.includes('upstream controller') && !nodesText.includes('Go to Enable Mesh') && !nodesText.includes('Node Settings') &&
		advText.includes('upstream controller') && !advText.includes('Go to Enable Mesh') && !diag,
		'FTTR management points upstream without starting zmeshd diagnostics, enabled=' + enabled);
	assertOk(textOf(quick.render([ cfg, { ...dash, fttr_agent: false } ])).includes('Enable Mesh'),
		'an ordinary bridged agent keeps the Mesh switch, enabled=' + enabled);
}

checkAcSaveNotices().then(() => checkFttr(false)).then(() => checkFttr(true)).then(() => process.exit(fails ? 1 : 0));
