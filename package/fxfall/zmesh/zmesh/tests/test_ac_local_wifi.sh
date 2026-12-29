#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Host test for this unit's Wi-Fi with networks of the AC page (wlan_profile):
# apply-local-ac sets the networks, sync-local-wifi still the guest network and
# the radio settings, and one SSID never ends up on two APs of a radio.
#
#   UCODE=/path/to/ucode [UCODE_LIB=/path/to/lib] sh tests/test_ac_local_wifi.sh

set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../files/sync-local-wifi.uc"
APPLY="$HERE/../files/apply-local-ac.uc"
UCODE="${UCODE:-ucode}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fails=0
C="$T/c"

check() {
	if [ "$2" = "$3" ]; then
		echo "ok   $1: $2"
	else
		echo "FAIL $1: '$2', want '$3'"
		fails=$((fails + 1))
	fi
}

# opt <file> <section> <option>: option or list items
opt() {
	awk -v s="$2" -v o="$3" '
		$1 == "config" { gsub(/\047/, "", $3); cur = $3 }
		cur == s && ($1 == "option" || $1 == "list") && $2 == o {
			v = $0; sub(/^[ \t]*(option|list)[ \t]+[^ \t]+[ \t]+/, "", v); gsub(/\047/, "", v)
			r = r (f ? " " : "") v; f = 1
		}
		END { print f ? r : "<unset>" }' "$C/$1"
}

run() {
	rc=0
	ZMESH_UCI_CONFDIR="$C" ZMESH_DRY_RUN=1 ZMESH_SCHED_JSON="$T/sched.json" \
	ZMESH_LOCAL_MAC=02:00:00:00:00:01 ZMESH_WIFI_WAIT_FILE="$T/wait" \
	ZMESH_FT_RUNTIME_JSON="$T/none" ZMESH_CLUSTER_STATE_JSON="$T/none" \
		LD_LIBRARY_PATH="${UCODE_LIB:-}" "$UCODE" "$SCRIPT" "$@" 2>"$T/err" || rc=$?
}

# zmesh <guest_enabled> [options...]
zmesh() {
	en="$1"; shift
	{
		printf "config zmesh 'global'\n\toption enabled '1'\n\toption role 'controller'\n"
		printf "\toption onboard_state 'configured'\n\toption roam_11r '0'\n\toption ssid 'Home'\n"
		printf "\toption passphrase 'pass-2g-1234'\n\toption guest_enabled '%s'\n" "$en"
		printf "\toption guest_ssid 'Visitors'\n\toption guest_key 'visitor-key'\n"
		for o in "$@"; do printf "\toption %s '%s'\n" "${o%%=*}" "${o#*=}"; done
	} > "$C/zmesh"
}

router() {
	rm -rf "$C"; mkdir -p "$C"
	for r in 0:2g 1:5g; do
		printf "config wifi-device 'radio%s'\n\toption band '%s'\n\n" "${r%:*}" "${r#*:}"
		printf "config wifi-iface 'default_radio%s'\n\toption device 'radio%s'\n\toption network 'lan'\n\toption mode 'ap'\n\toption ssid 'User'\n\toption encryption 'psk2'\n\toption key 'userkey99'\n\n" "${r%:*}" "${r%:*}"
	done > "$C/wireless"
	cat > "$C/network" <<'EOS'
config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'

config interface 'wan'
	option device 'eth1'
	option proto 'pppoe'

config device 'cam_dev'
	option type 'bridge'
	option name 'br-other'

config interface 'other'
	option device 'br-other'
	option proto 'static'
	list ipaddr '192.168.60.1/23'
EOS
	cat > "$C/dhcp" <<'EOS'
config dhcp 'lan'
	option interface 'lan'
	option start '100'
EOS
	cat > "$C/firewall" <<'EOS'
config defaults
	option input 'REJECT'

config zone
	option name 'lan'
	list network 'lan'
	option input 'ACCEPT'

config zone
	option name 'wan'
	list network 'wan'
	list network 'wan6'
	option masq '1'

config forwarding
	option src 'lan'
	option dest 'wan'
EOS
}

