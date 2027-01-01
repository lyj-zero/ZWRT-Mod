// SPDX-License-Identifier: GPL-2.0-only
// node tests/d13_status_test.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../htdocs/luci-static/resources/view/zte-pon/status.js'), 'utf8');
const buttons = [];
function E(tag, attrs, children) {
	if (tag === 'button')
		buttons.push(attrs.click);
	return [children].flat(Infinity).join('|');
}
const api = {
	flagOn: v => v === true || v === 1 || v === '1' || v === 'true',
	pill: (tone, text) => text,
	fmtNum: String,
	fmtBytes: bytes => bytes + 'B'
};
String.prototype.format = function(...args) {
	return this.replace(/%[sd]/g, () => args.shift());
};
const status = new Function('view', 'rpc', '_', 'E', 'api', source)(
	{ extend: o => o }, { declare: () => () => {} }, s => s, E, api);

const tagged = { bridge: 'br-pon-47', pon_dev: 'pon.47', vid: 47, mode: 'tagged',
	lan_vid: 51, lan_ifnames: ['lan1.51'], mcast_dev: 'pon.99' };
const untagged = { bridge: 'br-pon-48', pon_dev: 'pon.48', vid: 48, mode: 'untagged',
	lan_ifnames: ['lan2', 'lan3'] };

// Stale slot data must neither create a bridge nor decorate a matching one.
const stale = { l2br: { supported: true, ppu_armed: true, slots: [
	{ bridge: 'br-lan', pon_ifname: 'pon' },
	{ bridge: tagged.bridge, pon_ifname: tagged.pon_dev, gem_id: 1080, usch_qid: 8,
		fdb_hw_active: 2, fdb_learned: 3, rx_mon_slot: 0, tx_mon_slot: 1,
		drsmt_rx_pkts: 50, drsmt_rx_bytes: 4000, ugem_tx_pkts: 75, ugem_tx_bytes: 6000 }
], fdb_hw_programmed: 2, fdb_cache_used: 3, pon_sta_rx_pkts: 987654, pon_sta_tx_pkts: 123456 } };
function render(bridges, state = {}) {
	buttons.length = 0;
	status.bindContext = { br_lan_ports: ['lan4', 'lan5'], managed_bridges: bridges };
	return status.buildL2BridgeCard(state);
}
for (const absent of [undefined, null, {}, []]) {
	assert.equal(render(absent, stale), '');
	assert.equal(buttons.length, 0);
}

const managed = [tagged, untagged];
const card = render(managed);
assert.equal(render(managed, stale), card);
assert.match(card, /Optical L2 Bridge \(Linux Bridge\)/);
assert.match(card, /br-lan management ports: lan4, lan5\|2 active/);
assert.match(card, /br-pon-47\|pon\.47 \+ pon\.99\|lan1\.51 \(Trunk\)\|Tagged VID 51 ↔ PON VID 47\|Unbind & Restore/);
assert.match(card, /br-pon-48\|pon\.48\|lan2, lan3 \(Untagged\)\|Untagged ↔ PON VID 48\|Unbind & Restore/);
assert.doesNotMatch(card, /D-13|HW FDB|HW GEM|PPU firmware|bridge slot|br-lan\|pon|1080|987654|123456/);

const selected = [];
status.openUnbindBridgeModal = bridge => selected.push(bridge);
assert.equal(buttons.length, 2);
buttons.forEach(click => click());
assert.deepEqual(selected, managed);

for (const vid of [0, 4095, null, 'bad']) {
	const external = { bridge: 'br-pon-ext', vid, lan_ports: ['lan2'] };
	assert.match(render([external]), /br-pon-ext\|-\|lan2\|[^|]*\|External/);
	assert.equal(buttons.length, 0);
}

// The previous four hardware slots must not truncate the managed bridge list.
const full = Array.from({ length: 16 }, (_, i) => ({
	bridge: 'br-pon-' + (i + 1), vid: i + 1, pon_dev: 'pon.' + (i + 1), mode: 'untagged'
}));
const many = render(full);
assert.match(many, /\|16 active\|/);
assert.match(many, /br-pon-16\|pon\.16\|-\|Untagged ↔ PON VID 16\|Unbind & Restore/);
assert.equal(buttons.length, 16);
console.log('PASS managed optical bridges, legacy slot isolation and unbind targets');
