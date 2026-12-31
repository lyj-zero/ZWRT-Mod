#!/bin/sh
# Run with ucode and its fs, uci and math modules. Checks which release and image
# fwupdate finds, without a network: curl is a stub that serves made-up releases.
#
#   releases.sh [directory with <repository name>.json and commits]   other data
set -eu
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state" "$T/sysinfo" "$T/rom" "$T/config" "$T/data"

cat > "$T/bin/curl" <<EOF
#!/bin/sh
while [ \$# -gt 0 ]; do
	case "\$1" in -o) out=\$2; shift ;; http*) url=\$1 ;; esac
	shift
done
echo "\$url" >> "$T/urls"
case "\$url" in
*/commits\?*)
	t=\$(sed -n "s/^\${url##*sha=} //p" "$T/data/commits")
	[ -n "\$t" ] || exit 22
	printf '[{"commit":{"committer":{"date":"%s"}}}]' "\$t" > "\$out" ;;
*) f=\${url%/releases*}; cp "$T/data/\${f##*/}.json" "\$out" ;;
esac
EOF
chmod +x "$T/bin/curl"
export PATH="$T/bin:$PATH"

sed -e "s#'/tmp/fwupdate'#'$T/state'#" -e "s#/tmp/sysinfo/#$T/sysinfo/#" \
	-e "s#'/rom/etc/zwrt-edition'#'$T/rom/zwrt-edition'#" \
	-e "s#'/rom/etc/uci-defaults/'#'$T/rom/'#" -e "s#uci.cursor()#uci.cursor('$T/config')#" \
	-e "s#'/etc/openwrt_release'#'$T/openwrt_release'#" -e "s#'/usr/lib/os-release'#'$T/os-release'#" \
	"$here/../files/fwupdate.uc" > "$T/fwupdate.uc"

cat > "$T/show.uc" <<'EOF'
let s = json(require('fs').stdin.read('all'));
let i = s.release?.image;
print(join(' ', [ s.update, i?.parsed?.revision ?? '-', i?.name ?? '-' ]),
	s.error ? ' error' : '', s.only_tests ? ' tests' : '', '\n');
EOF

