#!/usr/bin/env bash
# build.sh <command>: the steps of .github/workflows/firmware-build.yml.
#
#   setup        free disk space and install the build dependencies
#   revision     print the version string, relative to the OpenWrt base (full clone needed)
#   base-config  expand one configuration with the packages of every device
#   base-tools   build host tools, toolchain and kernel for it
#   base-warm    compile all its packages, which fills the shared ccache
#   config       expand the configuration of one package and stop there
#   build        build one package and collect it
#
# Environment. The names are prefixed because make reads some generic ones (PROFILE, ...).
#   FW_SRC      source tree               FW_ID        package id (matrix.sh)
#   FW_OUT      output directory          FW_PROFILE   device profile
#   FW_TOOLKIT  device repository         FW_REVISION  version string (see revision)
#   FW_WINBOX   luci-theme-winbox tree, so that every job of a run uses the same commit
set -euo pipefail
umask 022
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
target=zte_zx279133
bin=bin/targets/zte/zx279133

log() { printf '\n=== %s (%s)\n' "$*" "$(date -u +%T)"; }
die() { echo "::error::$*"; exit 1; }

setup() {
	[[ ${GITHUB_ACTIONS:-} == true && ${FW_RUNNER:-} == github-hosted && ${RUNNER_OS:-} == Linux ]] ||
		die "setup requires a GitHub-hosted Linux runner"
	# The documentation only promises 14 GB; a build tree with its caches needs more.
	sudo rm -rf /usr/local/lib/android /usr/share/dotnet /opt/ghc /usr/local/.ghcup \
		/usr/share/swift /opt/hostedtoolcache/CodeQL &
	sudo apt-get update -q
	sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq --no-install-recommends \
		ack antlr3 asciidoc autoconf automake autopoint binutils bison build-essential \
		bzip2 clang cmake cpio curl device-tree-compiler fastjar file flex g++-multilib gawk \
		gcc-multilib gettext git gperf help2man intltool lib32gcc-s1 libc6-dev-i386 \
		libelf-dev libglib2.0-dev libgmp-dev libgnutls28-dev libltdl-dev libmpc-dev \
		libmpfr-dev libncurses-dev libpython3-dev libreadline-dev libssl-dev libtool \
		libyaml-dev lld llvm ninja-build p7zip-full patch pkgconf python3 python3-dev \
		python3-docutils python3-ply python3-pyelftools python3-setuptools qemu-utils re2c \
		rsync scons squashfs-tools subversion swig texinfo unzip wget xmlto xxd xz-utils \
		zlib1g-dev zstd
	wait
	echo "$(nproc) CPUs"; free -h; df -h /
}

# getver.sh counts from the branch point with OpenWrt, which it looks up as origin/master.
# In a clone of this repository that has to be the master branch of FW_UPSTREAM.
revision() {
	[[ ${GITHUB_ACTIONS:-} == true && ${FW_SRC:-} == "${GITHUB_WORKSPACE:?}/zwrt" ]] ||
		die "revision requires the workflow's disposable checkout"
	cd "$FW_SRC"
	git fetch -q "$FW_UPSTREAM" +refs/heads/master:refs/remotes/origin/master
	git update-ref -d refs/remotes/origin/openwrt-25.12
	git config core.abbrev 10
	git checkout -q --detach
	# getver reports the merge base hash. OTA and provenance need the Mod commit.
	local revision commit
	revision=$(bash scripts/getver.sh)
	commit=$(git rev-parse HEAD)
	[[ $revision =~ ^r[0-9]+(\+[0-9]+)?-[0-9a-f]+$ ]] || die "invalid revision $revision"
	printf '%s-%s\n' "${revision%-*}" "${commit:0:10}"
}

# ---------------------------------------------------------------- recipes

