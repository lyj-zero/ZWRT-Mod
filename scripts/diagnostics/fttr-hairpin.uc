#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// One read-only FTTR controller snapshot. Never print UCI or exception text.
'use strict';

function saved() {
	let cfg;
	try {
		const u = require('uci').cursor();
		// Loading the absolute file avoids libuci's pending delta overlay.
		if (u.load('/etc/config/zte_fttr'))
			cfg = u.get_all('zte_fttr');
	}
	catch (e) {}
	if (type(cfg) !== 'object')
		return 'unreadable';

	// LuCI uses global, but the daemon walks every section of type fttr.
	const sections = filter(values(cfg), s => s['.type'] === 'fttr');
	if (!length(sections))
		return 'missing_section';
	const g = cfg['global'];
	if (length(sections) !== 1 || !g || g['.type'] !== 'fttr')
		return 'ambiguous';
	return g;
}

function option(g, key, missing) {
	if (type(g) === 'string')
		return { state: g, value: null };
	if (!(key in g))
		return { state: missing, value: null };
	if (g[key] !== '0' && g[key] !== '1')
		return { state: 'invalid', value: null };
	return { state: 'explicit', value: int(g[key], 10) };
}

function flag(suffix) {
	try {
		const v = require('fs').readfile('/sys/class/net/fttr0/' + suffix, 3);
		if (v === '0\n' || v === '0') return 0;
		if (v === '1\n' || v === '1') return 1;
	}
	catch (e) {}
	return null;
}

if (length(ARGV)) {
	print({ error: 'arguments' }, '\n');
	exit(1);
}
else {
	const g = saved();
	const hp = option(g, 'hairpin', 'default_on');
	const en = option(g, 'enabled', 'default_off');
	const row = {
		uci_enabled: en.value, uci_enabled_state: en.state,
		uci_hairpin: hp.value, uci_hairpin_state: hp.state,
		hairpin_mode: flag('brport/hairpin_mode'),
		fttr_hairpin: flag('device/fttr_hairpin'),
		fttr_up_hw_active: flag('device/fttr_up_hw_active')
	};
	print(row, '\n');
	if (row.hairpin_mode === null || row.fttr_hairpin === null ||
	    row.fttr_up_hw_active === null || !(hp.state in ['explicit', 'default_on']) ||
	    !(en.state in ['explicit', 'default_off']))
		exit(1);
}
