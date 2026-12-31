# SPDX-License-Identifier: GPL-2.0-only
"""Exercise WED station updates, FDB ownership and NNP gates during roaming."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path, help='path to package/kernel/nnp/src')
src = parser.parse_args().source.resolve()
wed = src.parents[1] / 'zte-nnp-wed' / 'src'
abi = (src / 'nnp_abi.h').read_text(encoding='utf8')
api = (src / 'nnp_ext_api.h').read_text(encoding='utf8')
wifi = (src / 'nnp_wifi_accel.c').read_text(encoding='utf8')
core = (wed / 'zte_nnp_woe_core.h').read_text(encoding='utf8')
flow = (wed / 'zte_nnp_wed_flow.c').read_text(encoding='utf8')
ops = (wed / 'zte_nnp_wed_ops.c').read_text(encoding='utf8')


def section(text, start, stop='\n}'):
    pos = text.index(start)
    return text[pos:text.index(stop, pos) + len(stop)] + '\n'


def defines(text, start):
    return section(text, '#define ' + start, '\n\n')


harness = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <netinet/in.h>
typedef uint8_t u8;
typedef int8_t s8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int64_t s64;
typedef int spinlock_t;
#define BIT(n) (1U << (n))
#define ARRAY_SIZE(a) (sizeof(a)/sizeof((a)[0]))
#define ETH_ALEN 6
#define is_valid_ether_addr(a) (!((a)[0] & 1) && memcmp((a), (u8[6]){0}, 6))
#define ether_addr_equal(a,b) (memcmp((a), (b), ETH_ALEN) == 0)
#define ether_addr_copy(a,b) memcpy((a), (b), ETH_ALEN)
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x,y) ((x) = (y))
#define smp_wmb() ((void)0)
#define mutex_lock(p) assert((*(p))++ == 0)
#define mutex_unlock(p) assert(--(*(p)) == 0)
#define spin_lock_bh(p) mutex_lock(p)
#define spin_unlock_bh(p) mutex_unlock(p)
static int rcu_depth;
#define rcu_read_lock() (++rcu_depth)
#define rcu_read_unlock() assert(--rcu_depth >= 0)
#define atomic64_inc(p) (++*(p))
#define atomic64_add(v,p) (*(p) += (v))
'''
harness += defines(api, 'NNP_WIFI_VPORT_BAND0')
harness += defines(api, 'NNP_WIFI_FB_PS')
harness += section(api, 'struct nnp_wifi_sta_cfg {', '\n};')
harness += section(api, 'struct nnp_wifi_mlo_links {', '\n};')
harness += defines(wifi, 'NNP_WIFI_MAX_PEERS')
for define in ('NNP_FLOW_W0_SW_VALID', 'NNP_ZCAM_W0_HIT_SAFE_MASK', 'NNP_SDT12_WOE_STA_SDT_NO'):
    harness += section(abi, '#define ' + define, '\n')
for word in ('key', 'val'):
    harness += section(abi, 'struct nnp_sdt12_woe_sta_' + word + ' {', '\n};')
harness += section(wifi, 'struct nnp_wifi_peer_entry {', '\n};')
harness += section(wifi, 'struct nnp_wifi_ba_slot {', '\n};')
harness += r'''
struct nnp_wifi_accel_state {
    struct nnp_wifi_peer_entry peers[NNP_WIFI_MAX_PEERS];
    struct nnp_wifi_ba_slot ba_slots[NNP_WIFI_MAX_HW_BAIDS];
    bool hw_datapath_active;
    u16 wcid_to_peer[NNP_WIFI_MAX_WCID];
    u8 wcid_ba_tx_mask[NNP_WIFI_MAX_WCID];
    int peer_lock;
    u64 gate_ctrl_udp_cnt, gate_eagain_cnt, gate_eopnotsupp_cnt;
    u64 ps_demote_events, ps_demote_flows;
};
struct nnp_driver { bool fw_loaded, is_probe_mode; };
static struct nnp_driver driver = { .fw_loaded = true };
struct nnp_kmod_priv {
    struct { int is_zx279132, datapath_lock; } base;
    int l2_br_ifindex;
    struct nnp_wifi_accel_state *wifi_accel;
    struct nnp_driver *v2_drv;
};
static int g_wifi_bind_lock, syncs, resyncs;
static struct nnp_wifi_accel_state table;
static struct nnp_kmod_priv device = { .wifi_accel = &table, .v2_drv = &driver }, *g_active_vpriv = &device;
static void sync_hw(int *counter)
{
    assert(!g_wifi_bind_lock && !device.base.datapath_lock && !table.peer_lock);
    ++*counter;
}
#define nf_flow_table_hw_sync_stats(net) sync_hw(&syncs)
#define nf_flow_table_hw_resync(net) sync_hw(&resyncs)
#define nnp_flow_offload_demote_wifi_peer_locked(...) 2U
#define nnp_wifi_flush_peer_flows_locked(...) ((void)0)
#define nnp_wifi_write_sdt17_row_locked(...) 0
#define nnp_wifi_write_sdt18_row_locked(...) 0
#define nnp_wifi_ensure_rx_sdts_bound_locked(...) ((void)0)
#define nnp_wifi_enable_sdt0_features_locked(...) ((void)0)
#define put_unaligned_le16(n,p) (*(p) = (n))
#define put_unaligned_le32(n,p) (*(p) = (n))
static bool bound = true;
#define nnp_wifi_sdt_is_bound(d,t) bound
#define nnp_zcam_pack_key_rw(k,n,v,b) (memcpy(b,k,n), 0)
#define nnp_zcam5120_upsert(...) model_upsert()
static unsigned writes, evictions;
static int write_error, eviction_error, fttr_error;
static u8 learned[6];
static u16 learned_vid, port_pvid, fdb_vid;
static bool filtering;
static bool wired, fttr_bound;
static int model_upsert(void)
{
    assert(device.base.datapath_lock && !table.peer_lock && !rcu_depth);
    ++writes;
    return write_error;
}
static int nnp_wifi_fdb_takeover_locked(struct nnp_kmod_priv *v, const u8 *mac, u16 vid)
{
    assert(v == &device && v->base.datapath_lock && !table.peer_lock && !rcu_depth);
    ++evictions;
    if (vid != learned_vid || !ether_addr_equal(mac, learned))
        return 0;
    if (wired && eviction_error)
        return eviction_error;
    wired = false;
    if (fttr_bound && fttr_error)
        return fttr_error;
    fttr_bound = false;
    return 0;
}
#define nnp_wifi_sync_sdt4_nhs_for_peer_locked(...) ((void)0)
#define nnp_wifi_sync_l2_bridge_vports_locked(...) ((void)0)
#define nnp_wifi_bind_vap_locked(...) ((void)0)
#define nnp_wifi_lookup_vap_ifindex_rcu(...) 0
#define nnp_woe_pack_mlo_ext32(...) 0U
#define nnp_drv_plcr_meter_set(...) 0
#define nnp_zcam5120_delete(...) 0

enum { VAP = 100, NETREG_REGISTERED = 1 };
struct net_device { int reg_state, ifindex; struct net_device *master; };
static struct net_device bridge, wifi, old_ap, fttr, *learned_on;
#define dev_get_by_index_rcu(net,id) (assert(rcu_depth), (id) == wifi.ifindex ? &wifi : NULL)
#define netif_is_bridge_port(dev) ((dev)->master != NULL)
#define netif_is_bridge_master(dev) ((dev) == &bridge)
#define netdev_master_upper_dev_get_rcu(dev) ((dev)->master)
#define is_vlan_dev(dev) false
#define vlan_dev_vlan_id(dev) 0U
#define br_vlan_enabled(dev) filtering
#define br_vlan_get_pvid_rcu(dev,pvid) (*(pvid) = port_pvid, 0)
static int br_fdb_refresh_port_rcu(struct net_device *dev, const u8 *mac, u16 vid)
{
    assert(rcu_depth && ether_addr_equal(mac, learned));
    assert(vid == (learned_vid ? learned_vid : port_pvid));
    if (!learned_on || vid != fdb_vid)
        return -ENOENT;
    return dev == learned_on ? 0 : -EXDEV;
}
#define br_fdb_refresh_same_port_rcu(br,dev,mac,vid) br_fdb_refresh_port_rcu(dev, mac, vid)
'''
if 'static bool nnp_wifi_peer_owns_fdb_locked(' in wifi:
    harness += section(wifi, 'static bool nnp_wifi_peer_owns_fdb_locked(')
for name in ('static int nnp_wifi_upsert_sdt12_peer_locked(',
             'int nnp_wifi_tx_ba_set(',
             'static void nnp_wifi_unbind_peer_wcids(',
             'static void nnp_wifi_teardown_peer_locked(',
             'static bool nnp_wifi_peer_matches_cfg_mac(',
             'static bool nnp_wifi_peer_owns_wcid(',
             'int nnp_wifi_sta_upsert(',
             'void nnp_wifi_accel_on_fw_reload(',
             'int nnp_wifi_l2_fdb_touch(',
             'int nnp_wifi_sta_mlo_update(',
             'static inline bool nnp_wifi_is_ctrl_udp_port(',
             'int nnp_wifi_check_flow_gate(',
             'void nnp_wifi_sta_set_fallback('):
    harness += section(wifi, name)

harness += defines(core, 'ZTE_WED_STA_FLAG_PS')
harness += section(core, 'struct zte_wed_sta_meta_msg {', '\n};')
harness += section(flow, 'struct zte_flow_sta {', 'static struct zte_flow_ctx g_flow;')
harness += r'''
struct mtk_wed_device;
struct mtk_wed_sta_info {
    u16 wcid;
    u8 bss_idx, band_idx, is_mlo, authorize, remove;
    u8 addr[ETH_ALEN], mld_addr[ETH_ALEN];
    u16 valid_links, link_wcids[NNP_WIFI_MAX_MLO_LINKS];
};
struct zte_nnp_woe_band_ctx { u8 attached, chip_gen, rx_offload_en; };
struct fake_ops {
    int (*sta_upsert)(const struct nnp_wifi_sta_cfg *);
    int (*register_vport)(u8, u8, struct net_device *, u8, void *);
};
struct zte_nnp_woe_dev {
    struct fake_ops *nnp_ops;
    u8 max_bands;
    struct zte_nnp_woe_band_ctx bands[NNP_WIFI_MAX_BANDS];
};
static struct fake_ops fake = { .sta_upsert = nnp_wifi_sta_upsert };
static struct zte_nnp_woe_dev provider = { .nnp_ops = &fake, .max_bands = NNP_WIFI_MAX_BANDS };
static struct zte_flow_sta sta[NNP_WIFI_MAX_WCID];
#define zte_nnp_woe_get_singleton() (&provider)
#define zte_wed_map_phy_to_woe_band(w,b) (b)
#define dev_get_by_index(n,id) NULL
#define dev_put(dev) ((void)0)
#define zte_wed_eval_sta_bridge(...) ((void)0)
#define dev_warn_ratelimited(...) ((void)0)
'''
for name in ('void zte_nnp_wed_flow_sta_meta(',
             'bool zte_nnp_wed_flow_get_sta_meta(',
             'void zte_nnp_wed_flow_set_sta_effective(',
             'bool zte_nnp_wed_flow_sta_event(',
             'int zte_nnp_wed_flow_fdb_touch(',
             'void zte_nnp_wed_flow_sta_sync_failed('):
    harness += section(flow, name)
harness += section(ops, 'static int zte_nnp_wed_sta_update(')

harness += r'''
enum { OLD = 27, NEW = 51 };
static const u8 phone[6] = { 2, 0, 0, 0, 0, 1 };
static const u8 other[6] = { 2, 0, 0, 0, 0, 2 };

static void reset(void)
{
    assert(!g_wifi_bind_lock && !device.base.datapath_lock && !table.peer_lock && !g_flow.lock);
    assert(!rcu_depth);
    memset(&table, 0, sizeof(table));
    for (unsigned i = 0; i < NNP_WIFI_MAX_WCID; i++)
        table.wcid_to_peer[i] = NNP_WIFI_PEER_NONE;
    memset(sta, 0, sizeof(sta));
    g_flow = (struct zte_flow_ctx){ .sta = sta, .w = &provider };
    provider.bands[0].attached = provider.bands[1].attached = 1;
    syncs = resyncs = 0;
    writes = evictions = learned_vid = 0;
    bridge = (struct net_device){ .reg_state = NETREG_REGISTERED, .ifindex = 7 };
    device.l2_br_ifindex = bridge.ifindex;
    wifi = (struct net_device){ NETREG_REGISTERED, VAP, &bridge };
    old_ap = (struct net_device){ NETREG_REGISTERED, VAP + 1, &bridge };
    filtering = false;
    port_pvid = fdb_vid = 0;
    wired = fttr_bound = false;
    learned_on = &wifi;
    write_error = eviction_error = fttr_error = 0;
}

static void event(const u8 *mac, u16 id, bool authorize, bool remove, bool mlo)
{
    unsigned band = id == OLD ? 0 : 1;
    struct mtk_wed_sta_info info = {
        .wcid = id, .authorize = authorize, .remove = remove,
        .band_idx = band, .is_mlo = mlo, .valid_links = mlo ? 3U : BIT(band),
    };
    ether_addr_copy(info.addr, mac);
    ether_addr_copy(info.mld_addr, mac);
    info.link_wcids[band] = id;
    if (mlo) info.link_wcids[!band] = id == OLD ? NEW : OLD;
    if (!remove) {
        struct zte_wed_sta_meta_msg meta = {
            .wcid = id, .band_idx = band, .vap_ifindex = 100 + (int)band,
        };
        zte_nnp_wed_flow_sta_meta(&meta);
    }
    assert(!zte_nnp_wed_sta_update(NULL, &info));
    if (!remove) {
        /* mt7996 sends this after sta_update even for a legacy STA. */
        struct nnp_wifi_mlo_links links = {
            .pri_wcid12 = id, .pri_band2 = band,
            .sec_valid = mlo, .sec_band2 = !band, .sec_wcid12 = info.link_wcids[!band],
        };
        assert(!nnp_wifi_sta_mlo_update(mac, &links));
        assert(table.wcid_to_peer[id] < NNP_WIFI_MAX_PEERS);
        struct nnp_wifi_peer_entry *pe = &table.peers[table.wcid_to_peer[id]];
        assert(pe->is_mlo == mlo && pe->sec_valid == mlo);
    }
}

static void update(u16 id, u8 flags)
{
    struct zte_wed_sta_meta_msg meta = {
        .wcid = id, .band_idx = id == OLD ? 0 : 1,
        .rssi = -44, .link_flags = ZTE_WED_STA_FLAG_LINK_UPDATE | flags,
    };
    zte_nnp_wed_flow_sta_meta(&meta);
}

static void gate(const u8 *mac, u16 want, int expected)
{
    for (int out = 0; out < 2; out++) {
        u16 wcid = 0;
        int rc = nnp_wifi_check_flow_gate(&device, mac, out, 0, 0, IPPROTO_TCP,
                                           12001, 443, NULL, &wcid, NULL, NULL, NULL);
        if (rc != expected)
            fprintf(stderr, "gate out=%d want_wcid=%u fb=%u rc=%d expected=%d\n",
                    out, (unsigned)want, (unsigned)sta[want].cpu_fallback, rc, expected);
        assert(rc == expected);
        assert(wcid == (expected ? 0 : want));
    }
}

static void asleep(u8 reason)
{
    event(phone, OLD, false, false, false);
    event(phone, OLD, true, false, false);
    gate(phone, OLD, 0);
    update(OLD, reason);
    assert(sta[OLD].cpu_fallback && table.ps_demote_events == 1 && syncs == 1);
    gate(phone, OLD, -EAGAIN);
}

static void test_fdb_ownership(void)
{
    struct nnp_wifi_sta_cfg cfg = { .wcid12 = OLD, .authorized = 1 };
    ether_addr_copy(cfg.sta_mac, phone);
    ether_addr_copy(learned, phone);

    reset();
    wired = true;
    event(phone, OLD, true, false, false);
    assert(!wired && writes == 1 && evictions == 1);
    assert(!nnp_wifi_tx_ba_set(OLD, 3, true));

    /* The bridge relearned the client on fttr0, before the old AP
     * stopped TX BA and removed its peer. No more bridge ADD is due.
     */
    wired = true;
    assert(!nnp_wifi_tx_ba_set(OLD, 3, false));
    assert(wired && writes == 3 && evictions == 1);
    event(phone, OLD, true, false, false);
    assert(wired && writes == 4 && evictions == 1);
    event(phone, OLD, false, true, false);
    assert(wired && table.wcid_to_peer[OLD] == NNP_WIFI_PEER_NONE);
    event(phone, OLD, true, false, false);
    assert(!wired && evictions == 2);

    /* Keep the wired path until the new link has been authorized.
     * A deauth or late remove cannot claim the address either.
     */
    wired = true;
    event(phone, NEW, false, false, false);
    assert(wired && evictions == 2);
    event(phone, NEW, true, false, false);
    assert(!wired && evictions == 3);
    wired = true;
    event(phone, NEW, false, false, false);
    assert(wired);
    event(phone, OLD, false, true, false);
    assert(wired);
    event(phone, NEW, true, false, false);
    assert(!wired && evictions == 4);
    wired = true;
    event(phone, OLD, true, false, false); /* already authorized at handoff */
    assert(!wired && evictions == 5);

    reset();
    learned_vid = cfg.bss_vid12 = 17;
    wired = true;
    write_error = -EIO;
    assert(nnp_wifi_sta_upsert(&cfg) == -EIO && wired && !evictions);
    write_error = 0;
    assert(!nnp_wifi_tx_ba_set(OLD, 3, false) && wired);
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired && evictions == 1);
    wired = true;
    assert(!nnp_wifi_tx_ba_set(OLD, 0, true) && wired);
    cfg.bss_vid12 = 19;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired);
    cfg.bss_vid12 = 17;
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired);
    /* The old SDT12 key stays installed across a failed handoff.
     * A late BA update cannot consume the pending claim.
     */
    wired = true;
    cfg.wcid12 = NEW;
    write_error = -EIO;
    assert(nnp_wifi_sta_upsert(&cfg) == -EIO && wired);
    write_error = 0;
    assert(!nnp_wifi_tx_ba_set(NEW, 3, false) && wired);
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired);
    wired = true;
    cfg.authorized = 0;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired);
    cfg.authorized = 1;
    write_error = -EIO;
    assert(nnp_wifi_sta_upsert(&cfg) == -EIO && wired);
    write_error = 0;
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired);
    wired = true;
    cfg.wcid12 = OLD;
    write_error = -EIO;
    assert(nnp_wifi_sta_upsert(&cfg) == -EIO && wired);
    write_error = 0;
    cfg.authorized = 0;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired);
    cfg.authorized = 1;
    bound = false;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired);
    bound = true;
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired);
    puts("PASS FTTR relearn before TX BA teardown, link takeover, VID and write failure");
}

static void test_fdb_retry(void)
{
    struct nnp_wifi_sta_cfg cfg = {
        .wcid12 = OLD, .authorized = 1, .bss_vid12 = 17, .vap_ifindex = VAP,
    };
    reset();
    ether_addr_copy(cfg.sta_mac, phone);
    ether_addr_copy(learned, phone);
    filtering = true;
    port_pvid = fdb_vid = learned_vid = cfg.bss_vid12;
    wired = true;
    assert(nnp_wifi_l2_fdb_touch(phone) == -ENOENT);
    write_error = -EIO;
    assert(nnp_wifi_sta_upsert(&cfg) == -EIO && wired);
    write_error = 0;
    assert(!nnp_wifi_tx_ba_set(OLD, 3, true) && wired && writes == 2);
    /* The bridge confirms the FDB still points to this AP. The late BA
     * write restored SDT12, but only the pending claim may evict SDT1.
     */
    assert(!nnp_wifi_l2_fdb_touch(phone) && !wired && evictions == 1);
    wired = true;
    assert(!nnp_wifi_l2_fdb_touch(phone) && wired && evictions == 1 && writes == 3);
    cfg.wcid12 = NEW;
    write_error = -EIO;
    assert(nnp_wifi_sta_upsert(&cfg) == -EIO && wired);
    write_error = 0;
    cfg.authorized = 0;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired);
    assert(!nnp_wifi_l2_fdb_touch(phone) && wired && evictions == 1 && writes == 5);
    puts("PASS same-port FDB retry, one-shot claim and cancellation on deauthorization");
}

static void replay(void)
{
    mutex_lock(&device.base.datapath_lock);
    nnp_wifi_accel_on_fw_reload(&device);
    mutex_unlock(&device.base.datapath_lock);
}

static void test_fdb_delete_retry(void)
{
    struct nnp_wifi_sta_cfg cfg = {
        .wcid12 = OLD, .authorized = 1, .bss_vid12 = 17, .vap_ifindex = VAP,
    };
    reset();
    ether_addr_copy(cfg.sta_mac, phone);
    ether_addr_copy(learned, phone);
    filtering = true;
    port_pvid = fdb_vid = learned_vid = cfg.bss_vid12;
    wired = true;
    eviction_error = -EIO;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && writes == 1 && evictions == 1);
    assert(table.wcid_to_peer[OLD] < NNP_WIFI_MAX_PEERS);
    assert(table.peers[table.wcid_to_peer[OLD]].sdt12_installed);
    eviction_error = 0;
    assert(!nnp_wifi_tx_ba_set(OLD, 3, false) && wired && writes == 2 && evictions == 1);
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &wifi));
    assert(!wired && writes == 3 && evictions == 2);

    /* A completed claim must not fire again when a new wired entry arrives. */
    wired = true;
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &wifi));
    assert(wired && writes == 3 && evictions == 2);
    cfg.wcid12 = NEW;
    eviction_error = -EIO;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && writes == 4 && evictions == 3);
    learned_on = &fttr;
    eviction_error = 0;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && writes == 5 && evictions == 3);
    assert(zte_nnp_wed_flow_fdb_touch(NEW, phone, &wifi) == -EXDEV);
    assert(!zte_nnp_wed_flow_fdb_touch(NEW, phone, NULL));
    assert(!zte_nnp_wed_flow_fdb_touch(NEW, phone, &fttr));
    learned_on = &old_ap;
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &old_ap));
    learned_on = &wifi;
    port_pvid = fdb_vid = 19;
    assert(!zte_nnp_wed_flow_fdb_touch(NEW, phone, NULL));
    filtering = false;
    assert(!zte_nnp_wed_flow_fdb_touch(NEW, phone, NULL));
    filtering = true;
    port_pvid = fdb_vid = learned_vid;
    assert(wired && writes == 5 && evictions == 3);
    cfg.authorized = 0;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && evictions == 3);
    /* The absence of a conflicting SDT1 row also completes a claim. */
    learned_on = &wifi;
    wired = false;
    cfg.authorized = 1;
    assert(!nnp_wifi_sta_upsert(&cfg) && writes == 7 && evictions == 4);
    wired = true;
    assert(!zte_nnp_wed_flow_fdb_touch(NEW, phone, &wifi));
    assert(wired && writes == 7 && evictions == 4);
    puts("PASS failed SDT1 deletion, same-port retry, late BA and moved destination");
}

static void test_fdb_touch_port(void)
{
    struct nnp_wifi_sta_cfg cfg = { .wcid12 = OLD, .authorized = 1 };
    reset();
    ether_addr_copy(cfg.sta_mac, phone);
    ether_addr_copy(learned, phone);
    wired = true;
    driver.fw_loaded = false;
    assert(!nnp_wifi_sta_upsert(&cfg) && !writes && !evictions);
    driver.fw_loaded = true;
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, NULL));
    assert(wired && writes == 1 && !evictions);

    /* A missing SDT12 row can be restored on a standalone VAP. Only the
     * peer's actual bridge port and Linux PVID can complete the claim.
     */
    reset();
    wired = true;
    cfg.vap_ifindex = VAP;
    wifi.master = NULL;
    driver.fw_loaded = false;
    assert(!nnp_wifi_sta_upsert(&cfg) && !writes && !evictions);
    driver.fw_loaded = true;
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &wifi));
    assert(wired && writes == 1 && !evictions);
    wifi.master = &bridge;
    wifi.ifindex = VAP + 2;
    assert(!nnp_wifi_l2_fdb_touch(phone));
    wifi.ifindex = VAP;
    wifi.reg_state = NETREG_REGISTERED + 1;
    assert(!nnp_wifi_l2_fdb_touch(phone));
    wifi.reg_state = NETREG_REGISTERED;
    device.l2_br_ifindex = 0;
    assert(!nnp_wifi_l2_fdb_touch(phone));
    device.l2_br_ifindex = bridge.ifindex + 1;
    assert(!nnp_wifi_l2_fdb_touch(phone));
    device.l2_br_ifindex = bridge.ifindex;
    filtering = true;
    assert(!nnp_wifi_l2_fdb_touch(phone)); /* no PVID */
    port_pvid = 23;
    fdb_vid = 19;
    assert(!nnp_wifi_l2_fdb_touch(phone));
    fdb_vid = port_pvid;
    learned_on = NULL;
    assert(!nnp_wifi_l2_fdb_touch(phone));
    assert(wired && writes == 1 && !evictions);
    learned_on = &wifi;
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &wifi));
    assert(!wired && writes == 2 && evictions == 1);
    puts("PASS standalone restore, missing VAP, wrong bridge, PVID and same-port recovery");
}

static void test_fttr_takeover(void)
{
    struct nnp_wifi_sta_cfg cfg = {
        .wcid12 = OLD, .is_mlo = 1, .bss_vid12 = 17, .vap_ifindex = VAP,
    };
    reset();
    /* Tagged MLD on a VAP without a PVID. Use the MLD, not the link MAC,
     * for both the Linux bridge lookup and the FTTR withdrawal.
     */
    ether_addr_copy(cfg.sta_mac, other);
    ether_addr_copy(cfg.mld_mac, phone);
    ether_addr_copy(learned, phone);
    sta[OLD].valid = sta[OLD].is_mlo = 1;
    sta[OLD].bss_vid12 = learned_vid = fdb_vid = cfg.bss_vid12;
    ether_addr_copy(sta[OLD].mac, other);
    ether_addr_copy(sta[OLD].mld_mac, phone);
    filtering = wired = fttr_bound = true;
    assert(!nnp_wifi_sta_upsert(&cfg));
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &wifi));
    assert(wired && fttr_bound && !evictions);
    cfg.authorized = 1;
    write_error = -EIO;
    assert(nnp_wifi_sta_upsert(&cfg) == -EIO && wired && fttr_bound && !evictions);

    /* SDT1 was removed, but SDT13 failed. No duplicate withdrawal on a
     * late BA or a touch that WED validated against the previous VAP.
     */
    write_error = 0;
    fttr_error = -EIO;
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired && fttr_bound && evictions == 1);
    fttr_error = 0;
    assert(!nnp_wifi_tx_ba_set(OLD, 3, false));
    learned_on = &old_ap;
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &old_ap));
    assert(fttr_bound && evictions == 1);
    learned_on = &wifi;
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &wifi));
    assert(!fttr_bound && evictions == 2);

    /* FTTR can learn a fresh binding even when the wired row is absent. */
    fttr_bound = true;
    assert(!nnp_wifi_sta_upsert(&cfg) && fttr_bound && evictions == 2);
    assert(!zte_nnp_wed_flow_fdb_touch(OLD, phone, &wifi));
    assert(fttr_bound && evictions == 2);
    cfg.wcid12 = NEW;
    assert(!nnp_wifi_sta_upsert(&cfg) && !fttr_bound && evictions == 3);
    puts("PASS tagged MLD, authorized FTTR takeover, SDT13 failure and old VAP");
}

static void test_fdb_commit(void)
{
    struct nnp_wifi_sta_cfg cfg = { .wcid12 = OLD, .authorized = 1, .vap_ifindex = VAP };
    reset();
    ether_addr_copy(cfg.sta_mac, phone);
    ether_addr_copy(learned, phone);
    wired = true;
    driver.fw_loaded = false;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && !writes && !evictions);
    driver.fw_loaded = true;
    replay();
    assert(wired && writes == 1 && !evictions);
    assert(!nnp_wifi_l2_fdb_touch(phone) && !wired && writes == 2 && evictions == 1);
    wired = true;
    replay();
    assert(!nnp_wifi_l2_fdb_touch(phone) && wired && writes == 3 && evictions == 1);

    /* An installed row for the previous WCID is not proof that a new
     * SDT12 write succeeded while the table was unbound.
     */
    cfg.wcid12 = NEW;
    bound = false;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && writes == 3 && evictions == 1);
    bound = true;
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired && writes == 4 && evictions == 2);
    cfg.ap_isolation = 1;
    wired = true;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && writes == 4 && evictions == 2);
    cfg.ap_isolation = 0;
    cfg.bridge_punt_cpu = 1;
    assert(!nnp_wifi_sta_upsert(&cfg) && wired && writes == 4 && evictions == 2);
    cfg.bridge_punt_cpu = 0;
    assert(!nnp_wifi_sta_upsert(&cfg) && !wired && writes == 5 && evictions == 3);
    puts("PASS deferred binding, firmware replay, isolation and CPU forwarding");
}

int main(void)
{
    test_fdb_ownership();
    test_fdb_retry();
    test_fdb_delete_retry();
    test_fdb_touch_port();
    test_fttr_takeover();
    test_fdb_commit();
    const u8 reasons[] = { ZTE_WED_STA_FLAG_PS, ZTE_WED_STA_FLAG_TWT,
                           ZTE_WED_STA_FLAG_WEAK_LINK, ZTE_WED_STA_FLAG_PS | ZTE_WED_STA_FLAG_TWT };
    reset();
    asleep(ZTE_WED_STA_FLAG_PS);
    event(phone, OLD, true, false, false); /* same WCID metadata refresh */
    gate(phone, OLD, -EAGAIN);
    update(OLD, ZTE_WED_STA_FLAG_WEAK_LINK);
    assert(table.ps_demote_events == 1 && !resyncs);
    gate(phone, OLD, -EAGAIN);
    update(OLD, 0);
    assert(resyncs == 1);
    gate(phone, OLD, 0);

    reset();
    asleep(ZTE_WED_STA_FLAG_PS);
    event(phone, OLD, false, true, false); /* remove before new association */
    assert(!sta[OLD].valid && !sta[OLD].cpu_fallback);
    assert(table.wcid_to_peer[OLD] == NNP_WIFI_PEER_NONE);
    event(phone, NEW, true, false, false);
    gate(phone, NEW, 0);

    reset();
    asleep(ZTE_WED_STA_FLAG_PS);
    event(other, OLD, true, false, false); /* slot reused by a different client */
    event(phone, OLD, false, true, false);
    assert(g_flow.roam_stale_remove_drop == 1);
    gate(other, OLD, 0);

    reset();
    event(phone, OLD, true, false, true);
    update(OLD, ZTE_WED_STA_FLAG_PS);
    event(phone, NEW, true, false, true); /* MLO primary changed, both links live */
    assert(table.wcid_to_peer[OLD] == table.wcid_to_peer[NEW]);
    gate(phone, NEW, -EAGAIN);
    update(OLD, 0);
    gate(phone, NEW, 0);
    struct nnp_wifi_mlo_links primary = { .pri_wcid12 = NEW, .pri_band2 = 1 };
    assert(!nnp_wifi_sta_mlo_update(phone, &primary)); /* MLD with one active link */
    struct nnp_wifi_peer_entry *pe = &table.peers[table.wcid_to_peer[NEW]];
    assert(pe->is_mlo && !pe->sec_valid);
    puts("PASS same WCID, conventional disconnect, WCID reuse, MLO primary change");
    fflush(stdout);

    for (unsigned i = 0; i < ARRAY_SIZE(reasons); i++) {
        reset();
        asleep(reasons[i]);
        event(phone, NEW, false, false, false); /* associate before removing OLD */
        assert(!sta[OLD].valid && sta[NEW].valid && !sta[NEW].cpu_fallback);
        assert(table.wcid_to_peer[OLD] == NNP_WIFI_PEER_NONE);
        gate(phone, NEW, -EAGAIN); /* not authorized yet */
        event(phone, NEW, true, false, false);
        update(NEW, 0); /* awake LINK_UPDATE does not emit a fallback edge */
        assert(!sta[NEW].cpu_fallback);
        gate(phone, NEW, 0);
        update(OLD, ZTE_WED_STA_FLAG_PS);
        gate(phone, NEW, 0);
        update(NEW, ZTE_WED_STA_FLAG_PS);
        update(OLD, 0);
        event(phone, OLD, false, true, false);
        gate(phone, NEW, -EAGAIN);
        assert(sta[NEW].cpu_fallback && table.ps_demote_events == 2);
        update(NEW, 0);
        gate(phone, NEW, 0);
        assert(resyncs == 1 && syncs == 2);
    }
    puts("PASS single-link roam, both flow gates, stale LINK_UPDATE and remove");
}
'''
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    (path / 'test.c').write_text(harness, encoding='utf8')
    subprocess.run([os.environ.get('CC', 'cc'), '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', *shlex.split(os.environ.get('CFLAGS', '')), 'test.c', '-o', 'test'],
                   cwd=path, check=True)
    subprocess.run([str(path / 'test')], cwd=path, check=True)
