#!/usr/bin/env ucode
'use strict';
/*
 * SPDX-License-Identifier: GPL-2.0-only
 *
 * Give the local LAN APs their default Wi-Fi names again. Run by the FTTR
 * unbind (zmesh-agent --fttr-unbind): the unbound unit becomes a standalone
 * router and must not keep broadcasting the controller's SSID, a network of
 * the same name that has no uplink.
 *
 * The default name is the one a freshly flashed unit gets
 * (wifi-scripts mac80211.uc): board.json wlan.defaults, else ZWRT-<BAND>
 * of the radio's band (ZWRT-2G, ZWRT-5G, ZWRT-6G).
 *
 * Encryption and key are never weakened. With --keep-from <dir>, the
 * encryption and key of each LAN AP are taken from <dir>/wireless (the
 * config as it was before the unbind restored its backup), so a restored
 * open pre-adoption AP gets its secured setting back. Only the names change.
 *
 * A Mesh profile in use (any ssid but the untouched 'ZMesh' default) gets the same per-band
 * names and the APs' keys, so a controller start (sync-local-wifi) does not
 * put the old names or another key back. The unchanged default profile
 * ('ZMesh', no key) is left alone. Saved user values (zmesh_orig_ssid) get
 * the default name too, for a later Mesh-off restore.
 *
 * Commits only; the caller reloads Wi-Fi.
 */
import { cursor } from 'uci';
import { readfile } from 'fs';

const confdir = getenv('ZMESH_UCI_CONFDIR');
const uci = confdir ? cursor(confdir) : cursor();
const ZMESH_UNSET = '__unset__';

let keep_dir = null;
for (let i = 0; i < length(ARGV); i++)
	if (ARGV[i] == '--keep-from' && i + 1 < length(ARGV))
		keep_dir = ARGV[i + 1];

if (!uci.load('wireless'))
	exit(0);

let board = null;
try {
	board = json(readfile(getenv('ZMESH_BOARD_JSON') || '/etc/board.json') || 'null');
} catch (e) {
	board = null;
}

/* Same rule as mac80211.uc */
function default_ssid(band) {
	const d = board?.wlan?.defaults;
	let def = null;
	if (d) {
		def = d.ssids?.[band]?.ssid ? d.ssids[band] : d.ssids?.all;
		if (!d.country && band != '2g')
			def = null;
	}
	return def?.ssid || `ZWRT-${uc(band)}`;
}

/* Radios: wireless band for the name, zmesh profile slot as sync-local-wifi */
const radios = [];
const radio_of = {};
uci.foreach('wireless', 'wifi-device', (s) => {
	const name = s['.name'];
	if (!name)
		return;
	let band = lc('' + (s.band || ''));
	const explicit = (band in [ '2g', '5g', '5gh', '6g' ]);
	/* Classify by the pre-override channel only while ZMesh still owns it.
	 * Keep the configured channel intact for validation and status. */
	const base_ch = s.zmesh_orig_channel != null && s.zmesh_set_channel === (s.channel ?? '__unset__')
		? s.zmesh_orig_channel : s.channel;
	const ch = base_ch == '__unset__' ? 0 : +(base_ch || 0);
	if (!explicit) {
		const hw = lc('' + (s.hwmode || ''));
		band = ((index(hw, 'a') >= 0 && index(hw, 'g') < 0) || ch >= 36 || +(s.channel || 0) >= 36) ? '5g' : '2g';
	}
	const r = { name, slot: band, oband: band, explicit, ch,
		ssid: default_ssid(band == '5gh' ? '5g' : band), ap: null };
	push(radios, r);
	radio_of[name] = r;
});
/* A lone inferred 5 GHz radio stays on 5g. With a pair, reserve both
 * slots together: explicit 5gh wins, then a known channel, then UCI order.
 * Two explicit 5g devices retain their order even after a channel edit. */
const five = filter(radios, (r) => r.oband == '5g' || r.oband == '5gh');
if (length(five) == 2) {
	const ordered = five[0].explicit && five[1].explicit;
	const rank = (r) => r.oband == '5gh' ? 2 :
		(ordered || !(r.ch > 0) ? 0 : (r.ch >= 100 ? 1 : -1));
	const high = rank(five[0]) > rank(five[1]) ? 0 : 1;
	five[high].slot = '5gh';
	five[1 - high].slot = '5g';
} else if (length(five) > 2) {
	/* Keep the existing per-device rule on larger configurations. */
	for (let i, r in five)
		if (r.oband == '5g' && (r.explicit || !(r.ch > 0) ? i > 0 : r.ch >= 100))
			r.slot = '5gh';
}

let keep = null;
if (keep_dir) {
	const k = cursor(keep_dir);
	if (k.load('wireless'))
		keep = k;
}

/* Match the single-radio APs the agent can take over, including a
 * retained primary from an older installation and one-item UCI lists. */
function lan_radio(s) {
	const d = s.device, n = s.network;
	const dev = type(d) == 'array' ? (length(d) == 1 ? d[0] : null) : d;
	const sn = s['.name'] || '';
	if (!dev || (s.mode || 'ap') != 'ap' || s.mld != null || s.mlo == '1')
		return null;
	if (sn != 'zmesh_ap_' + dev && (index(sn, 'zmesh_') == 0 || s.zmesh_managed == '1'))
		return null;
	if (n && (type(n) == 'array' ? length(n) != 1 || n[0] != 'lan' : n != 'lan'))
		return null;
	return radio_of[dev];
}

