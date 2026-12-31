#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Host test using a shell stub only. Never look up real U-Boot tools.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PATH=/dev/null
. "$HERE/../base-files/lib/functions/zte_uboot_env.sh"

fw_printenv() {
	[ "$#" = 2 ] && [ "$1" = -n ] || return 99
	case "$2" in
	bootcmd) val=$test_boot ;;
	zwrt_perm) val=$test_perm ;;
	*) return 99 ;;
	esac
	case "$val" in
	crc|crc_missing)
		echo 'Warning: Bad CRC, using default environment' >&2
		[ "$val" = crc ] && val='run zwrt_arm1' || val=missing
		;;
	warn) printf 'read warning' >&2 ;;
	io) echo 'read error' >&2; return 1 ;;
	fail) return 1 ;;
	esac
	if [ "$val" = missing ]; then
		printf '## Error: "%s" not defined\n' "$2" >&2
		return 1
	fi
	printf '%s\n' "$val"
}

check() {
	test_boot=$1 test_perm=$2
	got="$(
		ZTE_UBOOT_ENV_DESC=stale
		rc=0
		{ zte_uboot_env_heroicus_rescue || rc=$?; } 2>&1
		printf '%s|%s' "$rc" "$ZTE_UBOOT_ENV_DESC"
	)"
	count=$((count + 1))
	if [ "$got" != "$3|${4:-}" ]; then
		echo "FAIL case $count (expected status $3)"
		fails=$((fails + 1))
	fi
}

count=0 fails=0
check normal missing 1
for key in zwrt_arm1 zwrt_arm2 zwrt_try1 zwrt_rescue; do
	check "run $key; private data" missing 0 'rescue bootcmd'
done
check normal 'private value' 0 'zwrt_perm set'
check normal '' 0 'zwrt_perm set'
check missing present 0 'zwrt_perm set'
check missing missing 2
check '' missing 2
check '   ' missing 2
for fault in crc crc_missing warn io fail; do
	check "$fault" missing 2
	check normal "$fault" 2
done
unset -f fw_printenv
check normal missing 2
echo "$count cases, $fails failures"
[ "$fails" = 0 ]
