#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Requires OpenWrt uci and busybox. Uses a private UCI tree and fake MTD metadata.
set -eu
top=$(cd "$(dirname "$0")/../../../.." && pwd)
files="$top/package/boot/uboot-tools/uboot-envtools/files"
T=$(mktemp -d)
export T
trap 'rm -rf "$T"' EXIT
export REAL_UCI="$(command -v uci)"
test -x "$REAL_UCI"
unset IPKG_INSTROOT CONFIG_APPEND LOAD_STATE UCI_CONFIG_DIR
mkdir -p "$T/lib/config" "$T/etc/config" "$T/bin" "$T/save" \
	"$T/sys/class/mtd/mtd3" "$T/sys/class/mtd/mtd8"
cfg=$T/etc/config/ubootenv
map=$T/etc/fw_env.config

# Keep the real config reader, board_name, MTD lookup and first-boot helpers.
sed 's|/etc/|$T/etc/|g; s|/lib/|$T/lib/|g; s|/sys/class/mtd/|$T/sys/class/mtd/|g' \
	"${1:-$files/zte}" > "$T/defaults"
sed 's|/tmp/sysinfo/board_name|$T/board|g; s|/proc/mtd|$T/mtd|g; s|/lib/config/uci.sh|$T/lib/config/uci.sh|g' \
	"$top/package/base-files/files/lib/functions.sh" > "$T/lib/functions.sh"
sed 's|/sbin/uci|uci|g' "$top/package/system/uci/files/lib/config/uci.sh" > "$T/lib/config/uci.sh"
sed 's|/etc/fw_|$T/etc/fw_|g' "$files/uboot-envtools.sh" > "$T/lib/uboot-envtools.sh"
cat > "$T/bin/uci" <<'EOF'
#!/bin/sh
test ! -f "$T/fail-load" || exit 1
exec "$REAL_UCI" -c "$T/etc/config" -t "$T/save" "$@"
EOF
chmod +x "$T/bin/uci"
export PATH="$T/bin:$PATH"
run() { busybox ash -c '( . "$T/defaults" )'; }
skip() {
	run
	test ! -e "$map" || { echo "unexpected generated map: $1" >&2; exit 1; }
}

echo zte,g100s-17n3 > "$T/board"
printf 'mtd3: 00080000 00040000 "u-boot-env"\nmtd8: 1d000000 00040000 "ubi"\n' > "$T/mtd"
e="$T/sys/class/mtd/mtd3"
u="$T/sys/class/mtd/mtd8"
echo 3145728 > "$e/offset"
echo 524288 > "$e/size"
echo 262144 > "$e/erasesize"
echo 0x0 > "$e/flags"
echo 46137344 > "$u/offset"
echo 486539264 > "$u/size"

touch "$T/fail-load"
if run; then echo 'failed first install was not retried' >&2; exit 1; fi
test ! -e "$cfg" && test ! -e "$map" || {
	echo 'failed first install left an empty config or map' >&2
	exit 1
}
rm "$T/fail-load"
run
echo '/dev/mtd3 0x0 0x20000 0x40000 2' > "$T/expected"
cmp "$T/expected" "$map"
cp "$cfg" "$T/saved"
rm "$map"
run
test -s "$map" || { echo "missing map after restoring UCI" >&2; exit 1; }
run
cmp "$T/expected" "$map"
cmp "$T/saved" "$cfg"

rm "$map"
touch "$T/fail-load"
if run; then echo 'failed config read was not retried' >&2; exit 1; fi
rm "$T/fail-load"
test ! -e "$map"
# A write failure after open must not leave an empty map on the next boot.
if (trap '' XFSZ; ulimit -f 0; run) 2>/dev/null; then
	echo 'unexpected success with a zero file size limit' >&2
	exit 1
fi
test ! -e "$map"
test -z "$(find "$T/etc" -name '.fw_env.*')"
run
cmp "$T/expected" "$map"
: > "$map"
run
test ! -s "$map"
echo 'manual map' > "$map"
run
test "$(cat "$map")" = 'manual map'
rm "$map"
ln -s "$T/missing" "$map"
skip symlink
test -L "$map"
rm "$map"

for board in zte,zx279133-sr7420 zte,g7615av5 zte,g100s-17n3-migrate; do
	echo "$board" > "$T/board"
	skip "$board"
done
echo zte,g100s-17n3 > "$T/board"
for field in "$e/flags" "$e/offset" "$e/size" "$e/erasesize" "$u/offset" "$u/size"; do
	old=$(cat "$field")
	echo 0x400 > "$field"
	skip "$field"
	echo "$old" > "$field"
done
cp "$T/mtd" "$T/mtd-ok"
echo 'mtd7: 00080000 00040000 "u-boot-env"' >> "$T/mtd"
skip duplicate
: > "$T/mtd"
skip missing
cp "$T/mtd-ok" "$T/mtd"

for key in dev offset envsize secsize numsec; do
	cp "$T/saved" "$cfg"
	uci set "ubootenv.@ubootenv[0].$key=invalid"
	uci commit ubootenv
	skip "$key"
done
cat "$T/saved" "$T/saved" > "$cfg"
skip duplicate-section
: > "$cfg"
skip empty
test -f "$cfg" && test ! -s "$cfg" || exit 1
rm "$cfg"
ln -s "$T/saved" "$cfg"
skip symlink-config
test -L "$cfg"
echo 'G100 env map: first-install retry, two upgrade passes, custom maps, symlinks, boards, geometry and UCI checks passed'
