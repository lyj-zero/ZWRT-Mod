#!/usr/bin/env ucode
/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * The 802.11s backhaul interface mesh0, for zmesh-agent and zmeshd.
 *
 *   up <file>     make mesh0, or check it; call again until it returns 0
 *                 (2: the channel is changing)
 *   down          remove mesh0, 5 GHz back to its own channel
 *   watch         controller: keep mesh0 up and in the bridge, settings from
 *                 /etc/config/zmesh
 *   status        what there is, as JSON
 *
 * 802.11s and not a 4-address station: mt76 and the NPU driver leave mesh
 * frames to the CPU, nothing of them is offloaded, and the access points of
 * the radio keep running while no peer is there.
 *
 * A radio has one channel. The networks of the radio are moved to the one of
 * the backhaul by a channel switch announcement, so clients follow.
 */
'use strict';

import { readfile, writefile, open, unlink, chown, glob, access } from 'fs';
import * as nl80211 from 'nl80211';
import { connect } from 'ubus';
import { cursor } from 'uci';
import { phy_open, wdev_remove } from '/usr/share/hostap/common.uc';

const IFNAME = 'mesh0';
const CONF = '/var/run/wpa_supplicant-mesh0.conf';	/* has the key */
const STATE = '/var/run/zmesh-backhaul.json';
const WIDTHS = { '0': 20, '1': 20, '2': 40, '3': 80, '4': 160, '5': 160 };
/* The slaves get new settings through the old mesh first */
const SETTLE = 90;
const PERIOD = 10;

const ubus = connect();

function log(msg) {
	warn(`zmesh-backhaul: ${msg}\n`);
}

function load_state() {
	try {
		return json(readfile(STATE)) || {};
	} catch (e) {
		return {};
	}
}

function save_state(st) {
	if (length(st))
		writefile(STATE, sprintf('%J', st));
	else
		unlink(STATE);
}

function chan_freq(ch) {
	return 5000 + ch * 5;
}

/* No radar channels, see zmesh_bh_channel_ok() */
function valid(c) {
	return (c.channel in [ 36, 40, 44, 48, 149, 153, 157, 161, 165 ]) &&
	       length(c.mesh_id) >= 1 && length(c.mesh_id) <= 32 &&
	       length(c.mesh_key) >= 8 && length(c.mesh_key) <= 63 &&
	       !match(c.mesh_id + c.mesh_key, /[[:cntrl:]]/);
}

function read_conf(path) {
	const c = {};
	for (let line in split(readfile(path) || '', '\n')) {
		const m = match(line, /^([a-z_]+)=(.*)$/);
		if (m)
			c[m[1]] = m[2];
	}
	return { channel: +(c.channel || 0), mesh_id: c.mesh_id || '', mesh_key: c.mesh_key || '' };
}

function dump_ifaces() {
	return nl80211.request(nl80211.const.NL80211_CMD_GET_INTERFACE,
			       nl80211.const.NLM_F_DUMP, {}) || [];
}

function phy_by_index(idx) {
	for (let p in glob('/sys/class/ieee80211/*/index'))
		if (+trim(readfile(p)) == idx)
			return split(p, '/')[4];
	return null;
}

/* A running 5 GHz access point: its radio carries the backhaul */
function find_ap(ifaces) {
	for (let w in ifaces) {
		if (w.iftype != nl80211.const.NL80211_IFTYPE_AP ||
		    !(w.wiphy_freq >= 5150 && w.wiphy_freq <= 5895))
			continue;
		const m = match(w.ifname, /^phy[0-9]+\.([0-9]+)-/);
		let radio = m ? +m[1] : null;
		for (let i = 0; radio == null && i < 4; i++)
			if (w.vif_radio_mask == (1 << i))
				radio = i;
		return {
			ifname: w.ifname, phy: phy_by_index(w.wiphy), radio,
			freq: w.wiphy_freq, width: WIDTHS['' + w.channel_width] ?? 320,
			center: w.center_freq1
		};
	}
	return null;
}

function find_mesh(ifaces) {
	for (let w in ifaces)
		if (w.ifname == IFNAME)
			return w;
	return null;
}

/* +1, -1: where the second 20 MHz are */
function secondary(freq, width) {
	const ch = (freq - 5000) / 5;
	return width <= 20 ? 0 : (((ch - (ch >= 149 ? 149 : 36)) / 4) % 2 ? -1 : 1);
}

/* Channel ch as wide as the radio is, 80 MHz at most: 160 has radar channels */
function chandef(ch, width) {
	const freq = chan_freq(ch);
	width = ch == 165 ? 20 : min(width, 80);
	return {
		freq, width,
		center: width == 80 ? (ch < 100 ? 5210 : 5775) :
			freq + 10 * secondary(freq, width)
	};
}