ac() {
	printf "\nconfig wlan_profile 'corp'\n\toption ssid 'Corp'\n" >> "$C/zmesh"
}

# plan <vap json...>
plan() {
	printf '{"bridge":"br-lan","mgmt_vlan":1,"beacon_int_ms":100,"vaps":[%s]}' "$1" > "$T/plan"
	rc=0
	ZMESH_UCI_CONFDIR="$C" ZMESH_DRY_RUN=1 ZMESH_QOS_HOOK=/nonexistent \
		LD_LIBRARY_PATH="${UCODE_LIB:-}" "$UCODE" "$APPLY" --plan "$T/plan" 2>"$T/err" || rc=$?
	check "apply-local-ac" "$rc" 0
}

aps() { grep -c "option ssid '$1'" "$C/wireless" || true; }
secs() { grep -c "config wifi-iface '$1" "$C/wireless" || true; }

HOME_V='{"ssid":"Home","passphrase":"pass-2g-1234","akm_mask":1,"band_mask":7,"vlan_id":0}'
CORP_V='{"ssid":"Corp","passphrase":"corp-pass-12","akm_mask":1,"band_mask":7,"vlan_id":0}'
VLAN_V='{"ssid":"Office","passphrase":"offi-pass-12","akm_mask":1,"band_mask":7,"vlan_id":20}'

echo "== simple settings, then the first AC network"
router; zmesh 1 iot_enabled=1 iot_ssid=Things iot_key=things-key smart_connect=1
run; check "sync" "$rc" 0
check "home APs" "$(aps Home)" 2
check "IoT AP" "$(secs zmesh_iot_)" 1
check "guest APs" "$(secs zmesh_guest_)" 2
ac; plan "$HOME_V,$CORP_V"; run; check "sync" "$rc" 0
check "home once per radio" "$(aps Home)" 2
check "corp once per radio" "$(aps Corp)" 2
check "home on the user's AP" "$(opt wireless default_radio0 ssid)" Home
check "IoT AP of the simple settings gone" "$(secs zmesh_iot_)" 0
check "guest APs stay" "$(secs zmesh_guest_)" 2

echo "== the sync leaves the AC networks alone"
cp "$C/wireless" "$T/w1"; run
check "nothing changed" "$(cmp -s "$C/wireless" "$T/w1" && echo same)" same

echo "== guest off"
zmesh 0; ac; run; check "sync" "$rc" 0
check "guest APs gone" "$(secs zmesh_guest_)" 0
check "guest network gone" "$(opt network zmesh_guest device)" "<unset>"
check "AC networks stay" "$(aps Corp)" 2

echo "== a VLAN network first"
router; zmesh 0 smart_connect=1; run
ac; plan "$VLAN_V,$HOME_V"
check "home once per radio" "$(aps Home)" 2
check "home on the user's AP" "$(opt wireless default_radio1 ssid)" Home
check "office once per radio" "$(aps Office)" 2

echo "== radio settings of this unit"
printf "\nconfig node 'me'\n\toption node_id '02:00:00:00:00:01'\n\toption band_2g_disabled '1'\n\toption band_5g_beacon_int '200'\n" >> "$C/zmesh"
run; plan "$VLAN_V,$HOME_V"
check "2.4G off" "$(opt wireless radio0 disabled)" 1
check "own beacon interval stays" "$(opt wireless radio1 beacon_int)" 200

echo "== Mesh off"
sed -i "s/option enabled '1'/option enabled '0'/" "$C/zmesh"; run --restore
check "AC APs gone" "$(secs zmesh_ac_)" 0
check "user's SSID back" "$(opt wireless default_radio0 ssid)" User
check "2.4G back on" "$(opt wireless radio0 disabled)" "<unset>"

[ "$fails" = 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "test_ac_local_wifi: OK"
