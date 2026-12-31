#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Host test: a name or key the user sets in Network > Wireless survives the
# controller sync of sync-local-wifi and goes into the Mesh profile; a Mesh
# page saved later wins again; a key is never dropped for an open profile.
#
#   UCODE=/path/to/ucode [UCODE_LIB=/path/to/lib] sh tests/test_sync_local_wifi_edit.sh
#
# Needs a host ucode with the uci and fs modules. Runs on a scratch config
# directory only (ZMESH_UCI_CONFDIR, ZMESH_DRY_RUN=1: no reload).

set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../files/sync-local-wifi.uc"
UCODE="${UCODE:-ucode}"
UCODE_LIB="${UCODE_LIB:-}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fails=0
W="$T/c/wireless"
Z="$T/c/zmesh"
mkdir -p "$T/c"

# sync [flag]: one run on the present config, as on each zmeshd start
sync() {
	ZMESH_UCI_CONFDIR="$T/c" ZMESH_DRY_RUN=1 ZMESH_BOARD_JSON="$T/none.json" \
	ZMESH_FT_RUNTIME_JSON="$T/none.json" ZMESH_CLUSTER_STATE_JSON="$T/none.json" \
	ZMESH_WIFI_WAIT_FILE="$T/wait" ZMESH_SCHED_JSON="$T/none.json" ZMESH_LOCAL_MAC="02:00:00:00:00:01" \
	LD_LIBRARY_PATH="$UCODE_LIB" "$UCODE" ${UCODE_LIB:+-L "$UCODE_LIB/ucode"} \
		"$SCRIPT" "$@" 2> "$T/err" || {
		echo "FAIL $name: script exit $?"; cat "$T/err"; fails=$((fails + 1)); }
}

# opt <file> <section> <option>: value (lists: space separated) or <unset>
opt() {
	awk -v s="$2" -v o="$3" '
		$1 == "config" { gsub(/\047/, "", $3); cur = $3 }
		cur == s && ($1 == "option" || $1 == "list") && $2 == o {
			v = $0; sub(/^[ \t]*(option|list)[ \t]+[^ \t]+[ \t]+/, "", v); gsub(/\047/, "", v)
			r = (f ? r " " : "") v; f = 1 }
		END { print (f ? r : "<unset>") }' "$1"
}

check() {
	if [ "$3" = "$4" ]; then
		echo "ok   $1: $2 = $3"
	else
		echo "FAIL $1: $2 = '$3', want '$4'"
		fails=$((fails + 1))
	fi
}


# put <file> <section> <option> [value]: as LuCI would save it; no value: delete
put() {
	awk -v s="$2" -v o="$3" -v v="${4-}" -v set="$#" '
		function out() { if (cur == s && !done && set > 3) { print "\toption " o " \047" v "\047"; done = 1 } }
		$1 == "config" { out(); cur = $3; gsub(/\047/, "", cur) }
		cur == s && ($1 == "option" || $1 == "list") && $2 == o { next }
		NF { print }
		END { out() }' "$1" > "$T/put" && cp "$T/put" "$1"
}

# ap <section> <ssid> <encryption> <key>
ap() {
	put "$W" "$1" ssid "$2"
	put "$W" "$1" encryption "$3"
	if [ -n "$4" ]; then put "$W" "$1" key "$4"; else put "$W" "$1" key; fi
}

# wifi <section> <what> <ssid> <encryption> <key>
wifi() {
	check "$name" "$2 ssid" "$(opt "$W" "$1" ssid)" "$3"
	check "$name" "$2 encryption" "$(opt "$W" "$1" encryption)" "$4"
	check "$name" "$2 key" "$(opt "$W" "$1" key)" "$5"
}

# profile <2G ssid> <enc> <key> <5G ssid> <enc> <key>
profile() {
	check "$name" "profile 2G" "$(opt "$Z" global ssid) $(opt "$Z" global encryption) $(opt "$Z" global passphrase)" "$1 $2 $3"
	check "$name" "profile 5G" "$(opt "$Z" global ssid_5g) $(opt "$Z" global encryption_5g) $(opt "$Z" global key_5g)" "$4 $5 $6"
}