function same_chan(a, b) {
	return a.freq == b.freq && a.width == b.width && (a.width == 20 || a.center == b.center);
}

/*
 * The channel the user has set for the radio of the access point, maybe since
 * the backhaul took it over. null: automatic, or not known.
 */
function user_chan(ap) {
	const st = ubus.call('network.wireless', 'status', {}) || {};
	let radio;

	for (let name, r in st)
		if (length(filter(r.interfaces || [], (i) => i.ifname == ap.ifname)))
			radio = r;
	if (!radio)
		for (let name, r in st)
			if (r.config?.band == '5g')
				radio ??= r;

	const ch = +(radio?.config?.channel || 0);
	const m = match(radio?.config?.htmode || '', /^(HT|VHT|HE|EHT)(20|40|80|160)$/);
	if (!m || !(ch >= 36 && ch <= 177))
		return null;

	const freq = chan_freq(ch), width = +m[2];
	const base = ch >= 149 ? 149 : (ch >= 100 ? 100 : 36);
	const block = width / 5;	/* channel numbers it covers */
	return {
		freq, width,
		center: width <= 40 ? freq + 10 * secondary(freq, width) :
			chan_freq(base + block * int((ch - base) / block) + block / 2 - 2)
	};
}

function switch_channel(ap, c) {
	const args = {
		phy: ap.phy,
		csa_count: 10,
		sec_channel: secondary(c.freq, c.width),
		oper_chwidth: c.width >= 160 ? 2 : (c.width == 80 ? 1 : 0),
		frequency: c.freq,
		center_freq1: c.center
	};
	/* hostapd knows a radio of a multi-radio phy as phy.radio */
	for (let radio in (ap.radio == null ? [ null ] : [ ap.radio, null ])) {
		if (radio == null)
			delete args.radio;
		else
			args.radio = radio;
		ubus.call('hostapd', 'switch_channel', args);
		if (!ubus.error())
			return true;
	}
	return false;
}

function remove_mesh() {
	ubus.call('wpa_supplicant', 'config_remove', { iface: IFNAME });
	wdev_remove(IFNAME);
	unlink(CONF);
}

/* The 5 GHz radio that is meant to run: not after "wifi down" */
function wanted_radio() {
	const st = ubus.call('network.wireless', 'status', {}) || {};

	for (let name, r in st)
		if (r.autostart && !r.disabled && r.config?.band == '5g')
			return name;
	return null;
}

/*
 * The driver refuses a mesh whose beacon interval is not that of the access
 * points (-EBUSY); wpa_supplicant alone would take 1000.
 */
function beacon_int(ap) {
	const name = ap.radio == null ? ap.phy : `${ap.phy}.${ap.radio}`;
	const m = match(readfile('/var/run/hostapd-' + name + '.conf') || '', /\nbeacon_int=([0-9]+)/);

	return m ? +m[1] : 100;
}

function supplicant_conf(c, ch, bi) {
	const rssi = int(c.rssi || 0);
	let s = 'network={\n';

	s += `\tssid=${hexenc(c.mesh_id)}\n\tmode=5\n`;
	s += `\tfrequency=${ch.freq}\n\tfixed_freq=1\n\tnoscan=1\n`;
	s += ch.width > 20 ? '\tht40=1\n' : '\tdisable_ht40=1\n';
	s += `\tmax_oper_chwidth=${ch.width == 80 ? 1 : 0}\n`;
	s += `\tkey_mgmt=SAE\n\tsae_password="${c.mesh_key}"\n\tmesh_fwding=1\n`;
	s += `\tbeacon_int=${bi}\n`;
	if (rssi < 0)
		s += `\tmesh_rssi_threshold=${rssi}\n`;
	return s + '}\n';
}

function create_mesh(ap, text) {
	const phy = phy_open(ap.phy, ap.radio);
	let f;

	if (!phy)
		return false;
	phy.macaddr_init(null, {});
	phy.wdev_add(IFNAME, { mode: 'mesh', macaddr: phy.macaddr_next() });
	if (!access(`/sys/class/net/${IFNAME}`))
		return false;
	unlink(CONF);
	f = open(CONF, 'wx', 0600);
	if (!f)
		return false;
	f.write(text);
	f.close();
	/* wpa_supplicant runs as this user */
	chown(CONF, 'network', 'network');
	ubus.call('wpa_supplicant', 'config_add', {
		driver: 'nl80211', iface: IFNAME, config: CONF, ctrl: '/var/run/wpa_supplicant'
	});
	return !ubus.error();
}