# Prepares the shell for one package; afterwards "$recipe" is the function to call.
load_recipe() { # <id>
	local script build collect_fn
	read -r script build collect_fn < <(awk -v id="$1" '$1 == id { print $4, $5, $6 }' "$here/packages.tsv") || true
	# The recipes leave the runner's own additions out of PATH, too
	export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8 LC_ALL=C.UTF-8
	JOBS=$(($(nproc) + 1))
	export JOBS BUILD_DIR=$FW_SRC BUILD_LOG=1 CCACHE_MAXSIZE=${CCACHE_MAXSIZE:-5G}
	[ -z "${FW_REVISION:-}" ] || echo "$FW_REVISION" > "$FW_SRC/version"
	if [ -z "$script" ]; then
		die "missing NNP recipe for $1"
	else
		if [ ! -d "$FW_SRC/package/zte/zte-meshd" ] && grep -rl /etc/config/zte_mesh "$FW_TOOLKIT"/files*; then
			die "the files above configure zte-meshd, but this source uses zmesh"
		fi
		# Some of the scripts start a complete local build when they are sourced
		sed -E '/^(\[ .*\] \|\| )?zwrt_main /d' "$FW_TOOLKIT/scripts/$script" > "$FW_TOOLKIT/scripts/_ci_$script"
		export WINBOX_SRC=${FW_WINBOX:-}
		# shellcheck disable=SC1090
		. "$FW_TOOLKIT/scripts/_ci_$script"
		recipe=$build
	fi
	collect=$collect_fn
}

# Known holes in the packages or the kernel stop the build. The recipes of the device
# repositories run the same check themselves.
security_check() {
	(cd "$FW_SRC" && python3 scripts/zwrt-security-check.py --report tmp/security-check.txt "$@")
}

# NNP builds are limited to the board recipes in packages.tsv.
# Request an image only for the explicitly selected 512 MiB test profile.
# The default multi-device configuration retains its RAM-only policy.
nnp_defconfig() {
	if [[ $FW_ID == g100p-full || $FW_ID == g100p-lite ]]; then
		grep -qx CONFIG_TARGET_zte_zx279133_DEVICE_zte_g100s-17n3=y .config ||
			die "G100P test image needs the 512 MiB device profile"
		printf '\nCONFIG_ZWRT_MOD_G100P_NNP_TEST=y\n' >> .config
	fi
	command make RECURSIVE_DEP_IS_ERROR=1 defconfig
}

# Runs a recipe up to and including its first "make defconfig"
configure() { # [command to run on .config first]
	(
		hook=${1:-}
		# shellcheck disable=SC2329 # called by the recipe
		make() {
			[ "$1" = defconfig ] || { command make "$@"; return; }
			[ -z "$hook" ] || "$hook"
			nnp_defconfig
			exit 0
		}
		"$recipe"
		die "$recipe did not run make defconfig"
	)
}

expected_packages() {
	echo kmod-nnp nnp-firmware zte-pon-tools luci-app-zte-pon fwupdate luci-app-fwupdate
	case "$FW_ID" in
		g7615av5-*) echo kmod-mt7915e kmod-mt7916-firmware ;;
		g100p-*) echo kmod-mt7996e kmod-mt7990-firmware uboot-envtools ;;
		f7005mv3-*) return 0 ;;
		*) die "unknown package $FW_ID" ;;
	esac
	echo kmod-zte-nnp-wed zte-wlan-caldata wpad-openssl zte-fttrd luci-app-zte-fttr
	echo zmeshd zmesh-agent zmesh-ctl zmesh-backhaul luci-app-zmesh
}

# defconfig silently replaces a device it does not know with another one
check_device() {
	grep -qx "CONFIG_TARGET_${target}_DEVICE_$FW_PROFILE=y" "$FW_SRC/.config" ||
		die "$FW_PROFILE is not a device of this source"
	local dep
	for dep in $(expected_packages); do
		grep -Fxq "CONFIG_PACKAGE_$dep=y" "$FW_SRC/.config" || die "$FW_ID needs $dep"
	done
	if grep -Eq '^CONFIG_PACKAGE_kmod-zte-(npu|npu-pon|fnoffload|direct-ge)=[ym]$' "$FW_SRC/.config"; then
		die "$FW_ID selected a retired data path"
	fi
	case "$FW_ID:$FW_PROFILE" in
		g100p-*:zte_g100s-17n3)
			grep -Fxq CONFIG_ZWRT_MOD_G100P_NNP_TEST=y "$FW_SRC/.config" || die "G100P test mode missing" ;;
		g7615av5-*:zte_g7615av5|f7005mv3-*:zte_f7005mv3) ;;
		*) die "unknown NNP profile pair $FW_ID / $FW_PROFILE" ;;
	esac
	if [[ $FW_ID == f7005mv3-lite ]]; then
		grep -Fxq CONFIG_ZTE_F7005MV3_LITE=y "$FW_SRC/.config" || die "F7005MV3 Lite option missing"
		check_lite_packages "$(sed -n 's/^CONFIG_PACKAGE_\(.*\)=y$/\1/p' "$FW_SRC/.config")"
	elif grep -Fxq CONFIG_ZTE_F7005MV3_LITE=y "$FW_SRC/.config"; then
		die "F7005MV3 Lite option on a different profile"
	fi
}

