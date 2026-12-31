#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# G7615AV5 #29. Run over Ethernet, e.g.
#   sh /tmp/g7615av5-wifi-watch.sh 1200 > /tmp/wifi-watch.txt
# Keep both APs on. Do NOT run wifi29.sh, rf.sh, or any other regidx
# reader/writer on either PHY at the same time. They share one selector.
# Only the debugfs selector is written. No scan, reset, RF write or reload.
# Observations are sequential. Counters and RF values do not prove reception.

export LC_ALL=C
sys=/sys
proc=/proc
debug=$sys/kernel/debug/ieee80211

fail() {
	echo "$*" >&2
	exit 1
}

usage() {
	echo "Usage: sh g7615av5-wifi-watch.sh [seconds (1-3600, default 1200)]" >&2
	exit 2
}

[ "$#" -le 1 ] || usage
duration=${1-1200}
case "$duration" in ''|0*|*[!0-9]*|?????*) usage ;; esac
[ "$duration" -le 3600 ] || usage

for cmd in iw awk cat grep tr timeout flock; do
	command -v "$cmd" >/dev/null || fail "Missing $cmd"
done
tr '\000' '\n' < "$proc/device-tree/compatible" | grep -qx 'zte,g7615av5' ||
	fail "This diagnostic requires a G7615AV5"

# Both MT7916 PHYs belong to the primary PCI function. Do not assume
# phy0/phy1 names, interface order or that another wireless adapter is absent.
ids=' '
dir=
for phy in "$sys"/class/ieee80211/*; do
	[ -r "$phy/device/vendor" ] && read -r vendor < "$phy/device/vendor" || continue
	[ -r "$phy/device/device" ] && read -r device < "$phy/device/device" || continue
	[ "$vendor:$device" = 0x14c3:0x7906 ] || continue
	read -r id < "$phy/index" || continue
	case "$id" in ''|*[!0-9]*) continue ;; esac
	ids="$ids$id "
	d=$debug/${phy##*/}/mt76
	if [ -z "$dir" ] && [ -r "$d/rf_regval" ] && [ -r "$d/regidx" ] && [ -w "$d/regidx" ]; then
		dir=$d
	fi
done
[ -n "$dir" ] || fail "No accessible MT7916 debugfs nodes on the G7615AV5"

# Advisory only. An unrelated tool may ignore this lock. Check before
# changing the index and on either side of the RF read. Never restore over
# a different selection. SIGKILL and an unbound driver cannot be recovered.
exec 9<"$debug"
flock -n 9 || fail "MT7916 monitor busy or lock unavailable"
read -r saved < "$dir/regidx" || fail "Cannot save regidx"
case "$saved" in ''|*[!0-9]*) fail "Unexpected regidx format" ;; esac
selected=$saved
check_index() {
	read -r current < "$dir/regidx" && [ "$current" = "$selected" ] && return 0
	# The selector is no longer ours, including during exit cleanup.
	selected=$saved
	fail "regidx unavailable or changed by another reader, stopping without overwriting it"
}

restore() {
	[ "$selected" != "$saved" ] || return 0
	check_index
	printf '%s\n' "$saved" > "$dir/regidx" || fail "Cannot restore regidx"
	selected=$saved
	check_index
}

trap 'trap "" HUP INT PIPE TERM; restore' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

radio() {
	line=
	for path in 0 1 2 3 4; do
		values=
		for offset in 5c4 084 080 464 8e8 908; do
			check_index
			selected=$(( (path << 24) | 0x$offset ))
			printf '%s\n' "$selected" > "$dir/regidx" || fail "Cannot select RF index"
			check_index
			value=$(timeout -k 1 3 cat "$dir/rf_regval" 9<&- 2>/dev/null) ||
				fail "RF read unavailable at path $path offset $offset"
			check_index
			case "$value" in
				0x????????) value=${value#0x} ;;
				*) fail "Invalid RF response at path $path offset $offset" ;;
			esac
			case "$value" in *[!0-9a-fA-F]*) fail "Invalid RF digits" ;; esac
			values=$values${values:+/}$value
		done
		line="$line p$path=$values"
	done
	restore
	echo "up=$now$line"
}

# Only pass through the channel number, frequency and width. The interface
# name is used locally to query the in-use survey for the first AP per band.
band() {
	if [ -z "$2" ]; then
		echo "up=$now $1 ap=no-channel"
		return
	fi
	carrier=NA
	if [ -r "$sys/class/net/$2/carrier" ] && read -r c 2>/dev/null < "$sys/class/net/$2/carrier"; then
		case "$c" in 0|1) carrier=$c ;; esac
	fi
	stats="NA/NA/NA/NA"
	if survey=$(timeout -k 1 3 iw dev "$2" survey dump 9<&- 2>/dev/null); then
		stats=$(printf '%s\n' "$survey" | awk -v freq="$4" '
			BEGIN { act = rx = bss = tx = "NA" }
			$1 == "frequency:" { inuse = ($2 == freq && /\[in use\]/) }
			inuse && $1 == "channel" && $4 ~ /^[0-9]+$/ {
				if ($2 == "active") act = $4
				if ($2 == "receive") rx = $4
				if ($2 == "transmit") tx = $4
			}
			inuse && $2 == "BSS" && $3 == "receive" && $5 ~ /^[0-9]+$/ { bss = $5 }
			END { print act "/" rx "/" bss "/" tx }')
	fi
	echo "up=$now $1 ch=$3 freq=$4 width=$5 carrier=$carrier ms=$stats"
}

sample() {
	radio
	if ! devs=$(timeout -k 1 3 iw dev 9<&- 2>/dev/null); then
		echo "up=$now iw=unavailable"
		return
	fi
	aps=$(printf '%s\n' "$devs" | awk -v ids="$ids" '
		/^phy#[0-9]+$/ { ok = index(ids, " " substr($1, 5) " "); name = "" }
		$1 == "Interface" { name = $2; type = "" }
		$1 == "type" { type = $2 }
		ok && type == "AP" && name ~ /^[a-zA-Z0-9_.-]+$/ &&
		$1 == "channel" && $2 ~ /^[0-9]+$/ && $3 ~ /^\([0-9]+$/ {
			f = substr($3, 2) + 0
			b = (f >= 2400 && f <= 2500) ? "2g" : ((f >= 5000 && f < 5925) ? "5g" : "")
			w = ($5 == "width:" && $6 ~ /^[0-9]+$/) ? $6 : "NA"
			if (b && !seen[b]++) print b, name, $2, f, w
		}')
	for b in 2g 5g; do
		# The parser above produces only validated, space-free tokens.
		set -- $(printf '%s\n' "$aps" | awk -v band="$b" '$1 == band')
		band "$b" "$2" "$3" "$4" "$5"
	done
}

uptime_s() {
	read -r up idle < "$proc/uptime" || fail "Cannot read uptime"
	now=${up%%.*}
	case "$now" in ''|*[!0-9]*) fail "Invalid uptime" ;; esac
}

echo "# G7615AV5 MT7916, up in seconds, interval 10 s, NA = unavailable"
echo "# p0..4 = 5c4/084/080/464/8e8/908 hex, ms = active/rx/BSS-rx/tx (cumulative)"
uptime_s
end=$((now + duration))
while [ "$now" -lt "$end" ]; do
	next=$((now + 10))
	sample
	[ "$next" -lt "$end" ] || break
	uptime_s
	[ "$now" -ge "$next" ] || sleep "$((next - now))" 9<&- || exit 1
	uptime_s
done