function set_if_diff(conf, sec, opt, val) {
	if (('' + (uci.get(conf, sec, opt) ?? '')) === ('' + val))
		return false;
	uci.set(conf, sec, opt, '' + val);
	return true;
}

const aps = [];
uci.foreach('wireless', 'wifi-iface', (s) => {
	if (lan_radio(s))
		push(aps, s);
});

let wl_changed = false;
for (let s in aps) {
	const sn = s['.name'];
	const r = lan_radio(s);

	/*
	 * Security as it was before the unbind, when that AP was there and
	 * secured; an open one never replaces what the restore brought back
	 */
	const old = keep ? keep.get_all('wireless', sn) : null;
	if (old && old['.type'] == 'wifi-iface' && lan_radio(old)?.name == r.name &&
	    length('' + (old.encryption || '')) && old.encryption != 'none' &&
	    length('' + (old.key || '')) >= 8) {
		wl_changed = set_if_diff('wireless', sn, 'encryption', old.encryption) || wl_changed;
		wl_changed = set_if_diff('wireless', sn, 'key', old.key) || wl_changed;
	}

	wl_changed = set_if_diff('wireless', sn, 'ssid', r.ssid) || wl_changed;
	if (s.zmesh_orig_ssid != null && s.zmesh_orig_ssid != ZMESH_UNSET)
		wl_changed = set_if_diff('wireless', sn, 'zmesh_orig_ssid', r.ssid) || wl_changed;

	/* The MAC list came from the mesh */
	if (s.zmesh_acl != null) {
		for (let opt in [ 'macfilter', 'maclist' ]) {
			if (s[`zmesh_acl_${opt}`] != null) {
				uci.set('wireless', sn, opt, s[`zmesh_acl_${opt}`]);
				uci.delete('wireless', sn, `zmesh_acl_${opt}`);
			} else {
				uci.delete('wireless', sn, opt);
			}
		}
		uci.delete('wireless', sn, 'zmesh_acl');
		wl_changed = true;
	}

	/* Match the primary used for M2 and FT. */
	if (s.disabled == '1' || s.isolate == '1')
		continue;
	if (!r.ap || sn == 'default_' + r.name ||
	    (sn == 'zmesh_ap_' + r.name && r.ap != 'default_' + r.name))
		r.ap = sn;
}

if (wl_changed)
	uci.commit('wireless');

/* Mesh profile */
if (!uci.load('zmesh'))
	exit(0);
const g = uci.get_all('zmesh', 'global');
if (!g)
	exit(0);
/* Untouched package default as sync-local-wifi sees it: never taken over */
const pssid = trim('' + (g.ssid || ''));
const pkey = trim('' + (g.passphrase || g.key || ''));
if (!length(pssid) || (pssid == 'ZMesh' && !length(pkey)))
	exit(0);

function slot_radio(slots) {
	for (let r in radios)
		if (r.slot in slots)
			return r;
	return null;
}

/* Secured AP of radio r: { enc, key }, or null */
function ap_sec(r) {
	if (!r?.ap)
		return null;
	const enc = '' + (uci.get('wireless', r.ap, 'encryption') || '');
	const key = '' + (uci.get('wireless', r.ap, 'key') || '');
	if (!length(enc) || enc == 'none' || length(key) < 8)
		return null;
	return { enc, key };
}

let zm_changed = false;
const r2 = slot_radio([ '2g' ]) || radios[0];
const r5 = slot_radio([ '5g' ]);
const r5h = slot_radio([ '5gh', '6g' ]);

if (r2) {
	zm_changed = set_if_diff('zmesh', 'global', 'ssid', r2.ssid) || zm_changed;
	const sec = ap_sec(r2);
	if (sec) {
		zm_changed = set_if_diff('zmesh', 'global', 'passphrase', sec.key) || zm_changed;
		zm_changed = set_if_diff('zmesh', 'global', 'encryption', sec.enc) || zm_changed;
		if (g.key != null) {
			uci.delete('zmesh', 'global', 'key');
			zm_changed = true;
		}
	}
}
for (let b in [ [ r5, '_5g' ], [ r5h, '_5gh' ] ]) {
	const r = b[0], sfx = b[1];
	if (!r)
		continue;
	zm_changed = set_if_diff('zmesh', 'global', `ssid${sfx}`, r.ssid) || zm_changed;
	const sec = ap_sec(r);
	if (sec) {
		zm_changed = set_if_diff('zmesh', 'global', `key${sfx}`, sec.key) || zm_changed;
		zm_changed = set_if_diff('zmesh', 'global', `encryption${sfx}`, sec.enc) || zm_changed;
		if (g[`passphrase${sfx}`] != null) {
			/* It would win over key${sfx} */
			uci.delete('zmesh', 'global', `passphrase${sfx}`);
			zm_changed = true;
		}
	}
}
/* One name for all bands would hide the per-band defaults */
if (g.smart_connect == '1')
	zm_changed = set_if_diff('zmesh', 'global', 'smart_connect', '0') || zm_changed;

if (zm_changed)
	uci.commit('zmesh');
exit(0);
