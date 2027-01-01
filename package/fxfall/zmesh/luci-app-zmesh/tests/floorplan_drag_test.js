// SPDX-License-Identifier: GPL-2.0-only
// Run with node tests/floorplan_drag_test.js from luci-app-zmesh.
'use strict';
const assert = require('assert');
const { getEventListeners } = require('events');
const fs = require('fs');
const path = require('path');

class El extends EventTarget {
	constructor() {
		super();
		this.attrs = {};
		this.children = [];
		this.style = {};
		this.classList = { add() {}, remove() {}, toggle() {} };
	}
	setAttribute(k, v) { this.attrs[k] = v; }
	setAttributeNS(ns, k, v) { this.setAttribute(k, v); }
	getAttribute(k) { return this.attrs[k]; }
	setPointerCapture(id) { this.captured = id; }
	hasPointerCapture(id) { return this.captured === id; }
	releasePointerCapture(id) { assert(this.hasPointerCapture(id)); delete this.captured; }
	appendChild(el) { el.parentNode = this; this.children.push(el); }
	removeChild(el) { this.children.splice(this.children.indexOf(el), 1); }
	createSVGPoint() { return {}; }
	getScreenCTM() { return null; }
	querySelectorAll(selector) {
		return this.children.flatMap(el => {
			const hit = (el.attrs.class || '').split(' ').includes(selector.slice(1));
			return (hit ? [el] : []).concat(el.querySelectorAll(selector));
		});
	}
	fire(type, args) { this.dispatchEvent(Object.assign(new Event(type), args)); }
}

const env = {
	window: Object.assign(new El(), {
		setTimeout(fn, ms) { this.delay = ms; this.press = () => { this.press = null; fn(); }; return 1; },
		clearTimeout() { this.press = null; },
		luciOUI: { resolve() {} }
	}),
	document: { createElementNS: () => new El(), createTextNode: () => new El() },
	baseclass: { extend: o => o }, _: s => s, L: { resource: s => s },
	rpc: { declare: () => () => Promise.resolve({}) }
};
function load(file, extra) {
	const src = fs.readFileSync(path.join(__dirname, '../htdocs/luci-static/resources/zmesh', file), 'utf8');
	const args = { ...env, ...extra };
	return new Function(...Object.keys(args), src)(...Object.values(args));
}
const fp = env.floorplan = load('floorplan.js');
const api = load('api.js');
const win = env.window, moves = [], writes = [], menus = [];
fp.setPersistHandler(patch => writes.push(patch));
const plan = fp.getActivePlan();
const svg = api.renderMeshTopologySvg([{ node_id: 'root', role: 'controller' }], null, {
	layout: 'floorplan', plan,
	onRoomMoved(id, dx, dy) {
		moves.push([dx, dy]);
		assert(fp.translateEditableRoom(plan.id, id, dx, dy).ok);
	},
	onRoomAction: id => menus.push(id)
});
const hit = svg.querySelectorAll('.zmesh-fp-roomhit')[0];
const start = [hit.attrs.x, hit.attrs.y];
const a = { pointerId: 0, pointerType: 'touch', isPrimary: true, clientX: 10, clientY: 10 };
const b = { ...a, clientX: 70 };
const other = { ...a, pointerId: 8, isPrimary: false, clientY: 280 };
const mouse = { ...a, pointerId: 2, pointerType: 'mouse' };
const down = (pt = a) => hit.fire('pointerdown', pt);
const move = (pt = b) => win.fire('pointermove', pt);
const up = (pt = b) => win.fire('pointerup', pt);
function clean() {
	assert(!api.isTopoDragging() && !win.press);
	assert.strictEqual(hit.captured, undefined);
	assert.deepStrictEqual([hit.attrs.x, hit.attrs.y], start);
	assert.strictEqual(svg.querySelectorAll('.zmesh-fp-room-drag-ghost').length, 0);
	for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel'])
		assert.strictEqual(getEventListeners(win, type).length, 0, type);
}