# Another run changes nothing: no Wi-Fi reload on every start
stable() {
	cp "$W" "$T/w.was"; cp "$Z" "$T/z.was"
	sync
	cmp -s "$W" "$T/w.was" && cmp -s "$Z" "$T/z.was" && echo "ok   $name: second run changes nothing" || {
		echo "FAIL $name: second run"; diff "$T/w.was" "$W"; diff "$T/z.was" "$Z"; fails=$((fails + 1)); }
}

# A Full unit after its first boot, wireless at the firmware default
fresh() {
	cat > "$Z" <<-'EOF'
	config zmesh 'global'
		option enabled '1'
		option role 'controller'
		option onboard_state 'standalone'
		option ssid 'ZMesh'
		option passphrase ''
		option encryption 'sae-mixed'
		option hidden '0'
		option smart_connect '0'
		option roam_11r 'auto'
		option import_local_wifi '1'
	EOF
	cat > "$W" <<-'EOF'
	config wifi-device 'radio0'
		option band '2g'
		option channel '1'

	config wifi-iface 'default_radio0'
		option device 'radio0'
		option network 'lan'
		option mode 'ap'
		option ssid 'ZWRT-2G'
		option encryption 'none'

	config wifi-device 'radio1'
		option band '5g'
		option channel '36'

	config wifi-iface 'default_radio1'
		option device 'radio1'
		option network 'lan'
		option mode 'ap'
		option ssid 'ZWRT-5G'
		option encryption 'none'
	EOF
	sync
}

# The state versions without zmesh_set_ marks on the APs left
as_old() {
	grep -v -E 'zmesh_set_(ssid|encryption|key|hidden)' "$W" > "$T/put"; cp "$T/put" "$W"
	put "$Z" global local_wifi
}

# save <2G ssid> <enc> <key> <5G ssid> <enc> <key>: the Mesh page
save() {
	put "$Z" global ssid "$1"; put "$Z" global encryption "$2"; put "$Z" global passphrase "$3"
	put "$Z" global ssid_5g "$4"; put "$Z" global encryption_5g "$5"; put "$Z" global key_5g "$6"
	sync --force
}

# --- 1. Names and keys set in Network > Wireless, then zmeshd restarts
name=edit; fresh
profile ZWRT-2G none "<unset>" ZWRT-5G none "<unset>"
ap default_radio0 10. psk-mixed userkey-2g
ap default_radio1 10.5G sae-mixed userkey-5g
sync
wifi default_radio0 2G 10. psk-mixed userkey-2g
wifi default_radio1 5G 10.5G sae-mixed userkey-5g
profile 10. psk-mixed userkey-2g 10.5G sae-mixed userkey-5g
check edit "no old value kept" "$(opt "$W" default_radio0 zmesh_orig_ssid)" "<unset>"
stable

name=edit-again
ap default_radio1 10.5G sae-mixed newkey-5g
sync
wifi default_radio1 5G 10.5G sae-mixed newkey-5g
profile 10. psk-mixed userkey-2g 10.5G sae-mixed newkey-5g

name=mesh-off
put "$Z" global enabled 0
sync
wifi default_radio0 2G 10. psk-mixed userkey-2g
wifi default_radio1 5G 10.5G sae-mixed newkey-5g
check mesh-off "marks gone" "$(grep -c zmesh_ "$W" || true)" "0"
ap default_radio0 Off psk2 offkey-2g
put "$Z" global enabled 1
sync --force
wifi default_radio0 "2G changed while off" Off psk2 offkey-2g

