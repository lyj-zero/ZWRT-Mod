#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Host test for the radio settings of the controller's own radios in
# sync-local-wifi: applied from the node section, put back when cleared,
# power levels, refused impossible values, node sections of older versions.
#
#   UCODE=/path/to/ucode [UCODE_LIB=/path/to/lib] sh tests/test_sync_local_wifi_radio.sh

set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../files/sync-local-wifi.uc"
UCODE="${UCODE:-ucode}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fails=0
W="$T/c/wireless"

check() {
	if [ "$2" = "$3" ]; then
		echo "ok   $1: $2"
	else
		echo "FAIL $1: '$2', want '$3'"
		fails=$((fails + 1))
	fi
}

# opt <file> <section> <option>
opt() {
	awk -v s="$2" -v o="$3" '
		$1 == "config" { gsub(/\047/, "", $3); cur = $3 }
		cur == s && $1 == "option" && $2 == o { v = $3; gsub(/\047/, "", v); print v; f = 1; exit }
		END { if (!f) print "<unset>" }' "$1"
}

# radio <name> <band> <options...>
radio() {
	printf "config wifi-device '%s'\n\toption band '%s'\n\toption path '%s'\n" "$1" "$2" "p-$2"
	shift 2
	for o in "$@"; do printf "\toption %s '%s'\n" "${o%%=*}" "${o#*=}"; done
	echo
}