function testRoomTones() {
	const rooms = Array.from({ length: 6 }, (_, i) => ({
		id: 'r' + i, name: 'R' + i, x: i * 100, y: 0, w: 100, h: 100, areaM2: 4
	}));
	const hall = { id: 'hall', name: 'Hall', x: 0, y: 100, w: 600, h: 100, areaM2: 24 };
	function colors(list) {
		const group = fp.buildBackgroundGroup({ kind: 'custom', width: 640, height: 440, rooms: list });
		const fills = group.querySelectorAll('.zmesh-fp-roomfill');
		assert.deepStrictEqual(fills.map(el => el.attrs['data-room-id']), list.map(r => r.id));
		return fills.map(el => /\bzmesh-fp-tone([0-7])\b/.exec(el.attrs.class)[1]);
	}
	assert.deepStrictEqual(colors(rooms), ['0', '1', '2', '3', '4', '5']);
	rooms.push(hall);
	const tones = colors(rooms);
	assert.deepStrictEqual(colors(rooms), tones);
	for (let i = 0; i < 6; i++) {
		assert.notStrictEqual(tones[i], tones[6], 'hall shares a tone with room ' + i);
		if (i)
			assert.notStrictEqual(tones[i], tones[i - 1]);
	}

	// Two rows of four larger rooms surround a smaller central corridor.
	const rows = Array.from({ length: 8 }, (_, i) => ({
		id: 'r' + i, name: 'R' + i, x: (i % 4) * 100, y: i < 4 ? 0 : 220,
		w: 100, h: 180, areaM2: 7.2
	}));
	assert.deepStrictEqual(colors(rows), ['0', '1', '2', '3', '4', '5', '6', '7']);
	rows.push({ ...hall, y: 180, w: 400, h: 40, areaM2: 6.4 });
	const result = colors(rows);
	assert.deepStrictEqual(colors(rows), result);
	for (let i = 0; i < 8; i++) {
		assert.notStrictEqual(result[i], result[8], 'narrow hall shares a tone with room ' + i);
		if (i % 4)
			assert.notStrictEqual(result[i], result[i - 1]);
	}

	// If both rooms prefer the same hue, the larger room gets first choice.
	assert.deepStrictEqual(colors([
		{ ...rows[0], kind: 'kitchen', h: 120 },
		{ ...rows[1], kind: 'kitchen' },
		{ ...rows[2], kind: 'bath' }
	]), ['0', '7', '6']);
}

function testEditorDrag() {
	const win = new El();
	const floorplan = load('floorplan.js', { window: win });
	let stage, status, save, saved, frame, renders = 0;
	let name, width, remove;
	win.requestAnimationFrame = fn => { frame = fn; return 1; };
	win.cancelAnimationFrame = () => { frame = null; };
	function E(tag, attrs) {
		const el = new El();
		const classes = (attrs.class || '').split(' ');
		if (classes.includes('zmesh-fp-editor-stage')) {
			stage = el;
			el.setPointerCapture = id => { el.captured = id; };
			el.releasePointerCapture = id => {
				delete el.captured;
				el.fire('lostpointercapture', { pointerId: id });
			};
		}
		if (!name && classes.includes('zmesh-fp-r-name'))
			name = el;
		if (!width && classes.includes('zmesh-fp-r-w'))
			width = el;
		if (!remove && classes.includes('zmesh-fp-r-del'))
			remove = attrs.click;
		if (classes.includes('zmesh-fp-editor-status'))
			status = el;
		if (classes.includes('zmesh-fp-save-btn'))
			save = attrs.click;
		return el;
	}
	const dom = { content(el, preview) {
		assert.strictEqual(el, stage);
		el.children = [];
		el.appendChild(preview);
		preview.parentElement = el;
		preview.getBoundingClientRect = () => ({ width: 1000 });
		renders++;
	} };
	const ui = { showModal() {}, hideModal() {}, addTimeLimitedNotification() {} };
	const view = load('../view/zmesh/overview.js', { floorplan, E, dom, ui, view: env.baseclass });
	view.mountContent = () => {};
	floorplan.saveEditableRooms = (id, rows) => { saved = rows; return { ok: true }; };
	const pt = { pointerId: 1, pointerType: 'touch', button: 0, clientX: 10, clientY: 10 };
	function drag(type, paint, x, edit) {
		const hit = stage.children[0].querySelectorAll('.zmesh-fp-editor-hit')[0];
		hit.fire('pointerdown', pt);
		assert.strictEqual(stage.captured, 1);
		win.fire('pointermove', { ...pt, clientX: x });
		assert(frame);
		if (paint) {
			const fn = frame;
			frame = null;
			fn();
		}
		if (edit)
			edit();
		const before = renders;
		if (type === 'pointerdown')
			win.fire(type, { ...pt, pointerId: 2, isPrimary: false });
		else
			(type === 'lostpointercapture' ? stage : win).fire(type, { ...pt, clientX: x });
		assert(!frame && !stage.captured && !saved);
		assert.strictEqual(renders - before, type === 'pointerup' && !paint ? 2 : 1);
	}
	function scenario(first, cancel, paint) {
		saved = null;
		view.openFloorplanEditor({}, {});
		if (first)
			drag('pointerup', false, 70);
		const label = status.textContent;
		if (cancel) {
			drag(cancel, paint, 110);
			assert.strictEqual(status.textContent, label);
		}
		save();
		assert(saved);
		return saved;
	}
	const original = scenario(false);
	const moved = scenario(true);
	assert.notDeepStrictEqual(original, moved);
	for (const type of ['pointercancel', 'lostpointercapture', 'pointerdown']) {
		for (const paint of [false, true]) {
			assert.deepStrictEqual(scenario(false, type, paint), original);
			assert.deepStrictEqual(scenario(true, type, paint), moved);
		}
	}

	function editAfterFrame(type, edit) {
		saved = name = width = remove = null;
		view.openFloorplanEditor({}, {});
		drag(type, true, 70, edit);
		save();
		return saved;
	}
	function rename() {
		name.value = 'Updated';
		name.fire('input', {});
	}
	const renamed = editAfterFrame('pointerup', rename);
	assert.strictEqual(renamed[0].name, 'Updated');
	assert.strictEqual(renamed[0].mx, moved[0].mx);
	assert.strictEqual(editAfterFrame('pointercancel', rename)[0].name, 'Updated');
	const resized = editAfterFrame('pointerup', () => {
		width.value = '1.25';
		width.fire('input', {});
	});
	assert.strictEqual(resized[0].mw, 1.25);
	const remaining = editAfterFrame('pointerup', () => remove());
	assert.strictEqual(remaining.length, original.length - 1);
	assert(!remaining.some(r => r.id === original[0].id));
	assert.notStrictEqual(status.textContent, 'Room moved. Save to apply.');
}

