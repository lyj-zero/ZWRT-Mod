# SPDX-License-Identifier: GPL-2.0-only
#
# Read-only look at the U-Boot env through fw_printenv, which opens the env
# O_RDONLY, so a read-only "u-boot-env" partition is fine. Nothing here
# writes the env. Only single variables are read: the env also holds
# per-unit data, which must not end up in logs.

# fw_printenv can succeed with a default value after a CRC failure.
# Keep stdout on fd 3 and capture diagnostics separately. Only the exact
# undefined-variable error means a cleanly absent key (return 1).
_zte_uboot_env_read() {
	local err rc=0

	{ err="$(fw_printenv -n "$1" 2>&1 >&3)" || rc=$?; } 3>&1
	case "$rc:$err" in
	0:) return 0 ;;
	1:"## Error: \"$1\" not defined") return 1 ;;
	*) return 2 ;;
	esac
}

# Heroicus' two-try rescue env: zwrt_perm set and bootcmd "run zwrt_arm1",
# "run zwrt_arm2", "run zwrt_rescue" (zwrt_try* in older builds). U-Boot
# steps down that chain on every boot and only a running firmware that
# re-arms bootcmd after a good boot keeps it on zwrt_arm1.
#
# Returns 0 and sets ZTE_UBOOT_ENV_DESC when the env is such an env, 1 when
# it is not and 2 when the boot path is unknown (no fw_printenv, no
# /etc/fw_env.config, unreadable partition, missing bootcmd or bad CRC).
zte_uboot_env_heroicus_rescue() {
	local bc

	ZTE_UBOOT_ENV_DESC=""
	command -v fw_printenv >/dev/null 2>&1 || return 2
	bc="$(_zte_uboot_env_read bootcmd)" || {
		[ "$?" = 1 ] || return 2
		bc=""
	}

	case "$bc" in
	*zwrt_arm*|*zwrt_try*|*zwrt_rescue*)
		ZTE_UBOOT_ENV_DESC="rescue bootcmd"
		return 0
		;;
	esac

	if _zte_uboot_env_read zwrt_perm >/dev/null; then
		ZTE_UBOOT_ENV_DESC="zwrt_perm set"
		return 0
	elif [ "$?" = 1 ]; then
		# Without either key, the boot path is unknown.
		case "$bc" in
		*[![:space:]]*) return 1 ;;
		esac
	fi
	return 2
}