# device <board> <model> [edition of the image]
device() {
	echo "$1" > "$T/sysinfo/board_name"
	echo "$2" > "$T/sysinfo/model"
	rm -f "$T"/rom/* "$T"/state/*
	[ -z "${3:-}" ] || echo "uci -q set zmesh.global.edition='$3'" > "$T/rom/80-zwrt-zmesh-edition"
}
# running <revision> <commit time, seconds>
running() {
	echo "DISTRIB_REVISION='$1'" > "$T/openwrt_release"
	echo "OPENWRT_BUILD_DATE=\"$2\"" > "$T/os-release"
}
# config [option value]...
config() {
	rm -f "$T"/state/*
	echo "config fwupdate 'main'" > "$T/config/fwupdate"
	while [ $# -gt 0 ]; do printf "\toption %s '%s'\n" "$1" "$2" >> "$T/config/fwupdate"; shift 2; done
}
check() { ucode "$T/fwupdate.uc" check | ucode "$T/show.uc"; }
fail=0
expect() {
	got=$(check)
	[ "$got" = "$1" ] || { echo "FAIL: $got"; echo "want: $1"; fail=1; }
}

if [ $# -gt 0 ]; then
	cp "$1"/* "$T/data/"
	. "$1/cases"
	exit $fail
fi

rel() { # <tag> <prerelease> <published> <asset>...
	printf '{"tag_name":"%s","prerelease":%s,"published_at":"%s","assets":[' "$1" "$2" "$3"
	shift 3; c=
	for a; do printf '%s{"name":"%s","size":1,"browser_download_url":"https://x/%s"}' "$c" "$a" "$a"; c=,; done
	printf ']}'
}
av5() { # <tag> <prerelease> <published>
	rel "$1" "$2" "$3" bootweb-g7615av5.uImage SHA256SUMS.txt "zwrt-g7615av5-full-$1.manifest" \
		"zwrt-g7615av5-transit-initramfs-$1.itb" "zwrt-g7615av5-full-squashfs-sysupgrade-$1.bin" \
		"zwrt-g7615av5-lite-squashfs-sysupgrade-$1.bin"
}
N=v2026.01.03-cccccccccc O=v2026.01.02-aaaaaaaaaa
echo "[$(av5 v2026.01.04-dddddddddd true 2026-01-04T10:00:00Z),$(av5 $O false 2026-01-02T10:00:00Z),$(av5 $N false 2026-01-03T10:00:00Z)]" \
	> "$T/data/ZWRT-G7615AV5.json"
echo 'cccccccccc 2026-01-03T02:00:00Z' > "$T/data/commits"
t() { date -u -d "$1" +%s; }
img() { echo "$1 zwrt-g7615av5-$2-squashfs-sysupgrade-$1.bin"; }

device zte,g7615av5 'ZTE ZXHN G7615AV5' full; config
running r1+1-aaaaaaaaaa "$(t '2026-01-02 02:00:00')"
expect "available $(img $N full)"
config ignore $N
expect "ignored $(img $N full)"
config repo vhu231/ZWRT-G7615AV5 device_match g7615av5
expect "available $(img $N full)"
config prerelease 1 # its commit is not known: not offered
expect "unknown $(img v2026.01.04-dddddddddd full) error"
config
running r1+1-cccccccccc "$(t '2026-01-03 02:00:00')"
expect "current $(img $N full)"
# Committed after the release, but before it was published
running r1+1-bbbbbbbbbb "$(t '2026-01-03 05:00:00')"
expect "newer $(img $N full)"
device zte,g7615av5 'ZTE ZXHN G7615AV5' lite
running r1+1-aaaaaaaaaa "$(t '2026-01-02 02:00:00')"
expect "available $(img $N lite)"
: > "$T/data/commits"; rm -f "$T"/state/*
expect "unknown $(img $N lite) error"

# Images without a version in their name; the tag has the time (UTC+8)
P=zwrt-zte-zx279133-zte
echo "[$(rel v2026.01.03-1000-cccccccccc-ci2 false 2026-01-03T04:00:00Z $P-g7615av5-lite-squashfs-sysupgrade.bin \
	$P-g7615av5-squashfs-sysupgrade.bin $P-g1615-cmcc-initramfs.itb $P-g1615-cmcc-squashfs-sysupgrade.bin \
	$P-zxslc-sr1010-max-squashfs-sysupgrade.bin $P-zxslc-sr1010-squashfs-sysupgrade.bin)]" > "$T/data/ZWRT-Mod.json"
device zte,g1615-cmcc 'ZTE ZXHN G1615 CMCC'
expect "unchecked - - tests"
config prerelease 1
expect "available v2026.01.03-1000-cccccccccc-ci2 $P-g1615-cmcc-squashfs-sysupgrade.bin"
# GitHub Actions: the hash is the one of the OpenWrt base
running r1+2-eeeeeeeeee "$(t '2026-01-03 02:00:31')"
expect "current v2026.01.03-1000-cccccccccc-ci2 $P-g1615-cmcc-squashfs-sysupgrade.bin"
device zte,zx279133-sr1010 'ZTE ZXSLC SR1010'
expect "current v2026.01.03-1000-cccccccccc-ci2 $P-zxslc-sr1010-squashfs-sysupgrade.bin"
config prerelease 1 repo vhu231/ZWRT-Mod
device zte,g7615av5 'ZTE ZXHN G7615AV5' lite
expect "current v2026.01.03-1000-cccccccccc-ci2 $P-g7615av5-lite-squashfs-sysupgrade.bin"

# One release can contain both G100 and G100S, and both F7615TV3 layouts.
# The manual filter is a substring, so include the token after the model
# when a shorter name is a prefix of another one.
mixed=v2026.01.03-1000-cccccccccc-ci3
g100=zwrt-zte-zx279132-zte_g100-squashfs-sysupgrade.bin
g100s=${P}_g100s-17n3-squashfs-sysupgrade.bin
two=${P}_f7615tv3-squashfs-sysupgrade.bin
four=${P}_f7615tv3-4m-squashfs-sysupgrade.bin
check_variant() {
	device "zte,$1" "$2" full
	config prerelease 1 repo vhu231/ZWRT-Mod
	expect "current $mixed $3"
	config prerelease 1 repo vhu231/ZWRT-Mod device_match "zte_$1-squashfs"
	expect "current $mixed $3"
}
running r1+2-eeeeeeeeee "$(t '2026-01-03 02:00:31')"
for order in "$g100 $g100s $two $four" "$four $two $g100s $g100"; do
	echo "[$(rel "$mixed" true 2026-01-03T04:00:00Z $order)]" > "$T/data/ZWRT-Mod.json"
	check_variant g100 'ZTE ZXHN G100' "$g100"
	check_variant g100s-17n3 'ZTE ZXEN G100S/G100P-17N3 (512M)' "$g100s"
	check_variant f7615tv3 'ZTE ZXHN F7615TV3' "$two"
	check_variant f7615tv3-4m 'ZTE ZXHN F7615TV3 (4M layout)' "$four"
done
echo "[$(rel "$mixed" true 2026-01-03T04:00:00Z "$g100s" "$four")]" > "$T/data/ZWRT-Mod.json"
config prerelease 1 repo vhu231/ZWRT-Mod
device zte,g100 'ZTE ZXHN G100'
expect "unchecked - -"
device zte,f7615tv3 'ZTE ZXHN F7615TV3'
expect "unchecked - -"

# F7005MV3 has no Mesh package. Use the immutable edition in the image,
# even after restoring an unrelated zmesh configuration.
F=zwrt-f7005mv3
echo "[$(rel $N false 2026-01-03T10:00:00Z $F-full-squashfs-sysupgrade-$N.bin $F-lite-squashfs-sysupgrade-$N.bin)]" > "$T/data/ZWRT-F7005MV3.json"
echo 'cccccccccc 2026-01-03T02:00:00Z' > "$T/data/commits"
device zte,f7005mv3 'ZTE ZXHN F7005MV3'; config
running r1+1-aaaaaaaaaa "$(t '2026-01-02 02:00:00')"
expect "available $N $F-full-squashfs-sysupgrade-$N.bin"
echo lite > "$T/rom/zwrt-edition"; config
expect "available $N $F-lite-squashfs-sysupgrade-$N.bin"
printf "config zmesh 'global'\n\toption edition 'lite'\n" > "$T/config/zmesh"
rm "$T/rom/zwrt-edition"; config
expect "available $N $F-full-squashfs-sysupgrade-$N.bin"
rm "$T/config/zmesh"
echo "[$(rel $N false 2026-01-03T10:00:00Z ${P}_f7005mv3-squashfs-sysupgrade.bin ${P}_f7005mv3-lite-squashfs-sysupgrade.bin)]" > "$T/data/ZWRT-Mod.json"
echo lite > "$T/rom/zwrt-edition"; config repo vhu231/ZWRT-Mod
expect "available $N ${P}_f7005mv3-lite-squashfs-sysupgrade.bin"
echo full > "$T/rom/zwrt-edition"; config repo vhu231/ZWRT-Mod
expect "available $N ${P}_f7005mv3-squashfs-sysupgrade.bin"

# On boards with Full and Lite editions a model keyword cannot change the
# edition, even in repositories that put an r-number in the image name.
R=${P}_f7005mv3
echo "[$(rel v1.4.0 false 2026-01-02T00:00:00Z $R-r100+9-abcdef0123.bin $R-full-r100+9-abcdef0123.bin $R-lite-r100+9-abcdef0123.bin)]" > "$T/data/other.json"
echo lite > "$T/rom/zwrt-edition"
running r100+7-aaaaaaaaaa "$(t '2026-02-01')"
config repo someone/other
expect "available r100+9-abcdef0123 $R-lite-r100+9-abcdef0123.bin"
config repo someone/other device_match f7005mv3
expect "available r100+9-abcdef0123 $R-lite-r100+9-abcdef0123.bin"
echo "[$(rel v1.4.0 false 2026-01-02T00:00:00Z $R-lite-r100+9-abcdef0123.bin $R-full-r100+9-abcdef0123.bin)]" > "$T/data/other.json"
echo full > "$T/rom/zwrt-edition"
config repo someone/other device_match f7005mv3
expect "available r100+9-abcdef0123 $R-full-r100+9-abcdef0123.bin"

# Another repository with revisions in the image names
S=zwrt-zte-zx279133-skyworth_sk-d840n
echo "[$(rel v1.2.0 false 2026-01-01T00:00:00Z $S-r100+5-ffffffffff.bin),$(rel v1.3.0 false 2026-01-02T00:00:00Z $S-r100+7-abcdef0123.bin)]" \
	> "$T/data/other.json"
device skyworth,sk-d840n 'Skyworth SK-D840N'; config repo someone/other
running r100+6-aaaaaaaaaa "$(t '2026-02-01')"
expect "available r100+7-abcdef0123 $S-r100+7-abcdef0123.bin"
running r100+7-abcdef0123 "$(t '2026-02-01')"
expect "current r100+7-abcdef0123 $S-r100+7-abcdef0123.bin"
running r100+8-aaaaaaaaaa "$(t '2025-02-01')"
expect "newer r100+7-abcdef0123 $S-r100+7-abcdef0123.bin"
R=zwrt-zte-zx279133-zte_g7615av5
echo "[$(rel v1.4.0 false 2026-01-02T00:00:00Z $R-lite-r100+9-abcdef0123.bin $R-r100+9-abcdef0123.bin)]" > "$T/data/other.json"
device zte,g7615av5 'ZTE ZXHN G7615AV5' full; config repo someone/other
expect "available r100+9-abcdef0123 $R-r100+9-abcdef0123.bin"
device zte,g7615av5 'ZTE ZXHN G7615AV5' lite
expect "available r100+9-abcdef0123 $R-lite-r100+9-abcdef0123.bin"

[ $fail = 0 ] && echo 'PASS firmware releases'
exit $fail
