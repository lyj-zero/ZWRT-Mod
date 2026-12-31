#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// Only the source file is read. UCI and sysfs are fixtures.
'use strict';

const run = loadstring(require('fs').readfile(sourcepath(0, true) + '/../fttr-hairpin.uc'));
const report = print;
const secret = 'SYNTHETIC_PRIVATE_MARKER';
const paths = [
	'/sys/class/net/fttr0/brport/hairpin_mode',
	'/sys/class/net/fttr0/device/fttr_hairpin',
	'/sys/class/net/fttr0/device/fttr_up_hw_active'
];
let cases = 0;

function check(name, state, saved, raw, want) {
	let stdout = '', stderr = '', code = 0, bad = false, loads = 0, queries = 0;
	let reads = [0, 0, 0];
	const g = { '.type': 'fttr', enabled: '1', hairpin: '1', loid_password: secret };
	let cfg = { global: g, other: { '.type': 'onu', sn: secret, hairpin: '0' } };
	if (name === 'off') g.hairpin = '0';
	if (name === 'default') delete g.hairpin;
	if (name === 'disabled') g.enabled = '0';
	if (name === 'default_disabled') delete g.enabled;
	if (name === 'bad_enabled') g.enabled = secret;
	if (name === 'no_section') delete cfg['global'];
	if (name === 'wrong_type') g['.type'] = 'onu';
	if (name === 'duplicate') cfg.second = { '.type': 'fttr', hairpin: '0' };
	if (name === 'renamed') { cfg.other = g; delete cfg['global']; }
	if (name === 'list') g.hairpin = ['1'];
	if (name === 'number') g.hairpin = 1;
	if (name === 'empty') g.hairpin = '';
	if (name === 'other') g.hairpin = 'on';
	if (name === 'spaces') g.hairpin = ' 1';
	if (name === 'private') g.hairpin = secret;
	function load(path) {
		loads++;
		if (path !== '/etc/config/zte_fttr') bad = true;
		return name !== 'unreadable';
	}
	function get_all(pkg) {
		queries++;
		if (pkg !== 'zte_fttr' || loads !== 1) bad = true;
		if (name === 'exception') die(secret);
		return name === 'no_config' ? null : cfg;
	}
	function readfile(path, cap) {
		const i = index(paths, path);
		if (i < 0 || cap !== 3) { bad = true; die(secret); }
		reads[i]++;
		if (name === 'sysfs_exception' && i === 0) die(secret);
		return type(raw[i]) === 'string' ? substr(raw[i], 0, cap) : raw[i];
	}
	global.ARGV = name === 'args' ? [secret] : [];
	global.require = mod => {
		if (mod === 'uci') {
			if (name === 'no_module') die(secret);
			return { cursor: () => ({ load, get_all }) };
		}
		if (mod !== 'fs') bad = true;
		return { readfile };
	};
	global.print = (...s) => stdout += join('', s);
	global.warn = (...s) => stderr += join('', s);
	global.exit = c => code = c;
	run();
	assert(!bad && !length(stderr) && index(stdout, secret) < 0, name);
	assert(length(split(trim(stdout), '\n')) === 1, name);
	const r = json(stdout);
	if (name === 'args') {
		assert(!loads && !queries && !reads[0] && !reads[1] && !reads[2], name);
		assert(code === 1 && r.error === 'arguments' && length(keys(r)) === 1, name);
	}
	else {
		assert(loads === (name === 'no_module' ? 0 : 1), name);
		assert(queries === (name in ['unreadable', 'no_module'] ? 0 : 1), name);
		assert(reads[0] === 1 && reads[1] === 1 && reads[2] === 1, name);
		const no_global = state in ['missing_section', 'ambiguous', 'unreadable'];
		const en = no_global ? state : name === 'bad_enabled' ? 'invalid' :
		           name === 'default_disabled' ? 'default_off' : 'explicit';
		assert(length(keys(r)) === 7 && r.uci_hairpin_state === state && r.uci_hairpin === saved, name);
		assert(r.uci_enabled_state === en &&
		       r.uci_enabled === (en !== 'explicit' ? null : name === 'disabled' ? 0 : 1), name);
		assert(r.hairpin_mode === want[0] && r.fttr_hairpin === want[1] &&
		       r.fttr_up_hw_active === want[2], name);
		const ok = (state in ['explicit', 'default_on']) && name !== 'bad_enabled' &&
		           want[0] !== null && want[1] !== null && want[2] !== null;
		assert(code === (ok ? 0 : 1), name);
	}
	cases++;
}

const on = ['1\n', '1\n', '1\n'], all = [1, 1, 1];
check('A', 'explicit', 1, ['0\n', '1\n', '1\n'], [0, 1, 1]);
check('B', 'explicit', 1, ['0\n', '0\n', '1\n'], [0, 0, 1]);
check('C', 'explicit', 1, on, all);
check('off', 'explicit', 0, ['0', '0', '0'], [0, 0, 0]);
check('independent', 'explicit', 1, ['1', '0', '0'], [1, 0, 0]);
check('default', 'default_on', null, on, all);
for (let n in ['disabled', 'default_disabled', 'bad_enabled']) check(n, 'explicit', 1, on, all);
for (let n in ['no_section', 'wrong_type']) check(n, 'missing_section', null, on, all);
for (let n in ['duplicate', 'renamed']) check(n, 'ambiguous', null, on, all);
for (let n in ['list', 'number', 'empty', 'other', 'spaces', 'private'])
	check(n, 'invalid', null, on, all);
for (let n in ['unreadable', 'exception', 'no_config', 'no_module'])
	check(n, 'unreadable', null, on, all);
check('sysfs_exception', 'explicit', 1, on, [null, 1, 1]);
check('partial', 'explicit', 1, ['0', null, '0'], [0, null, 0]);
check('unknown', 'explicit', 1, ['1\n', '1\n', ''], [1, 1, null]);
check('garbled', 'explicit', 1, ['2', '0\n' + secret, secret], [null, null, null]);
check('type', 'explicit', 1, [1, false, ' 0'], [null, null, null]);
check('args', null, null, null, null);
report('fttr-hairpin: ', cases, ' offline scenarios passed\n');