# --- 2. Upgrade of a unit whose APs were already opened: the values come back
name=bad-state; fresh
put "$W" default_radio0 zmesh_orig_ssid 10.
put "$W" default_radio0 zmesh_orig_encryption psk-mixed
put "$W" default_radio0 zmesh_orig_key userkey-2g
put "$W" default_radio1 zmesh_orig_ssid 10.5G
put "$W" default_radio1 zmesh_orig_encryption psk2
put "$W" default_radio1 zmesh_orig_key userkey-5g
as_old
sync
wifi default_radio0 2G 10. psk-mixed userkey-2g
wifi default_radio1 5G 10.5G psk2 userkey-5g
profile 10. psk-mixed userkey-2g 10.5G psk2 userkey-5g
stable

# --- 3. Upgrade right after the change, before the old version undid it; an
# older saved value does not come back
name=pending; fresh
ap default_radio0 New psk2 newkey-2g
put "$W" default_radio0 zmesh_orig_ssid Older
put "$W" default_radio0 zmesh_orig_encryption psk2
put "$W" default_radio0 zmesh_orig_key olderkey
as_old
sync
wifi default_radio0 2G New psk2 newkey-2g
wifi default_radio1 5G ZWRT-5G none "<unset>"
profile New psk2 newkey-2g ZWRT-5G none "<unset>"

# --- 4. Mesh page saved: it wins over the APs, a later change of an AP wins again
name=page; fresh
ap default_radio0 Mine psk2 minekey-2g
sync
save Page sae-mixed pagekey-1 Page-5 psk2 pagekey-5
wifi default_radio0 2G Page sae-mixed pagekey-1
wifi default_radio1 5G Page-5 psk2 pagekey-5
check page "2G saved for Mesh off" "$(opt "$W" default_radio0 zmesh_orig_key)" "minekey-2g"
stable
name=page-then-ap
ap default_radio1 Mine-5 sae minekey-5
sync
wifi default_radio0 2G Page sae-mixed pagekey-1
wifi default_radio1 5G Mine-5 sae minekey-5
profile Page sae-mixed pagekey-1 Mine-5 sae minekey-5
name=page-open
save Page none "" Page-5 none ""
wifi default_radio0 "2G open as saved" Page none "<unset>"
stable

# --- 5. LuCI rolls Network > Wireless back: the profile goes back too
name=rollback; fresh
ap default_radio0 A psk2 akey-1234
sync
cp "$W" "$T/snap"
ap default_radio0 B psk2 bkey-1234
sync
cp "$T/snap" "$W"
sync
wifi default_radio0 2G A psk2 akey-1234
check rollback "profile" "$(opt "$Z" global ssid)" "A"

# --- 6. One name for all bands: kept while the bands agree, else split
name=unified; fresh
put "$Z" global smart_connect 1
save One psk2 onekey-1 One psk2 onekey-1
ap default_radio0 Two psk2 twokey-2
ap default_radio1 Two psk2 twokey-2
sync
check unified "still unified" "$(opt "$Z" global smart_connect)" "1"
profile Two psk2 twokey-2 Two psk2 twokey-2
put "$W" radio1 disabled 1
ap default_radio0 Three psk2 threekey-3
sync
check unified "still unified, 5G off" "$(opt "$Z" global smart_connect)" "1"
put "$W" radio1 disabled
ap default_radio1 Two-5 psk2 twokey-2
sync
check unified "split" "$(opt "$Z" global smart_connect)" "0"
wifi default_radio1 5G Two-5 psk2 twokey-2
wifi default_radio0 2G Three psk2 threekey-3

# --- 7. OWE cannot go into the profile: left as set, also on the next start
name=owe; fresh
ap default_radio0 Home psk2 homekey-1
ap default_radio1 Home-OWE owe ""
sync
wifi default_radio0 2G Home psk2 homekey-1
wifi default_radio1 5G Home-OWE owe "<unset>"
check owe "nodes' 5G not open" "$(opt "$Z" global encryption_5g)" "psk2"
stable

name=owe-old; fresh
save Page psk2 pagekey-1 Page-5 psk2 pagekey-5
ap default_radio1 Home-OWE owe ""
as_old
sync
wifi default_radio1 5G Home-OWE owe "<unset>"
profile Page psk2 pagekey-1 Page-5 psk2 pagekey-5
stable