# ---------------------------------------------------------------- shared part

# G7615AV5 Full, and the packages of all other devices as modules
all_devices() {
	sed -i "/^CONFIG_TARGET_${target}_DEVICE_/d" .config
	printf 'CONFIG_TARGET_%s=y\n' MULTI_PROFILE ALL_PROFILES PER_DEVICE_ROOTFS >> .config
}

base_config() {
	load_recipe g7615av5-full
	configure all_devices
	cd "$FW_SRC"
	grep -qx CONFIG_TARGET_ALL_PROFILES=y .config || die "the configuration for all devices was not accepted"
	echo "$(grep -c "^CONFIG_TARGET_DEVICE_${target}_DEVICE_.*=y" .config) devices," \
		"$(grep -cE '^CONFIG_PACKAGE_[^ ]*=[ym]' .config) packages"
	security_check --modules
}

base_tools() {
	load_recipe g7615av5-full
	cd "$FW_SRC"
	(set +o pipefail; yes "" | make prepare -j"$JOBS") || make prepare -j1 V=s < /dev/null
}

base_warm() {
	load_recipe g7615av5-full
	cd "$FW_SRC"
	# A package that fails here is reported by the jobs that need it
	(set +o pipefail; yes "" | make package/compile -j"$JOBS" IGNORE_ERRORS="n m y")
	cat logs/package/error.txt 2>/dev/null || true
}

# ---------------------------------------------------------------- one package

config() {
	load_recipe "$FW_ID"
	configure
	check_device
	security_check --modules
	mkdir -p "$FW_OUT"
	cp "$FW_SRC/.config" "$FW_OUT/$FW_ID.config"
}