# sync <node options...>: new node section, the wireless file is kept
sync_ov() {
	{
		printf "config zmesh 'global'\n\toption enabled '1'\n\toption role 'controller'\n"
		printf "\toption onboard_state 'configured'\n\toption roam_11r '0'\n\toption ssid 'Home'\n"
		printf "\toption passphrase 'pass-2g-1234'\n\toption beacon_interval '%s'\n\n" "${BI:-100}"
		if [ $# -gt 0 ]; then
			printf "config node 'node_me'\n\toption node_id '02:00:00:00:00:01'\n"
			for o in "$@"; do printf "\toption %s '%s'\n" "${o%%=*}" "${o#*=}"; done
		fi
	} > "$T/c/zmesh"
	ZMESH_UCI_CONFDIR="$T/c" ZMESH_DRY_RUN=1 ZMESH_LOCAL_MAC="${MAC-02:00:00:00:00:01}" \
	ZMESH_WIPHY_JSON="$T/wiphy.json" ZMESH_BOARD_JSON="$T/board.json" \
	ZMESH_FT_RUNTIME_JSON="$T/none" ZMESH_CLUSTER_STATE_JSON="$T/none" \
		LD_LIBRARY_PATH="${UCODE_LIB:-}" "$UCODE" "$SCRIPT" 2>"$T/err" ||
		{ echo "FAIL script exit $?"; fails=$((fails + 1)); }
}

start() {
	rm -rf "$T/c"; mkdir -p "$T/c"
	{ radio radio0 2g channel=6 htmode=HE20; radio radio1 5g channel=149 htmode=HE80 "$@"; } > "$W"
}

cat > "$T/board.json" <<'EOS'
{ "wlan": {
  "phy0": { "path": "p-2g", "info": { "bands": { "2G": { "modes": [ "NOHT", "HT20", "HE20", "HE40" ] } } } },
  "phy1": { "path": "p-5g", "info": { "bands": { "5G": { "modes": [ "NOHT", "HE20", "HE40", "HE80", "HE160" ] } } } } } }
EOS
cat > "$T/wiphy.json" <<'EOS'
{ "phys": [
  { "wiphy": 0, "wiphy_name": "phy0", "path": "p-2g", "wiphy_bands": [ { "freqs": [ { "freq": 2412, "max_tx_power": 2000 }, { "freq": 2437, "max_tx_power": 2000 }, { "freq": 2484, "disabled": true } ] } ] },
  { "wiphy": 1, "wiphy_name": "phy1", "path": "p-5g", "wiphy_bands": [ null, { "freqs": [ { "freq": 5180, "max_tx_power": 2300 }, { "freq": 5500, "disabled": true }, { "freq": 5745, "max_tx_power": 2800 }, { "freq": 5825, "max_tx_power": 2800 } ] } ] } ],
  "ifaces": [ { "ifname": "phy1-ap0", "wiphy": 1, "wiphy_freq": 5180 } ] }
EOS

start
sync_ov band_5g_channel=36 band_5g_htmode=HE160 band_5g_txpower=10 band_2g_disabled=1
check "set: channel" "$(opt "$W" radio1 channel)" 36
check "set: htmode" "$(opt "$W" radio1 htmode)" HE160
check "set: txpower" "$(opt "$W" radio1 txpower)" 10
check "set: 2.4G off" "$(opt "$W" radio0 disabled)" 1
sync_ov alias=x
check "cleared: channel is back" "$(opt "$W" radio1 channel)" 149
check "cleared: htmode is back" "$(opt "$W" radio1 htmode)" HE80
check "cleared: txpower is gone" "$(opt "$W" radio1 txpower)" "<unset>"
check "cleared: 2.4G on again" "$(opt "$W" radio0 disabled)" "<unset>"
check "cleared: no markers left" "$(grep -c zmesh_ "$W" || true)" 0

start
sync_ov band_5g_channel=36
sync_ov
check "node section removed: channel is back" "$(opt "$W" radio1 channel)" 149

start
sync_ov band_5g_channel=36
MAC='' sync_ov
check "own MAC not known: nothing put back" "$(opt "$W" radio1 channel)" 36

# The user changes the option later: his value stays when ours is removed
sed -i "s/option channel '36'/option channel '157'/" "$W"
sync_ov alias=x
check "user's later channel stays" "$(opt "$W" radio1 channel)" 157
check "user's later channel: no markers" "$(grep -c zmesh_ "$W" || true)" 0

start
sync_ov band_5g_channel=36 band_5g_power_level=middle
check "middle: 6 dB below the limit of channel 36" "$(opt "$W" radio1 txpower)" 17
sync_ov band_5g_channel=36 band_5g_power_level=low
check "low: 12 dB below" "$(opt "$W" radio1 txpower)" 11
sync_ov band_5g_channel=auto band_5g_power_level=middle
check "auto: limit of the running channel" "$(opt "$W" radio1 txpower)" 17
start txpower=5
sync_ov band_5g_power_level=high
check "high: driver maximum" "$(opt "$W" radio1 txpower)" "<unset>"
sync_ov alias=x
check "high cleared: the user's 5 dBm are back" "$(opt "$W" radio1 txpower)" 5

start
sync_ov band_5g_htmode=EHT160 band_5g_txpower=10
check "mode the chip does not have" "$(opt "$W" radio1 htmode)" HE80
check "the rest is still applied" "$(opt "$W" radio1 txpower)" 10
sync_ov band_5g_channel=100
check "disabled channel" "$(opt "$W" radio1 channel)" 149
sync_ov band_5g_channel=165
check "165 with 80 MHz" "$(opt "$W" radio1 channel)" 149
sync_ov band_5g_channel=165 band_5g_htmode=HE20
check "165 with 20 MHz" "$(opt "$W" radio1 channel)" 165

# '0' of older versions must not switch on a radio the user switched off
start disabled=1
sync_ov band_5g_disabled=0
check "old disabled 0" "$(opt "$W" radio1 disabled)" 1
check "old disabled 0 is removed" "$(opt "$T/c/zmesh" node_me band_5g_disabled)" "<unset>"

start
sync_ov band_5gh_channel=36
check "single 5G saved as 5gh" "$(opt "$W" radio1 channel)" 36
check "key renamed" "$(opt "$T/c/zmesh" node_me band_5g_channel)" 36
start; radio radio2 5g channel=100 htmode=HE80 >> "$W"
sync_ov band_5gh_channel=149
check "two 5G radios: 5gh is the second" "$(opt "$W" radio2 channel)" 149

start
sync_ov
check "beacon 100 is the default" "$(opt "$W" radio0 beacon_int)" "<unset>"
BI=200 sync_ov band_5g_beacon_int=300
check "beacon of the profile" "$(opt "$W" radio0 beacon_int)" 200
check "beacon of the node" "$(opt "$W" radio1 beacon_int)" 300

# Mesh off puts everything back
sync_ov band_5g_channel=36
ZMESH_UCI_CONFDIR="$T/c" ZMESH_DRY_RUN=1 LD_LIBRARY_PATH="${UCODE_LIB:-}" "$UCODE" "$SCRIPT" --restore
check "restore: channel" "$(opt "$W" radio1 channel)" 149
check "restore: no markers" "$(grep -c zmesh_ "$W" || true)" 0

[ "$fails" -eq 0 ] || { echo "$fails check(s) FAILED"; exit 1; }
echo "all sync-local-wifi radio checks passed"
