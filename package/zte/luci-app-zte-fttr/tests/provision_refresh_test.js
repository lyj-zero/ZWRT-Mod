// Loads provision.js with stubbed LuCI classes, saves the global section and
// types into the LOID card while the page waits for zte-fttrd: the delayed
// refresh must show the new upstream path and must not touch the forms.
// Run: node package/zte/luci-app-zte-fttr/tests/provision_refresh_test.js package/zte/luci-app-zte-fttr/htdocs/luci-static/resources/view/zte-fttr/provision.js
const fs = require('fs');
const src = fs.readFileSync(process.argv[2], 'utf8');
let fails = 0;
const check = (c, w) => { console.log((c ? 'PASS ' : 'FAIL ') + w); if (!c) fails++; };

const isNode = x => x && typeof x === 'object' && x.__node;
const text = t => ({ __node: true, text: `${t}`, attr: {}, kids: [] });
function append(node, kids) {
	(Array.isArray(kids) ? kids : [ kids ]).forEach(k => {
		if (isNode(k)) node.kids.push(k); else if (k != null && k !== '') node.kids.push(text(k));
	});
}
const E = (tag, attr, kids) => {
	attr = attr || {};
	const n = { __node: true, tag, attr, kids: [], value: attr.value, checked: attr.checked != null };
	append(n, kids);
	return n;
};
const dom = { content(node, kids) { node.kids = []; append(node, kids); } };
const all = (n, out = []) => { out.push(n); n.kids.forEach(k => all(k, out)); return out; };
const shown = n => all(n).map(x => x.text || '').join('|');

const dash = active => ({ supported: true, onus: [], config: { enabled: true, hw_upstream: true },
	olt: { hw_upstream_active: active, hw_upstream_held: !active } });
let state = dash(false), dashCalls = 0;
const api = new Proxy({
	getDashboard: () => { dashCalls++; return state instanceof Error ? Promise.reject(state) : Promise.resolve(state); },
	getMgmtLeases: () => Promise.resolve(null),
	setGlobal: () => Promise.resolve({ ok: true }),
	pill: (tone, t) => E('span', { 'class': tone }, [ t ]),
	upstreamPath: d => d.olt.hw_upstream_active ? { tone: 'ok', text: 'PATH-NPU' } : { tone: 'warn', text: 'PATH-CPU' },
	hwGuardHeldText: () => 'HELD-TEXT'
}, { get: (t, k) => k in t ? t[k] : () => '' });
const timers = [];
const win = { setTimeout: (f, ms) => { timers.push({ f, ms }); } };
const mod = new Function('view', 'dom', 'ui', 'api', 'E', 'window', src)(
	{ extend: o => o }, dom, { addTimeLimitedNotification() {} }, api, E, win);
const settle = () => new Promise(r => setImmediate(r));

(async () => {
	const page = mod.render(await mod.load());
	check(shown(page).includes('PATH-CPU') && shown(page).includes('HELD-TEXT'), 'first render: CPU path and held banner');

	const save = all(page).find(n => n.tag === 'button' && shown(n).endsWith('保存并应用'));
	save.attr.click({ currentTarget: save });
	await settle();
	check(timers.length === 1 && timers[0].ms === 3000, 'one refresh is scheduled');

	/* the user goes on in the page that is shown now */
	const before = all(page).filter(n => [ 'input', 'select', 'button' ].includes(n.tag));
	const typed = before.filter(n => n.tag === 'input' && n.attr.type !== 'checkbox');
	check(typed.length > 3, 'found the text inputs');
	typed.forEach((n, i) => { n.value = 'typed-' + i; });

	state = dash(true);
	timers[0].f();
	await settle();
	const after = all(page).filter(n => [ 'input', 'select', 'button' ].includes(n.tag));
	check(after.length === before.length && after.every((n, i) => n === before[i]), 'the form fields are not rendered again');
	check(typed.every((n, i) => n.value === 'typed-' + i), 'the typed values are kept');
	check(shown(page).includes('PATH-NPU') && !shown(page).includes('PATH-CPU'), 'the new path is shown');
	check(!shown(page).includes('HELD-TEXT') && mod.heldSlot.hidden, 'the held banner is gone');

	/* no answer while the service restarts: keep what is shown */
	state = new Error('timeout');
	const calls = dashCalls;
	timers[0].f();
	await settle();
	check(dashCalls === calls + 1 && shown(page).includes('PATH-NPU'), 'a failed refresh changes nothing');

	console.log(fails + ' failure(s)');
	process.exit(fails ? 1 : 0);
})();