# --- 8. Hidden on one band only: left as set, name and key still go over
name=hidden; fresh
ap default_radio0 Hid psk2 hidkey-12
ap default_radio1 Hid-5 psk2 hidkey-12
put "$W" default_radio1 hidden 1
sync
check hidden "2G" "$(opt "$W" default_radio0 hidden)" "0"
check hidden "5G" "$(opt "$W" default_radio1 hidden)" "1"
profile Hid psk2 hidkey-12 Hid-5 psk2 hidkey-12
stable
name=hidden-both
put "$W" default_radio0 hidden 1
sync
check hidden-both "profile" "$(opt "$Z" global hidden)" "1"
stable

# --- 9. 5G radio off: nodes get no open 5G; switched on later its open
# default does not open the mesh
name=off5; fresh
put "$W" radio1 disabled 1
ap default_radio0 Home psk2 homekey-1
sync
profile Home psk2 homekey-1 ZWRT-5G psk2 homekey-1
put "$W" radio1 disabled
sync
wifi default_radio1 5G ZWRT-5G psk2 homekey-1
name=open-on-purpose
ap default_radio1 ZWRT-5G none ""
sync
wifi default_radio1 5G ZWRT-5G none "<unset>"
wifi default_radio0 2G Home psk2 homekey-1

# --- 10. An open profile set through uci does not open an AP with a key
name=guard; fresh
put "$Z" global import_local_wifi; put "$Z" global local_wifi 0
put "$Z" global ssid Cafe
for o in ssid encryption key hidden; do
	put "$W" default_radio0 "zmesh_set_$o"
done
ap default_radio0 Private psk2 private-1
sync
wifi default_radio0 2G Private psk2 private-1
sync --force
wifi default_radio0 "2G after the page" Cafe none "<unset>"

# --- 11. Controller, then agent, then controller: the Wi-Fi of the other
# controller is no change by the user
name=agent; fresh
save Own psk2 ownkey-12 Own-5 psk2 ownkey-12
put "$Z" global role agent
ap default_radio0 Theirs psk2 theirkey-1
ap default_radio1 Theirs-5 psk2 theirkey-1
sync
wifi default_radio0 "2G as agent" Theirs psk2 theirkey-1
put "$Z" global role controller
sync
wifi default_radio0 "2G as controller" Own psk2 ownkey-12
profile Own psk2 ownkey-12 Own-5 psk2 ownkey-12

name=off-agent; fresh
ap default_radio0 Own psk2 ownkey-12
ap default_radio1 Own-5 psk2 ownkey-12
sync
put "$Z" global enabled 0
sync
put "$Z" global enabled 1; put "$Z" global role agent
ap default_radio0 Theirs psk2 theirkey-1
ap default_radio1 Theirs-5 psk2 theirkey-1
sync
put "$Z" global role controller
sync --force
wifi default_radio0 "2G as controller" Own psk2 ownkey-12
profile Own psk2 ownkey-12 Own-5 psk2 ownkey-12

# --- 12. Second SSID of the user and switched-off APs stay out of it
name=extra; fresh
cat >> "$W" <<-'EOF'
config wifi-iface 'wifinet2'
	option device 'radio0'
	option network 'lan'
	option mode 'ap'
	option ssid 'Second'
	option encryption 'psk2'
	option key 'second-key'
EOF
sync
wifi wifinet2 "second SSID" Second psk2 second-key
check extra "not marked" "$(opt "$W" wifinet2 zmesh_set_ssid)" "<unset>"
check extra "profile" "$(opt "$Z" global ssid)" "ZWRT-2G"