build() {
	load_recipe "$FW_ID"
	mkdir -p "${FW_OUT:?}"
	[[ -z $(find "$FW_OUT" -mindepth 1 -print -quit) ]] || die "output directory is not empty"
	log "Building $FW_ID"
	(
		# Apply the same options as in the configuration-only job.
		make() {
			if [[ ${1:-} == defconfig ]]; then
				nnp_defconfig
				check_device
				security_check --modules
			else
				command make "$@"
			fi
		}
		"$recipe"
	)
	check_device
	log "Collecting $FW_ID"
	("$collect")
	local edition=${FW_ID##*-} prefix="zwrt-zte-zx279133-$FW_PROFILE"
	local path="$FW_TOOLKIT/firmware" name=$prefix
	if [[ $edition == lite ]]; then
		path+=/lite
		name+=-lite
	fi
	cd "$FW_SRC"
	local -a images=("$bin"/*-"$FW_PROFILE"-squashfs-sysupgrade.bin)
	local -a manifests=("$bin"/*-"$FW_PROFILE".manifest)
	[[ ${#images[@]} -eq 1 && -s ${images[0]} ]] || die "$FW_ID requires exactly one sysupgrade image"
	[[ ${#manifests[@]} -eq 1 && -s ${manifests[0]} ]] || die "$FW_ID requires exactly one manifest"
	cmp "${images[0]}" "$path/$name-squashfs-sysupgrade.bin"
	cmp "${manifests[0]}" "$path/$name.manifest"
	cp "${images[0]}" "$FW_OUT/$prefix-$edition-squashfs-sysupgrade-nnp.bin"
	cp "${manifests[0]}" "$FW_OUT/$FW_ID.manifest"

	local root
	root=$(echo build_dir/target-*/root-zte)
	grep -qF "DISTRIB_REVISION='$FW_REVISION'" "$root/etc/openwrt_release" ||
		die "$FW_ID: wrong version, $(grep REVISION "$root/etc/openwrt_release")"
	local overlay="$FW_TOOLKIT/files-$edition/etc/uci-defaults" defaults="$root/etc/uci-defaults"
	local role=master other=slave
	case "$FW_ID" in
		f7005mv3-*)
			if [[ $edition == lite || -e $root/etc/zwrt-edition ]]; then
				cmp <(printf '%s\n' "$edition") "$root/etc/zwrt-edition"
			fi ;;
		*)
			if [[ $edition == lite ]]; then role=slave; other=master; fi
			cmp "$overlay/80-zwrt-zmesh-edition" "$defaults/80-zwrt-zmesh-edition"
			cmp "$overlay/98-zwrt-fttr-$role" "$defaults/98-zwrt-fttr-$role"
			[[ ! -e $defaults/98-zwrt-fttr-$other ]] || die "mixed FTTR roles"
			grep -Fxq "uci -q set zmesh.global.edition='$edition'" "$defaults/80-zwrt-zmesh-edition" ||
				die "wrong Mesh edition for $FW_ID" ;;
	esac
	cmp package/utils/fwupdate/files/fwupdate.uc "$root/usr/sbin/fwupdate"
	grep -Fq -- '-squashfs-sysupgrade-nnp.bin' "$root/usr/sbin/fwupdate" || die "NNP updater missing"
	local fw=package/firmware/zte runtime="$root/lib/firmware/nnp" item
	for item in $(expected_packages); do
		grep -q "^$item - " "$FW_OUT/$FW_ID.manifest" || die "$item missing in the final image"
	done
	if grep -Eq '^kmod-zte-(npu|npu-pon|fnoffload|direct-ge) - ' "$FW_OUT/$FW_ID.manifest"; then
		die "retired data path in $FW_ID"
	fi
	cmp "$fw/LICENSE.nnp-firmware" "$runtime/LICENSE.nnp-firmware"
	cmp "$fw/files/nnp/SHA256SUMS" "$runtime/SHA256SUMS"
	(cd "$runtime" && sha256sum -c SHA256SUMS)
	for item in zx279132 zx279133; do
		cmp <(sed -n "s!  $item/!  !p" "$runtime/SHA256SUMS" | LC_ALL=C sort) "$runtime/$item/SHA256SUMS"
		(cd "$runtime/$item" && sha256sum -c SHA256SUMS)
	done
	cp "$fw/LICENSE.nnp-firmware" "$FW_OUT/"
	cp .config "$FW_OUT/$FW_ID.config"
	{
		echo "Package   $FW_ID ($FW_PROFILE)"
		echo "Version   $FW_REVISION"
		echo "Kernel    $(sed -n 's/^kernel - //p' "$FW_OUT/$FW_ID.manifest")"
		echo "Source    $(git rev-parse HEAD)"
		[ -z "${FW_TOOLKIT:-}" ] || [ ! -d "$FW_TOOLKIT/.git" ] || echo "Recipe    $(git -C "$FW_TOOLKIT" rev-parse HEAD)"
		[ ! -d package/luci-theme-winbox ] || echo "WinBox    $(git -C "$FW_WINBOX" rev-parse HEAD)"
		[ ! -d /tmp/lede_luci_ovpn ] || echo "OpenVPN   coolsnowwolf/luci $(git -C /tmp/lede_luci_ovpn rev-parse HEAD)"
		for f in feeds/*/.git; do f=${f%/.git}; echo "Feed      ${f#feeds/} $(git -C "$f" rev-parse HEAD)"; done
		[ ! -s tmp/security-check.txt ] || echo "Security  $(head -n1 tmp/security-check.txt)"
		echo "NNP test image. No automatic release or device acceptance."
	} > "$FW_OUT/$FW_ID.build-info.txt"
	(cd "$FW_OUT" && sha256sum -- * > SHA256SUMS)
	ls -l "$FW_OUT"
}

case ${1:-} in
setup | revision | config | build) "$1" ;;
base-config | base-tools | base-warm) "${1/-/_}" ;;
*) sed -n '2,/^set /{/^set /d;p}' "$0"; exit 2 ;;
esac