testRoomTones();
testEditorDrag();

(async () => {
	down();
	assert.strictEqual(win.delay, 560);
	assert(hit.hasPointerCapture(0));
	assert(!hit.dispatchEvent(new Event('touchstart', { cancelable: true })));
	move({ ...a, clientX: 17 });
	assert(!api.isTopoDragging() && win.press);
	move({ ...a, clientX: 18 });
	assert(api.isTopoDragging() && !win.press);
	win.fire('pointercancel', a); clean();
	assert(hit.dispatchEvent(new Event('touchstart', { cancelable: true })));
	down(mouse);
	assert.strictEqual(win.delay, 420);
	assert(hit.hasPointerCapture(mouse.pointerId));
	move({ ...mouse, clientX: 14 });
	assert(api.isTopoDragging());
	win.fire('pointercancel', mouse); clean();
	down(); up(a); clean();
	down(); move(); assert(api.isTopoDragging());
	win.fire('pointercancel', b); clean();
	assert.strictEqual(moves.length, 0, 'pointercancel saved the room');
	down(); win.fire('pointerdown', other); clean();
	down(); move(); win.fire('pointerdown', other); clean();
	down(other); move(other); up(other); up(); clean();
	down(mouse); move({ ...mouse, clientX: 80 }); win.fire('pointercancel', mouse); clean();
	await new Promise(resolve => setImmediate(resolve));
	assert.deepStrictEqual([moves.length, writes.length, menus.length], [0, 0, 0]);
	down(); win.press(); up(); clean();
	assert.strictEqual(menus.length, 1);
	down(); move(other); assert(!api.isTopoDragging());
	move(); up(other); win.fire('pointercancel', other); assert(api.isTopoDragging());
	up(); clean();
	await new Promise(resolve => setImmediate(resolve));
	down(mouse); move({ ...mouse, clientX: 70 }); up(other);
	assert(api.isTopoDragging());
	up(mouse); clean();
	await new Promise(resolve => setImmediate(resolve));
	assert.deepStrictEqual(moves, [[60, 0], [60, 0]]);
	assert.strictEqual(writes.length, 2);
	console.log('PASS floor plan room drag, cancellation, multi-touch and persistence');
})().catch(err => { console.error(err); process.exit(1); });
