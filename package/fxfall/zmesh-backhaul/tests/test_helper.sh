#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# zmesh-backhaul.uc against a simulated hostapd, wpa_supplicant and nl80211.
# Usage: test_helper.sh <ucode> <directory with fs.so>
set -e
UCODE=$1 LIB=$2
SRC=$(cd "$(dirname "$0")/../files" && pwd)/zmesh-backhaul.uc
T=$(mktemp -d)
trap 'rm -rf "${T:?}"' EXIT
fail() { echo "FAIL: $*"; cat "$T/calls"; exit 1; }

mkdir -p "$T/run" "$T/sys/class/ieee80211/phy0" "$T/sys/class/net"
echo 0 > "$T/sys/class/ieee80211/phy0/index"
# glob() results are cut at /sys, so keep the depth of the real path
sed "s#'/var/run/#'$T/run/#; s#/sys/class/ieee80211/\*/index#$T&#; s#\`/sys/#\`$T/sys/#g;
     s#split(p, '/')\[4\]#split(substr(p, length('$T')), '/')[4]#;
     s#/usr/share/hostap/common.uc#$T/common.uc#; s#\[ 'wifi', 'up', radio \]#'echo wifi up ' + radio + ' >> $T/calls'#" \
	"$SRC" > "$T/helper.uc"

cat > "$T/nl80211.uc" <<EOT
import { readfile } from 'fs';
const c = { NL80211_CMD_GET_INTERFACE: 5, NLM_F_DUMP: 768, NL80211_IFTYPE_AP: 3, NL80211_CMD_GET_STATION: 17 };
function request(cmd) {
	return cmd == 5 ? json(readfile('$T/ifaces')) : [ { sta_info: { plink_state: 4 } }, { sta_info: { plink_state: 1 } } ];
}
export { c as 'const', request };
EOT
cat > "$T/uci.uc" <<EOT
export function cursor() { return { get_all: () => ({}) }; };
EOT
cat > "$T/common.uc" <<EOT
import { readfile, writefile, mkdir, rmdir } from 'fs';
function wdev_remove(n) {
	writefile('$T/ifaces', sprintf('%J', filter(json(readfile('$T/ifaces')), (w) => w.ifname != n)));
	rmdir('$T/sys/class/net/' + n);
}
function phy_open(phy, radio) {
	return {
		macaddr_init: () => null, macaddr_next: () => '02:00:00:00:00:10',
		wdev_add: (n, d) => {
			const l = json(readfile('$T/ifaces'));
			push(l, { ifname: n, iftype: 7, wiphy: 0, mode: d.mode });
			writefile('$T/ifaces', sprintf('%J', l));
			mkdir('$T/sys/class/net/' + n);
		}
	};
}
export { phy_open, wdev_remove };
EOT
cat > "$T/ubus.uc" <<EOT
import { readfile, writefile, open } from 'fs';
let err;
function call(o, m, a) {
	const f = open('$T/calls', 'a');
	f.write(sprintf('%s %s %J\n', o, m, a));
	f.close();
	err = null;
	if (m == 'status')
		return { radio0: { autostart: true, config: { band: '2g', channel: 1, htmode: 'HE40' } },
			 radio1: { autostart: !readfile('$T/wifi_down'),
				   config: { band: '5g', ...json(readfile('$T/user') || '{}') } } };
	if (m == 'switch_channel') {
		if (a.radio != null && readfile('$T/no_radio') || a.frequency == +readfile('$T/refused')) {
			err = 'Not found';
			return null;
		}
		const l = json(readfile('$T/ifaces'));
		for (let w in l)
			if (w.iftype == 3 && w.wiphy_freq > 5000) {
				w.wiphy_freq = a.frequency;
				w.center_freq1 = a.center_freq1;
				w.channel_width = a.oper_chwidth ? (a.oper_chwidth == 2 ? 5 : 3) : (a.sec_channel ? 2 : 1);
			}
		writefile('$T/ifaces', sprintf('%J', l));
	}
	return {};
}
export function connect() { return { call, error: () => err }; };
EOT