# --- 13. This node's own name set and taken away again: the profile keeps its names
name=override; fresh
ap default_radio0 Home psk2 homekey-1
ap default_radio1 Home-5 psk2 homekey-5
sync
printf "\nconfig node 'n1'\n\toption node_id '02:00:00:00:00:01'\n\toption ssid_override 'Attic'\n" >> "$Z"
sync --force
wifi default_radio0 "2G with an own name" Attic psk2 homekey-1
profile Home psk2 homekey-1 Home-5 psk2 homekey-5
stable
put "$Z" n1 ssid_override
sync --force
wifi default_radio0 2G Home psk2 homekey-1
wifi default_radio1 5G Home-5 psk2 homekey-5
profile Home psk2 homekey-1 Home-5 psk2 homekey-5
stable

# WDS belongs only to the primary LAN AP. Keep the user's options when
# the primary changes, an AC takes over or the box becomes an agent.
wds() {
	check "$name" "$1 wds/multi_ap/wps_pushbutton" \
		"$(opt "$W" "$1" wds) $(opt "$W" "$1" multi_ap) $(opt "$W" "$1" wps_pushbutton)" "$2"
}
name=wds; fresh
put "$W" default_radio0 wds 0
put "$W" default_radio0 multi_ap 2
put "$W" default_radio1 wps_pushbutton 0
cat >> "$W" <<-'EOF'

config wifi-iface 'extra'
	option device 'radio1'
	option network 'lan'
	option mode 'ap'
	option ssid 'Extra'
	option encryption 'psk2'
	option key 'extra-key'
EOF
save Home psk2 homekey-1 Home-5 sae-mixed homekey-5
wds default_radio0 "0 2 <unset>"
wds default_radio1 "<unset> <unset> 0"
put "$Z" global backhaul_policy auto
sync
wds default_radio0 "1 3 1"
wds default_radio1 "1 3 1"
wds extra "<unset> <unset> <unset>"
stable
put "$Z" global backhaul_policy wireless
put "$W" default_radio1 disabled 1
sync
wds default_radio1 "<unset> <unset> 0"
wds extra "1 3 1"
put "$W" default_radio0 multi_ap 1
put "$Z" global backhaul_policy wired
sync
wds default_radio0 "0 1 <unset>"
wds extra "<unset> <unset> <unset>"
stable

name=wds-ac; fresh
put "$Z" global backhaul_policy wireless
save Home psk2 homekey-1 Home-5 sae-mixed homekey-5
wds default_radio1 "1 3 1"
printf "\nconfig wlan_profile 'store'\n\toption ssid 'Store'\n" >> "$Z"
sync
wds default_radio0 "<unset> <unset> <unset>"
wds default_radio1 "<unset> <unset> <unset>"
stable

name=wds-no-profile; fresh
put "$W" default_radio0 wds 0
put "$W" default_radio1 wps_pushbutton 0
put "$Z" global backhaul_policy auto
save Home psk2 homekey-1 Home-5 sae-mixed homekey-5
wds default_radio1 "1 3 1"
put "$Z" global backhaul_policy wired
put "$Z" global ssid
put "$W" default_radio0 multi_ap 1
sync
wds default_radio0 "0 1 <unset>"
wds default_radio1 "<unset> <unset> 0"
wifi default_radio0 "keep AP" Home psk2 homekey-1
stable

name=wds-no-radio; fresh
put "$Z" global backhaul_policy auto
save Home psk2 homekey-1 Home-5 sae-mixed homekey-5
wds default_radio0 "1 3 1"
awk '$1 == "config" { drop = $2 == "wifi-device" } !drop' "$W" > "$T/no-radio"
cp "$T/no-radio" "$W"
sync
wds default_radio0 "<unset> <unset> <unset>"
wds default_radio1 "<unset> <unset> <unset>"
stable

name=wds-agent; fresh
put "$Z" global backhaul_policy auto
save Home psk2 homekey-1 Home-5 sae-mixed homekey-5
wds default_radio0 "1 3 1"
put "$Z" global role agent
sync
wds default_radio0 "<unset> <unset> <unset>"
wds default_radio1 "<unset> <unset> <unset>"
stable

if [ "$fails" -ne 0 ]; then
	echo "$fails failure(s)"
	exit 1
fi
echo "all sync-local-wifi edit checks passed"
