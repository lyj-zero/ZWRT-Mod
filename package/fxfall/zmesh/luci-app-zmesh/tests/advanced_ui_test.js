// SPDX-License-Identifier: GPL-2.0-only
// Run: node tests/advanced_ui_test.js
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const src = fs.readFileSync(path.join(__dirname, '../htdocs/luci-static/resources/view/zmesh/advanced.js'), 'utf8');
let sent;
const api = {
	pill() {},
	ftRuntimePill() {},
	saveAdvanced(p) { sent = JSON.parse(JSON.stringify(p)); return Promise.resolve({ ok: true }); }
};
function E(tag, attr = {}, kids) {
	const selected = tag === 'select' && (kids.find(k => k.attr.selected) || kids[0]);
	return { tag, attr, kids, value: selected ? selected.attr.value : attr.value, checked: !!attr.checked,
		addEventListener() {}, setAttribute() {}, removeAttribute() {} };
}
const view = new Function('view', 'dom', 'ui', 'api', 'L', 'E', '_', src)(
	{ extend: v => v }, { content() {} }, { addTimeLimitedNotification() {} }, api, { url: s => s }, E, s => s);

function render(cfg, dash = {}) {
	const page = {};
	function walk(n) {
		if (Array.isArray(n)) return n.forEach(walk);
		if (!n || !n.tag) return;
		if (n.tag === 'select' && n.kids.some(k => k.attr.value === 'wired')) {
			page.mode = n;
			page.options = n.kids.map(k => k.attr.value);
		}
		if (n.tag === 'label' && n.kids === '802.11s Backhaul Mesh ID') page.mesh = true;
		if (n.tag === 'select' && n.kids.some(k => k.attr.value === '36')) page.channel = n;
		if (n.tag === 'button' && n.kids === 'Save Settings') page.save = n.attr.click;
		walk(n.kids);
	}
	walk(view.render([{ backhaul_available: false, ...cfg }, dash]));
	return page;
}

let page = render({ backhaul_mode: 'wired' });
assert.deepEqual(page.options, [ 'wired', 'auto' ]);
assert.deepEqual(page.mode.kids[1].kids, [ 'Allow EasyMesh WDS backhaul' ]);
assert.ok(!page.mesh);
page.mode.value = 'auto';
page.save();
assert.equal(sent.backhaul_mode, 'auto');
for (const field of [ 'mesh_id', 'mesh_key', 'mesh_rssi_threshold', 'backhaul_channel' ])
	assert.ok(!(field in sent), 'WDS must not write ' + field);
page = render({ backhaul_mode: 'wireless' });
page.save();
assert.equal(sent.backhaul_mode, 'wireless', 'preserve previously selected policy');
page.mode.value = 'wired';
page.save();
assert.equal(sent.backhaul_mode, 'wired');
assert.deepEqual(render({}, { has_local_wifi: false }).options, [ 'wired' ]);

for (const installed of [ false, true ]) {
	page = render({ backhaul_available: installed, backhaul_mode: 'wireless', uci_mesh_backhaul: true,
		mesh_id: 'Custom', mesh_key: 'manual-test', mesh_rssi_threshold: -65, backhaul_channel: '100' });
	assert.deepEqual(page.options, [ 'wired', 'wireless' ]);
	assert.ok(page.mesh && page.channel.attr.disabled);
	assert.equal(page.channel.value, '100');
	page.save();
	assert.equal(sent.mesh_id, 'Custom');
	assert.equal(sent.mesh_key, 'manual-test');
	assert.equal(sent.mesh_rssi_threshold, -65);
	assert.ok(!('backhaul_channel' in sent));
	assert.equal(sent.backhaul_mode, 'wireless');
	page.mode.value = 'wired';
	for (let i = 0; i < 2; i++) {
		page.save();
		assert.equal(sent.backhaul_mode, 'wired');
		for (const field of [ 'mesh_id', 'mesh_key', 'mesh_rssi_threshold', 'backhaul_channel' ])
			assert.ok(!(field in sent), 'switching away from a manual mesh must not copy ' + field);
	}
}
page = render({ backhaul_mode: 'auto', backhaul_available: true });
assert.deepEqual(page.options, [ 'auto', 'wired', 'wireless' ]);
assert.ok(page.mesh);
assert.equal(page.mode.value, 'auto');
assert.ok(!page.channel.attr.disabled);
page.save();
assert.equal(sent.backhaul_channel, '36');
page = render({}, { fttr_agent: true });
assert.ok(page.mode.attr.disabled && !page.save, 'adopted FTTR agent stays read-only');
console.log('PASS advanced settings: WDS, manual mesh, automatic 802.11s, FTTR agent');