run() {
	rc=0
	: > "$T/calls"
	"$UCODE" -L "$LIB/*.so" -L "$T/*.uc" "$T/helper.uc" "$@" 2> "$T/err" || rc=$?
}
ap() { # freq width-enum center [ifname]
	echo "[{\"ifname\":\"phy0-ap1\",\"iftype\":3,\"wiphy\":0,\"wiphy_freq\":2437,\"channel_width\":1},
	       {\"ifname\":\"${4:-phy0.1-ap0}\",\"iftype\":3,\"wiphy\":0,\"wiphy_freq\":$1,\"channel_width\":$2,\"center_freq1\":$3}]" > "$T/ifaces"
	rm -rf "$T/run" && mkdir "$T/run"
	rmdir "$T/sys/class/net/mesh0" 2>/dev/null || true
}
conf() {
	printf 'mode=auto\nchannel=%s\ncontroller=02:00:00:00:00:01\nmesh_id=a "b"=c\nmesh_key=%s\n' "$1" "$2" > "$T/conf"
}
calls() { grep -c . "$T/calls" || true; }

# 160 MHz on 149 -> 80 MHz on 36, then mesh0, then nothing more to do
ap 5745 5 5815
conf 36 'k"ey 0123'
run up "$T/conf"; [ $rc = 2 ] || fail "switch rc $rc $(cat "$T/err")"
grep -q '"sec_channel": 1, "oper_chwidth": 1, "frequency": 5180, "center_freq1": 5210, "radio": 1' "$T/calls" || fail "CSA"
printf 'interface=x\nbeacon_int=200\n' > "$T/run/hostapd-phy0.1.conf"
run up "$T/conf"; [ $rc = 0 ] || fail "create rc $rc $(cat "$T/err")"
grep -q 'wpa_supplicant config_add' "$T/calls" || fail "config_add"
C="$T/run/wpa_supplicant-mesh0.conf"
[ "$(stat -c %a "$C")" = 600 ] || fail "mode of the file with the key"
grep -q 'sae_password="k"ey 0123"' "$C" && grep -q 'ssid=61202262223d63$' "$C" &&
	grep -q 'frequency=5180' "$C" && grep -q 'max_oper_chwidth=1' "$C" &&
	grep -q 'beacon_int=200' "$C" || fail "supplicant conf"
grep -q 'key' "$T/calls" "$T/err" && fail "key logged"
run up "$T/conf"; [ $rc = 0 ] && [ "$(calls)" = 0 ] || fail "not idempotent"
run status > "$T/status"; [ $rc = 0 ] && grep -q "\"peers\": 1" "$T/status" || fail "status"

# New key: made again. New channel: moved again, the first channel is kept
conf 36 'another key'
run up "$T/conf"; [ $rc = 0 ] || fail "new key"
grep -q 'config_remove' "$T/calls" && grep -q 'config_add' "$T/calls" || fail "new key calls"
conf 161 'another key'
run up "$T/conf"; [ $rc = 2 ] || fail "new channel"
grep -q '"sec_channel": -1, "oper_chwidth": 1, "frequency": 5805, "center_freq1": 5775' "$T/calls" || fail "161"
run up "$T/conf"; [ $rc = 0 ] || fail "161 mesh"
run down; [ $rc = 0 ] || fail "down"
grep -q '"oper_chwidth": 2, "frequency": 5745, "center_freq1": 5815' "$T/calls" || fail "back"
rm "$T/run/hostapd-phy0.1.conf"
[ ! -e "$T/sys/class/net/mesh0" ] && [ -z "$(ls "$T/run")" ] || fail "left over"

# The user has set another channel meanwhile: that one, not the one before
back() { # channel htmode expected-call
	echo "{\"channel\":\"$1\",\"htmode\":\"$2\"}" > "$T/user"
	ap 5745 5 5815
	conf 36 'another key'
	run up "$T/conf"; [ $rc = 2 ] || fail "up before $1"
	run down; [ $rc = 0 ] || fail "down to $1"
	if [ -n "$3" ]; then
		grep -q "$3" "$T/calls" || fail "back to $1 $2"
	else
		grep -q switch_channel "$T/calls" && fail "$1 is right already"
	fi
	rm "$T/user"
}
back 44 HE160 '"sec_channel": 1, "oper_chwidth": 2, "frequency": 5220, "center_freq1": 5250'
back 157 EHT80 '"oper_chwidth": 1, "frequency": 5785, "center_freq1": 5775'
back 104 VHT40 '"sec_channel": -1, "oper_chwidth": 0, "frequency": 5520, "center_freq1": 5510'
back 132 HE80 '"frequency": 5660, "center_freq1": 5690'
back auto HE80 '"oper_chwidth": 2, "frequency": 5745, "center_freq1": 5815'
back 36 HE80 ''
echo 5520 > "$T/refused"
back 104 HE40 '"oper_chwidth": 2, "frequency": 5745, "center_freq1": 5815'
rm "$T/refused"

# Right channel already: no switch
ap 5180 3 5210
conf 36 'another key'
run up "$T/conf"; [ $rc = 0 ] || fail "same channel"
grep -q switch_channel "$T/calls" && fail "needless switch"
# The networks are gone after a Wi-Fi restart: mesh0 makes room, once
sed -i 's/"wiphy_freq": 5180,//' "$T/ifaces"
run up "$T/conf"; [ $rc = 1 ] && [ -e "$T/sys/class/net/mesh0" ] || fail "first miss"
run up "$T/conf"; [ $rc = 1 ] && [ ! -e "$T/sys/class/net/mesh0" ] || fail "second miss"
grep -q 'wifi up radio1' "$T/calls" || fail "wifi up"
run up "$T/conf"; run up "$T/conf"; grep -q 'wifi up' "$T/calls" && fail "wifi up again"
# "wifi down" stays down
ap 5180 3 5210
run up "$T/conf"; [ $rc = 0 ] || fail "mesh again"
echo 1 > "$T/wifi_down"
sed -i 's/"wiphy_freq": 5180,//' "$T/ifaces"
run up "$T/conf"; run up "$T/conf"
[ ! -e "$T/sys/class/net/mesh0" ] || fail "mesh0 after wifi down"
grep -q 'wifi up' "$T/calls" && fail "wifi up after wifi down"

# 40 and 20 MHz, radio unknown to hostapd, radar channel, bad key
ap 5745 2 5755 phy0-ap0
echo 1 > "$T/no_radio"
conf 40 'another key'
run up "$T/conf"; [ $rc = 2 ] || fail "40"
grep -q '"sec_channel": -1, "oper_chwidth": 0, "frequency": 5200, "center_freq1": 5190' "$T/calls" || fail "40 args"
ap 5745 1 5745
conf 44 'another key'
run up "$T/conf"; [ $rc = 2 ] && [ "$(calls)" = 2 ] || fail "second try without the radio"
for i in "52 longenough" "36 short"; do
	# shellcheck disable=SC2086
	conf $i
	run up "$T/conf"; [ $rc = 1 ] && [ "$(calls)" = 0 ] || fail "$i accepted"
done
echo "test_helper: OK"
