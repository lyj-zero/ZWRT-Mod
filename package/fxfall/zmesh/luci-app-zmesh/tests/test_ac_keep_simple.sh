#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# The first AC profile (save_ac_profile) on a unit with the simple settings:
# its running networks become profiles too, the main Wi-Fi stays as it is.
#
#   UCODE=/path/to/ucode sh tests/test_ac_keep_simple.sh
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
UCODE="${UCODE:-ucode}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/etc"
printf '#!/bin/sh\necho "{}"\n' > "$T/zmesh-ctl"
printf '#!/bin/sh\nexec "%s" "%s" --uci-dir "%s" "$@"\n' "$UCODE" \
	"$HERE/../../zmesh/files/zmesh-compile-cfg.uc" "$T/etc" > "$T/compile"
chmod +x "$T/zmesh-ctl" "$T/compile"
cat > "$T/etc/zmesh" <<'EOC'
config zmesh 'global'
	option enabled '1'
	option role 'controller'
	option ssid 'Home'
	option passphrase 'home-pass-1'
	option encryption 'sae-mixed'
	option smart_connect '0'
	option ssid_5g 'Home-5G'
	option guest_enabled '1'
	option guest_ssid 'Visitors'
	option guest_key 'visitor-key'
	option acl_mode 'deny'
	list acl_mac '02:00:00:00:00:05'

config ap_group 'default'
	option name 'Default Campus Group'

config ac_guard 'security'
	option acl_mode 'disabled'
EOC
sed -e "s|^import { connect } from 'ubus';|const connect = () => null;|" \
    -e "s|^const CTL_BIN = .*|const CTL_BIN = '$T/zmesh-ctl';|" \
    -e "s|/usr/libexec/zmesh/zmesh-compile-cfg --stdout|$T/compile --stdout|" \
    -e "s|\([^_a-z]\)cursor()|\1cursor('$T/etc')|g" \
    "$HERE/../root/usr/share/rpcd/ucode/luci.zmesh" > "$T/luci.zmesh"
cat > "$T/t.uc" <<'EOC'
import { cursor } from 'uci';
const m = loadfile(ARGV[0])()['luci.zmesh'];
let bad = 0;
function check(ok, what) { print(ok ? 'ok    ' : 'FAIL  ', what, '\n'); if (!ok) bad++; }

const o = m.get_ac_overview.call({ args: {} });
check(o.guard.acl_mode == 'deny' && length(o.guard.acl_macs) == 1, 'the MAC list of the simple settings is the one shown');

const r = m.save_ac_profile.call({ args: { payload: {
	id: 'office', ssid: 'Office', passphrase: 'office-pass-1', encryption: 'psk2', vlan_id: 10, bands: '5g' } } });
check(r.ok, 'the first profile is saved');
const u = cursor(ARGV[1]);
u.load('zmesh');
const ids = [];
u.foreach('zmesh', 'wlan_profile', (s) => { push(ids, s['.name']); });
check(join(' ', sort(ids)) == 'corp_5g corp_main office', `profiles: ${join(' ', ids)}, no guest one without a VLAN`);
check(u.get('zmesh', 'corp_main', 'ssid') == 'Home' && u.get('zmesh', 'corp_main', 'passphrase') == 'home-pass-1' &&
      u.get('zmesh', 'corp_main', 'bands') == '2g', '2.4G name and key kept');
check(u.get('zmesh', 'corp_5g', 'ssid') == 'Home-5G' && u.get('zmesh', 'corp_5g', 'encryption') == 'sae-mixed', '5G name kept');
check(u.get('zmesh', 'global', 'ssid') == 'Home', 'quick setup keeps its name');
check(join(' ', u.get('zmesh', 'default', 'profiles')) == 'corp_main corp_5g office', 'all in the default group');

const r2 = m.save_ac_profile.call({ args: { payload: {
	id: 'shop', ssid: 'Shop', passphrase: 'shop-pass-1', encryption: 'psk2', vlan_id: 20, bands: '5g' } } });
u.unload('zmesh');
u.load('zmesh');
let n = 0;
u.foreach('zmesh', 'wlan_profile', () => { n++; });
check(r2.ok && n == 4, 'a later profile adds only itself');
exit(bad ? 1 : 0);
EOC
ZMESH_DRY_RUN=1 "$UCODE" "$T/t.uc" "$T/luci.zmesh" "$T/etc"