function up(c) {
	if (!valid(c)) {
		log('settings not usable');
		return 1;
	}

	const ifaces = dump_ifaces();
	const ap = find_ap(ifaces);
	const mesh = find_mesh(ifaces);
	const st = load_state();

	if (!ap) {
		/*
		 * After a Wi-Fi restart the access points may want another channel
		 * than mesh0 is on, and cannot start.
		 */
		if (mesh) {
			st.no_ap = (st.no_ap || 0) + 1;
			if (st.no_ap >= 2) {
				log('no 5 GHz network is running, mesh0 removed');
				remove_mesh();
				const radio = wanted_radio();
				if (radio)
					system([ 'wifi', 'up', radio ]);
				delete st.no_ap;
			}
			save_state(st);
		}
		return 1;
	}
	if (st.no_ap) {
		delete st.no_ap;
		save_state(st);
	}

	const want = chandef(c.channel, ap.width);
	if (!same_chan(ap, want)) {
		if (mesh)
			remove_mesh();
		st.orig ??= { freq: ap.freq, width: ap.width, center: ap.center };
		save_state(st);
		if (!switch_channel(ap, want)) {
			log(`${ap.ifname} does not change to ${want.freq} MHz`);
			return 1;
		}
		log(`wireless backhaul takes over the 5 GHz channel: ${ap.ifname} changes from ${ap.freq} to ${want.freq} MHz, ${want.width} MHz wide`);
		return 2;
	}

	const text = supplicant_conf(c, want, beacon_int(ap));
	if (mesh && readfile(CONF) == text && (!mesh.wiphy_freq || mesh.wiphy_freq == want.freq))
		return 0;
	if (mesh)
		remove_mesh();
	if (!create_mesh(ap, text)) {
		log('mesh0 not created');
		remove_mesh();
		return 1;
	}
	log(`mesh0 on ${want.freq} MHz`);
	return 0;
}

function down() {
	const st = load_state();
	const ap = find_ap(dump_ifaces());

	if (access(`/sys/class/net/${IFNAME}`))
		remove_mesh();
	unlink(CONF);
	/* A radar channel is only possible if its CAC is still valid */
	if (ap && st.orig) {
		let back = user_chan(ap) || st.orig;
		if (!same_chan(ap, back)) {
			let ok = switch_channel(ap, back);
			if (!ok && !same_chan(back, st.orig) && !same_chan(ap, st.orig)) {
				back = st.orig;
				ok = switch_channel(ap, back);
			}
			if (ok)
				log(`wireless backhaul is off: ${ap.ifname} goes back to ${back.freq} MHz`);
			else
				log(`${ap.ifname} stays on ${ap.freq} MHz until Wi-Fi is restarted`);
		}
	}
	save_state({});
	return 0;
}

function peers() {
	let n = 0;
	for (let s in (nl80211.request(nl80211.const.NL80211_CMD_GET_STATION,
				       nl80211.const.NLM_F_DUMP, { dev: IFNAME }) || []))
		if (s.sta_info?.plink_state == 4)	/* NL80211_PLINK_ESTAB */
			n++;
	return n;
}

function uci_conf() {
	const g = cursor().get_all('zmesh', 'global') || {};
	return {
		bridge: match(g.bridge || '', /^[A-Za-z0-9._-]{1,15}$/) ? g.bridge : 'br-lan',
		mode: g.backhaul_policy || 'wired',
		channel: +(g.backhaul_channel || 36),
		mesh_id: g.mesh_id || 'ZMesh-11S-BACKHAUL',
		mesh_key: g.mesh_key || '',
		rssi: +(g.mesh_rssi_threshold || 0)
	};
}

function watch() {
	let used, changed;

	while (true) {
		const want = uci_conf();
		const now = clock(true)[0];

		if (sprintf('%J', want) == sprintf('%J', used)) {
			changed = null;
		} else {
			changed ??= now;
			if (!used || now - changed >= SETTLE || !peers()) {
				used = want;
				changed = null;
			}
		}
		if (used.mode in [ 'auto', 'wireless' ] && up(used) == 0 &&
		    !access(`/sys/class/net/${used.bridge}/brif/${IFNAME}`))
			system([ 'ip', 'link', 'set', IFNAME, 'master', used.bridge ]);
		sleep(PERIOD * 1000);
	}
}

function status() {
	const ifaces = dump_ifaces();
	const mesh = find_mesh(ifaces);
	const br = access(`/sys/class/net/${IFNAME}/brport`);

	printf('%.J\n', {
		up: !!mesh,
		freq: mesh?.wiphy_freq,
		peers: mesh ? peers() : 0,
		bridged: !!br,
		isolated: br ? trim(readfile(`/sys/class/net/${IFNAME}/brport/isolated`)) == '1' : false,
		ap: find_ap(ifaces),
		original: load_state().orig
	});
	return 0;
}

switch (ARGV[0]) {
case 'up':
	exit(ARGV[1] ? up(read_conf(ARGV[1])) : 1);
case 'down':
	exit(down());
case 'watch':
	watch();
	break;
case 'status':
	exit(status());
default:
	warn('Usage: zmesh-backhaul up <file> | down | watch | status\n');
	exit(1);
}
