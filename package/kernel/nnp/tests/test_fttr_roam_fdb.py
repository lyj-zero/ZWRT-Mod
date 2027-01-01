# SPDX-License-Identifier: GPL-2.0-only
"""Exercise the mesh roam ioctl, FTTR relearning and switchdev FDB replay."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path, help='path to package/kernel/nnp/src')
src = parser.parse_args().source.resolve()
kmod = (src / 'nnp_kmod.c').read_text(encoding='utf8')
ctl = (src / 'nnp_ctl_cdev.c').read_text(encoding='utf8')
state = (src / 'nnp_kmod.h').read_text(encoding='utf8')
zcam = (src / 'nnp_zcam5120.h').read_text(encoding='utf8')
abi = (src / 'nnp_abi.h').read_text(encoding='utf8')
uapi = (src / 'nnp_uapi.h').read_text(encoding='utf8')
multi_bridge = '#define NNP_MAX_L2_BRIDGES' in state
pon_bridge = '#define NNP_L2B_H_MAX_VLANS' in state


def section(text, begin, end):
    start = text.index(begin)
    return text[start:text.index(end, start) + len(end)] + '\n'


def function(text, name):
    match = re.search(r'^[\w ]+ ' + name + r'\([^;{}]*\)\n\{.*?^\}', text, re.M | re.S)
    if not match:
        raise ValueError(name)
    return match.group() + '\n'


harness = r'''
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint8_t u8, __u8;
typedef uint16_t u16, __u16;
typedef uint32_t u32, __u32;
typedef uint64_t u64;
typedef unsigned int seqlock_t;
#define read_seqbegin(lock) (*(lock))
#define read_seqretry(lock, seq) (*(lock) != (seq))
#define BIT_ULL(i) (1ULL << (i))
#define __user
#define ETH_ALEN 6
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define READ_ONCE(x) (x)
#define ether_addr_equal(x, y) (!memcmp(x, y, ETH_ALEN))
#define ether_addr_copy(x, y) memcpy(x, y, ETH_ALEN)
#define is_zero_ether_addr(x) ether_addr_equal(x, zero)
#define is_multicast_ether_addr(x) ((x)[0] & 1U)
#define is_valid_ether_addr(x) (!is_zero_ether_addr(x) && !is_multicast_ether_addr(x))
#define copy_from_user(d, s, n) (memcpy(d, s, n), 0)
#define copy_to_user(d, s, n) (memcpy(d, s, n), 0)
#define time_before(a, b) ((long)((a) - (b)) < 0)
#define mutex_lock(l) assert(++*(l) == 1)
#define mutex_unlock(l) assert(--*(l) == 0)
#define spin_lock_irqsave(l, f) do { mutex_lock(l); (f) = 7; } while (0)
#define spin_unlock_irqrestore(l, f) do { assert((f) == 7); mutex_unlock(l); } while (0)
#define lockdep_assert_held(l) assert(*(l))
#define NNP_CTL_FTTR_MAX_TRACK 2U
'''
harness += section(abi, '#define NNP_NNP_FTTR_UNI_PORT', '\n')
harness += section(abi, '#define NNP_NNP_FTTR_BC_GEM_ID', '\n')
harness += section(abi, '#define NNP_SDT13_FTTR_NODE_LOGICAL_ID', '\n')
harness += section(uapi, '#define ZTE_NPU_MESH_ROAM_F_ALL_BACKHAUL', '\n};')
harness += section(ctl, 'struct nnp_fttr_track_entry {', '\n};')
harness += section(state, 'struct nnp_fttr_l2_move {', '\n};')
harness += section(zcam, 'struct nnp_l2_fdb_spec {', '\n};')
harness += r'''
struct nnp_driver { bool fw_loaded, manifest; unsigned l2_fdb_installed; };
struct nnp_priv {
    int datapath_lock, companion_port;
    struct net_device *primary_ndev, *companion_fttr_ndev, *companion_lan_ndev;
    struct net_device *pon_ndev;
    bool has_pon_port;
    u8 pon_hw_port;
    u8 primary_hw_port, comp_hw_port;
    u32 ge_port_count;
    struct { bool active; struct net_device *ndev; u8 hw_port; } ge_ports[1];
};
struct notifier_block { int (*notifier_call)(struct notifier_block *, unsigned long, void *); };
struct work_struct { int unused; };
struct delayed_work { struct work_struct work; };
struct nnp_kmod_priv {
    struct nnp_priv base;
    struct nnp_driver *v2_drv;
    struct notifier_block switchdev_nb;
    int fttr_fdb_lock, l2_br_ifindex, l2_fdb_q_lock;
    unsigned l2_fdb_q_len;
    struct work_struct fttr_sync_work, l2_fdb_work, l2_fdb_resync_work;
    struct delayed_work l2_fdb_age_work;
    void *l2_fdb_wq;
'''
if multi_bridge:
    manifest = (src / 'nnp_manifest.h').read_text(encoding='utf8')
    harness += '#define HAVE_MULTI_BRIDGE\n'
    harness += section(manifest, '#define NNP_SDT0_MAX_PORTS', '\n')
    harness += section(state, '#define NNP_MAX_L2_BRIDGES', 'u16 l2_subif_sink_vid12;')
if pon_bridge:
    harness += section(state, 'seqlock_t l2b_h_snap_lock;', 'l2b_h_sync_new[NNP_L2B_H_MAX_VLANS];')
    harness += section(state, 'struct work_struct l2b_h_igmp_work;', '} l2b_h_mcast[NNP_L2B_H_MCAST_MAX];')
harness += section(state, 'bool l2_fdb_work_busy;',
                   '} mdb_shadow[32];' if multi_bridge else '} l2_fdb_shadow[1024];')
harness += section(state, 'bool fttr_up_hw_active;', '} fttr_fdb[NNP_FTTR_FDB_MAX];')
harness += r'''
};
struct nnp_ctl_state {
    struct nnp_kmod_priv *vpriv;
    struct nnp_fttr_track_entry fttr_nodes[NNP_CTL_FTTR_MAX_TRACK];
};
static const u8 zero[6], sta[6] = {2, 0, 0, 0, 0, 1}, other[6] = {2, 0, 0, 0, 0, 2};
static struct nnp_kmod_priv dev;
static struct nnp_driver drv;
static struct nnp_ctl_state ctl = { .vpriv = &dev };
static unsigned long jiffies = 100;
static int g_nnp_ctl_lock, rcu, queued, moved, resync, freed;
static unsigned sdt1_attempts, sdt13_attempts, replay_jobs;
static bool sdt1, sdt13, all, late_rx, unsupported_write, *delete_fail;
static bool other_sdt1, other_sdt13;
enum { VID = 17, ETH = 5, SUBIF = 6, FTTR = 8, LAN = 9 };
static bool wildcard, tagged[NNP_FTTR_FDB_MAX];
static u16 expected_vid;

struct net_device {
    int ifindex, stp;
    u16 pvid, vlan_id, vlan_proto;
    struct net_device *master, *real_dev;
};
static struct net_device net[10];
#define ETH_P_8021Q 0x8100U
#define is_vlan_dev(d) ((d)->real_dev != NULL)
#define vlan_dev_real_dev(d) ((d)->real_dev)
#define vlan_dev_vlan_proto(d) ((d)->vlan_proto)
#define vlan_dev_vlan_id(d) ((d)->vlan_id)
#define rcu_read_lock() (++rcu)
#define rcu_read_unlock() assert(--rcu >= 0)
#define dev_get_by_index_rcu(ns, i) (&net[i])
#define netif_is_bridge_master(d) ((d) == &net[1] || (d) == &net[2])
#define netif_is_bridge_port(d) ((d)->master != NULL)
#define nf_flow_table_mac_moved(ns, m, v, port) \
    do { assert(rcu && (v) == (wildcard ? 0 : VID) && ether_addr_equal(m, sta)); \
         moved = port ? (port)->ifindex : -1; } while (0)
#define nf_flow_table_hw_resync(ns) (++resync)
#define nnp_wifi_lookup_wcid_by_mac(d, m) 31U
#define netdev_master_upper_dev_get_rcu(d) ((d)->master)
#define nnp_ft_stat_slot_free_locked(d, id) do { assert((id) == 7); ++freed; } while (0)
#define queue_work(wq, job) do { \
    assert((wq) == ctl.vpriv->l2_fdb_wq && !ctl.vpriv->fttr_fdb_lock); \
    if ((job) == &ctl.vpriv->l2_fdb_resync_work) ++replay_jobs; \
    if ((job) == &ctl.vpriv->fttr_sync_work) ++queued; \
} while (0)

static u32 nnp_flow_offload_evict_roam_locked(struct nnp_kmod_priv *d, const u8 *mac,
                                               u16 wcid, bool flush_all)
{
    assert(d == &dev && d->base.datapath_lock && !d->fttr_fdb_lock);
    assert(all == flush_all && wcid == (all ? 0 : 31));
    assert(ether_addr_equal(mac, sta));
    return 1;
}

static void nnp_fttr_learn_rx(struct nnp_kmod_priv *, const u8 *, u16, u16);

static int remove_entry(struct nnp_driver *d, const u8 *mac, u16 vid, bool *entry)
{
    assert(d == &drv && dev.base.datapath_lock && !dev.fttr_fdb_lock);
    if (entry == &sdt1)
        ++sdt1_attempts;
    else
        ++sdt13_attempts;
    if (entry == &sdt13 && (!d->manifest || unsupported_write))
        return -EOPNOTSUPP;
    if (wildcard) {
        assert(!all && ether_addr_equal(mac, sta) && vid < ARRAY_SIZE(tagged));
        if (entry == &sdt1 || !tagged[vid])
            return -ENOENT;
        tagged[vid] = false;
        if (late_rx)
            nnp_fttr_learn_rx(&dev, mac, vid, 0x101);
        return 0;
    }
    assert(!all && vid == expected_vid && ether_addr_equal(mac, sta));
    if (entry == delete_fail)
        return -EIO;
    if (!*entry)
        return -ENOENT;
    *entry = false;
    if (late_rx && entry == &sdt13)
        nnp_fttr_learn_rx(&dev, mac, vid, 0x101);
    return 0;
}

#define nnp_drv_fttr_node_del(d, m, v) remove_entry(d, m, v, &sdt13)
#define nnp_drv_l2_fdb_del(d, s) remove_entry(d, (s)->dmac, (s)->vid12, &sdt1)
#define nnp_find_logical_table(m, id) (assert((id) == NNP_SDT13_FTTR_NODE_LOGICAL_ID), *(m))
'''
if 'nnp_fttr_queue_sync(' in kmod:
    harness += function(kmod, 'nnp_fttr_queue_sync')
for name in ('nnp_fttr_gem_to_onu_id', 'nnp_fttr_learn_rx', 'nnp_fttr_lookup_tx_gem',
             'nnp_l2_fdb_clear_slot_locked'):
    harness += function(kmod, name)
# Run the same sequence on a pre-fix tree to reproduce the stale GEM.
if 'nnp_fttr_fdb_invalidate_mac_locked(' in kmod:
    driver = (src / 'nnp_drv.h').read_text(encoding='utf8')
    harness += section(driver, '#define NNP_DEFAULT_PRIMARY_HW_PORT', '\n')
    harness += function(driver, 'nnp_effective_comp_hw_port')
    if pon_bridge:
        for name in ('nnp_is_pon_vlan_netdev', 'nnp_l2b_h_find_by_br_vid_locked',
                     'nnp_l2b_h_is_pon_br_vid_lockless'):
            harness += function(kmod, name)
    if multi_bridge:
        if 'static bool nnp_l2_shadow_vid_busy_locked(' in kmod:
            harness += function(kmod, 'nnp_l2_shadow_vid_busy_locked')
        for name in ('nnp_owns_wired_lan_netdev_ex', 'nnp_l2_bridge_find_locked',
                     'nnp_l2_bridge_is_active_lockless', 'nnp_l2_bridge_any_active_lockless',
                     'nnp_l2_bridge_vid_allowed_locked'):
            harness += function(kmod, name)
    harness += function(kmod, 'nnp_owns_wired_lan_netdev')
    harness += function(kmod, 'nnp_roam_wired_target')
    harness += function(kmod, 'nnp_l2_fdb_evict_old_locked')
    harness += r'''
#define HAVE_ROAM_WORKER
#define container_of(p, t, member) ((t *)((char *)(p) - offsetof(t, member)))
#define BIT(i) (1UL << (i))
#define BITS (sizeof(unsigned long) * 8)
#define DECLARE_BITMAP(name, n) unsigned long name[((n) + BITS - 1) / BITS]
#define __set_bit(i, m) ((m)[(i) / BITS] |= BIT((i) % BITS))
#define set_bit __set_bit
#define test_bit(i, m) ((m)[(i) / BITS] & BIT((i) % BITS))
#define bitmap_zero(m, n) memset((m), 0, sizeof(m))
#define bitmap_empty(m, n) (!memcmp((m), (unsigned long[ARRAY_SIZE(m)]){0}, sizeof(m)))
static inline unsigned next_bit(const unsigned long *m, unsigned n, unsigned i)
{
    while (i < n && !test_bit(i, m))
        ++i;
    return i;
}
#define for_each_set_bit(i, m, n) \
    for ((i) = next_bit(m, n, 0); (i) < (n); (i) = next_bit(m, n, (i) + 1))
static inline unsigned bitmap_weight(const unsigned long *m, unsigned n)
{
    unsigned i, count = 0;
    for_each_set_bit(i, m, n)
        ++count;
    return count;
}

struct switchdev_notifier_info { int unused; };
struct switchdev_notifier_fdb_info {
    struct switchdev_notifier_info info;
    struct net_device *dev;
    const u8 *addr;
    u16 vid;
    bool is_local, offloaded;
};
struct nnp_fttr_node_spec {
    u8 node_mac[6], roam_gen4;
    u16 vid12, gem16, expected_in_gem16;
};
struct list_head { int unused; };
enum { NOTIFY_DONE, SWITCHDEV_FDB_ADD_TO_DEVICE, SWITCHDEV_FDB_DEL_TO_DEVICE,
       BR_STATE_FORWARDING, SWITCHDEV_FDB_ADD_TO_BRIDGE, SWITCHDEV_FDB_DEL_TO_BRIDGE };
static int rtnl, adds, walks, l2_writes, gem_writes;
static bool change_gem, fail_upsert, fail_l2, fail_alloc, block_after_walk, allocated;
static u16 programmed;
static struct switchdev_notifier_fdb_info row, conflict;
#define __dev_get_by_index(ns, i) (&net[i])
#define rtnl_lock() do { assert(!ctl.vpriv->base.datapath_lock); mutex_lock(&rtnl); } while (0)
#define rtnl_unlock() do { assert(!ctl.vpriv->base.datapath_lock); mutex_unlock(&rtnl); } while (0)
#define switchdev_notifier_info_to_dev(p) (((struct switchdev_notifier_fdb_info *)(p))->dev)
#define br_port_get_stp_state(d) ((d)->stp)
#define br_port_get_stp_state_rcu(d) (assert(rcu && !ctl.vpriv->fttr_fdb_lock), (d)->stp)
#define netdev_master_upper_dev_get(d) ((d)->master)
#define br_vlan_enabled(b) ((b)->pvid != 0)
#define br_vlan_get_pvid_rcu(d, out) (*(out) = (d)->pvid, 0)
#define NNP_SE_FAST_STAT_KEY0(id) ((id) + 1)
#define nnp_ft_stat_slot_alloc_locked(d, id, pkts) (*(id) = 7, 8)
#define nnp_kmod_sync_l2_bridge_ports_locked(d) assert(false)
#define nnp_pon_resolve_l2b_uplink(...) (assert(false), -ENODEV)

static int nnp_drv_l2_fdb_upsert_lru(struct nnp_driver *d, const struct nnp_l2_fdb_spec *s)
{
    assert(d == &drv && dev.base.datapath_lock && !dev.fttr_fdb_lock);
    assert(!rcu && rtnl == allocated); /* Hold RTNL through direct replay only. */
    assert(s->stat_slot == 8);
#ifdef NNP_L2B_H_MAX_VLANS
    assert(!s->pon_uplink && !s->pon_gem_id16 && !s->pon_qid9);
    assert(!s->vlan_op && !s->egress_tci);
#endif
    if (row.dev == &net[LAN])
        assert(s->push_comp_0703 && s->dst_port6 == nnp_effective_comp_hw_port(&dev.base));
#ifdef HAVE_MULTI_BRIDGE
    else if (row.dev == &net[ETH] || row.dev == &net[SUBIF]) {
        assert(!s->push_comp_0703 && s->dst_port6 == dev.base.primary_hw_port);
        assert(ether_addr_equal(s->dmac, sta) && s->vid12 == expected_vid);
    }
#endif
    else {
        assert(s->dst_port6 == NNP_NNP_FTTR_UNI_PORT && !s->push_comp_0703);
        if (ether_addr_equal(s->dmac, other)) {
            assert(s->vid12 == VID && other_sdt13 && dev.fttr_fdb[1].hw_installed);
            assert(ether_addr_equal(dev.fttr_fdb[1].mac, other));
        } else {
            assert(ether_addr_equal(s->dmac, sta) && sdt13);
        }
    }
    ++l2_writes;
    if (fail_l2)
        return -EIO;
    if (ether_addr_equal(s->dmac, other))
        other_sdt1 = true;
    else
        sdt1 = true;
    return 0;
}

static int nnp_drv_fttr_node_upsert(struct nnp_driver *d, struct nnp_fttr_node_spec *s)
{
    assert(d == &drv && dev.base.datapath_lock && !dev.fttr_fdb_lock);
    assert(s->gem16 == s->expected_in_gem16);
    ++gem_writes;
    if (change_gem)
        nnp_fttr_learn_rx(&dev, s->node_mac, s->vid12, 0x101);
    if (fail_upsert)
        return -EIO;
    programmed = s->gem16;
    sdt13 = true;
    return 0;
}

static int br_fdb_replay(struct net_device *br, struct notifier_block *nb)
{
    assert(br == &net[1] && rtnl && !dev.base.datapath_lock);
    ++walks;
    rcu_read_lock();
    nb->notifier_call(nb, SWITCHDEV_FDB_ADD_TO_DEVICE, &row);
    if (conflict.dev)
        nb->notifier_call(nb, SWITCHDEV_FDB_ADD_TO_DEVICE, &conflict);
    rcu_read_unlock();
    if (block_after_walk)
        net[FTTR].stp = 0;
    return 0;
}
'''
    harness += section(kmod, 'struct nnp_l2_fdb_event {', '\n};')
    harness += section(kmod, 'struct nnp_fttr_l2_recheck_item {', '\n};')
    harness += section(kmod, 'struct nnp_fttr_l2_recheck_ctx {', '\n};')
    harness += r'''
/* Single producer, one bridge row. Drain it explicitly after changing state. */
static struct nnp_l2_fdb_event pending;
#define kzalloc(sz, flags) (memset(&pending, 0, (sz)), &pending)
static struct nnp_fttr_l2_recheck_item storage[NNP_FTTR_FDB_MAX];
static void *mock_alloc(unsigned n, size_t size)
{
    assert(!allocated && n && n <= ARRAY_SIZE(storage) && size == sizeof(storage[0]));
    assert(!rtnl && !dev.base.datapath_lock && !dev.fttr_fdb_lock);
    if (fail_alloc)
        return NULL;
    allocated = true;
    return memset(storage, 0, n * size);
}
#define kcalloc(n, sz, flags) mock_alloc(n, sz)
#define kfree(ev) do { assert(allocated && (void *)(ev) == (void *)storage); allocated = false; } while (0)
#define list_add_tail(n, q) do { assert(rcu && rtnl && ctl.vpriv->l2_fdb_q_lock); ++adds; } while (0)
'''
    if 'nnp_l2_fdb_drop_slot_locked(' in kmod:
        harness += 'static bool nnp_l2_fdb_drop_slot_locked(struct nnp_kmod_priv *, unsigned int);\n'
    if 'nnp_fttr_fdb_evict_move(' in kmod:
        harness += function(kmod, 'nnp_fttr_fdb_evict_move')
    for name in ('nnp_fttr_onu_allowed', 'nnp_fttr_fdb_evict_mac', 'nnp_fttr_port_state',
                 'nnp_fttr_l2_ready',
                 'nnp_fttr_retry_l2', 'nnp_l2_fdb_apply_one_locked', 'nnp_bridge_normalize_vid_rcu',
                 'nnp_switchdev_event', 'nnp_l2_fdb_blocks_replay_locked',
                 'nnp_l2_fdb_shadow_has_port_locked',
                 'nnp_fttr_l2_recheck_cb', 'nnp_fttr_restore_l2_fdb_slots',
                 'nnp_fttr_withdraw_locked', 'nnp_fttr_invalidate_locked',
                 'nnp_wifi_fdb_takeover_locked', 'nnp_fttr_fdb_invalidate_mac_locked',
                 'nnp_fttr_sync_work_fn', 'nnp_fttr_retry_pending'):
        harness += function(kmod, name)
    if multi_bridge:
        harness += r'''
#define HZ 100UL
#define time_after(a, b) time_before((b), (a))
#define to_delayed_work(w) container_of(w, struct delayed_work, work)
#define msecs_to_jiffies(ms) ((ms) * HZ / 1000UL)
#define queue_delayed_work(q, w, t) do { \
    assert((q) == dev.l2_fdb_wq && (w) == &dev.l2_fdb_age_work); \
    assert(!dev.base.datapath_lock && (t) == 20 * HZ); ++rearms; \
} while (0)
static unsigned rearms, refreshes, expires;
static u64 stat_pkts;

static int nnp_se_fast_stat_read(struct nnp_priv *p, u16 id, u64 *pkts, u64 *bytes)
{
    assert(p == &dev.base && p->datapath_lock && id == 7);
    *pkts = stat_pkts;
    *bytes = stat_pkts * 64;
    return 0;
}

static int call_switchdev_notifiers(unsigned long event, struct net_device *port,
                                    struct switchdev_notifier_info *base, void *extack)
{
    struct switchdev_notifier_fdb_info *info =
        container_of(base, struct switchdev_notifier_fdb_info, info);
    assert(rcu && !dev.base.datapath_lock && !extack && port == &net[FTTR]);
    assert(port->master == &net[1] && info->vid == VID && ether_addr_equal(info->addr, sta));
    if (event == SWITCHDEV_FDB_ADD_TO_BRIDGE) {
        assert(info->offloaded);
        ++refreshes;
    } else {
        assert(event == SWITCHDEV_FDB_DEL_TO_BRIDGE && !info->offloaded);
        ++expires;
    }
    return 0;
}
'''
        if 'nnp_l2_retry_flushes_locked(' in kmod:
            harness += section(kmod, '#define NNP_L2_FLUSH_ATTEMPTS', '\n')
            harness += r'''
static const void *memchr_inv(const void *p, int value, size_t len)
{
    const u8 *b = p;
    for (size_t i = 0; i < len; ++i)
        if (b[i] != value)
            return b + i;
    return NULL;
}
'''
            for name in ('nnp_l2_drop_key_locked', 'nnp_l2_fdb_drop_slot_locked',
                         'nnp_l2_mdb_drop_slot_locked', 'nnp_l2b_h_mcast_drop_slot_locked',
                         'nnp_l2_retry_flushes_locked'):
                harness += function(kmod, name)
        harness += function(kmod, 'nnp_l2_fdb_age_work_fn')
else:
    harness += function(kmod, 'nnp_l2_fdb_evict_mac_locked')
harness += function(ctl, 'nnp_ctl_mesh_roam')
harness += r'''
static void seed(void)
{
    memset(&dev, 0, sizeof(dev));
    drv = (struct nnp_driver){ .fw_loaded = true, .manifest = true, .l2_fdb_installed = 1 };
    expected_vid = VID;
    net[FTTR].master = net[LAN].master = &net[1];
    net[FTTR].pvid = net[LAN].pvid = net[1].pvid = net[2].pvid = 0;
    dev.v2_drv = &drv;
    dev.l2_br_ifindex = 1;
#ifdef HAVE_MULTI_BRIDGE
    dev.l2_bridges[0].active = dev.l2_bridges[0].is_primary = true;
    dev.l2_bridges[0].br_ifindex = 1;
#endif
    dev.base.companion_port = 1;
    dev.base.companion_fttr_ndev = &net[FTTR];
    dev.base.companion_lan_ndev = &net[LAN];
    dev.fttr_up_hw_active = true;
    dev.l2_fdb_wq = &dev;
    nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
    nnp_fttr_learn_rx(&dev, other, VID, 0x102);
    nnp_fttr_learn_rx(&dev, sta, VID + 1, 0x103);
    for (int i = 0; i < 3; ++i) {
        dev.fttr_fdb[i].dirty = false;
        dev.fttr_fdb[i].hw_installed = true;
    }
    dev.l2_fdb_shadow[0] = (typeof(dev.l2_fdb_shadow[0])){
        .active = true, .has_stat = true, .stat_id = 7, .vid12 = VID,
#ifdef HAVE_MULTI_BRIDGE
        .br_ifindex = 1, .br_raw_vid = VID,
#endif
        .ifindex = FTTR, .hw_port = NNP_NNP_FTTR_UNI_PORT
    };
    ether_addr_copy(dev.l2_fdb_shadow[0].dmac, sta);
    sdt1 = sdt13 = true;
    other_sdt1 = false;
    other_sdt13 = true;
    queued = moved = resync = freed = 0;
    sdt1_attempts = sdt13_attempts = 0;
    all = late_rx = wildcard = unsupported_write = false;
    delete_fail = NULL;
#ifdef HAVE_ROAM_WORKER
    net[FTTR].stp = BR_STATE_FORWARDING;
    row = (struct switchdev_notifier_fdb_info){ .dev = &net[FTTR], .addr = sta, .vid = VID };
    conflict = (struct switchdev_notifier_fdb_info){0};
    walks = adds = l2_writes = gem_writes = 0;
    programmed = 0;
    fail_alloc = fail_upsert = fail_l2 = change_gem = block_after_walk = false;
#endif
}

static u32 roam(unsigned target)
{
    struct zte_npu_mesh_roam_req req = { .new_ifindex = target, .vid = VID };
    ether_addr_copy(req.sta_mac, sta);
    if (all)
        req.flags = ZTE_NPU_MESH_ROAM_F_ALL_BACKHAUL;
    assert(nnp_ctl_mesh_roam(&ctl, &req) == 0);
    assert(!dev.base.datapath_lock && !dev.fttr_fdb_lock && !g_nnp_ctl_lock && !rcu);
    assert(req.flushed_flows == 1 && resync == 1);
    assert(moved == (all ? 0 : target ? (int)target : -1));
    assert(nnp_fttr_lookup_tx_gem(&dev, other, VID) == 0x102);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID + 1) == 0x103);
    assert(dev.fttr_fdb[1].hw_installed && dev.fttr_fdb[2].hw_installed);
    return req.flushed_fdb;
}

#ifdef HAVE_ROAM_WORKER
static void sync_work(void)
{
    assert(queued);
    queued = 0;
    nnp_fttr_sync_work_fn(&dev.fttr_sync_work);
    assert(!rcu && !rtnl && !allocated && !dev.base.datapath_lock && !dev.fttr_fdb_lock);
}

static void age_tick(bool needs_retry)
{
    assert(!queued);
    nnp_fttr_retry_pending(&dev);
    assert(queued == needs_retry && !dev.fttr_fdb_lock);
}

static void apply(void)
{
    assert(dev.l2_fdb_q_len);
    mutex_lock(&dev.base.datapath_lock);
    nnp_l2_fdb_apply_one_locked(&dev, &pending);
    mutex_unlock(&dev.base.datapath_lock);
}

static void notify_fdb(unsigned long event)
{
    rtnl_lock();
    rcu_read_lock();
    nnp_switchdev_event(&dev.switchdev_nb, event, &row);
    rcu_read_unlock();
    rtnl_unlock();
}

static void bridge_add(void)
{
    notify_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(pending.is_add && pending.ifindex == FTTR && !pending.push_comp_0703);
    apply();
}

static void bridge_scope_cases(void)
{
    /* A managed LAN port can live on br-guest or be unbridged. Neither
     * can steal br-lan's FTTR binding, even if a PVID maps to key zero. */
    static const struct { unsigned master; u16 vid, pvid, key; } cases[] = {
        {2, VID, 0, VID}, {2, VID, VID, 0}, {2, 0, 0, 0},
        {0, VID, 0, VID}, {0, VID, 0, 0}, {0, 0, 0, 0}
    };
    for (unsigned i = 0; i < ARRAY_SIZE(cases); ++i) {
        seed();
        net[LAN].master = cases[i].master ? &net[cases[i].master] : NULL;
        net[LAN].pvid = net[2].pvid = cases[i].pvid;
        dev.fttr_fdb[0].vid12 = dev.l2_fdb_shadow[0].vid12 = cases[i].key;
        row.dev = &net[LAN];
        row.vid = cases[i].vid;
        rtnl_lock();
        rcu_read_lock();
        nnp_switchdev_event(&dev.switchdev_nb, SWITCHDEV_FDB_ADD_TO_DEVICE, &row);
        rcu_read_unlock();
        rtnl_unlock();
        assert(!queued && !adds && !dev.l2_fdb_q_len);
        assert(!dev.fttr_fdb[0].del_pending && dev.fttr_fdb[0].hw_installed);
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, cases[i].key) == 0x100);
        assert(sdt1 && sdt13 && !freed && dev.l2_fdb_shadow[0].active);
        assert(dev.l2_fdb_shadow[0].ifindex == FTTR && !dev.fttr_fdb[0].dirty);
    }

    /* DEL can still arrive after fttr0 has left br-lan. */
    seed();
    net[FTTR].master = NULL;
    dev.fttr_fdb[0].vid12 = dev.l2_fdb_shadow[0].vid12 = row.vid = expected_vid = 0;
#ifdef HAVE_MULTI_BRIDGE
    dev.l2_fdb_shadow[0].br_raw_vid = 0;
#endif
    rtnl_lock();
    rcu_read_lock();
    nnp_switchdev_event(&dev.switchdev_nb, SWITCHDEV_FDB_DEL_TO_DEVICE, &row);
    rcu_read_unlock();
    rtnl_unlock();
    assert(adds == 1 && !pending.is_add && !pending.br_ifindex);
    assert(pending.ifindex == FTTR && pending.hw_port == NNP_NNP_FTTR_UNI_PORT);
#ifdef HAVE_MULTI_BRIDGE
    assert(!queued && !dev.fttr_fdb[0].del_pending);
#else
    assert(queued && dev.fttr_fdb[0].del_pending);
#endif
    apply();
    assert(queued && dev.fttr_fdb[0].del_pending);
    sync_work();
    assert(!sdt1 && !sdt13 && freed == 1 && !dev.fttr_fdb[0].active);
}

#ifdef HAVE_MULTI_BRIDGE
static void deliver_fdb(unsigned long event)
{
    int before = adds;
    notify_fdb(event);
    assert(adds == before + 1);
    apply();
}

static void detached_fttr_cases(void)
{
    /* A stale untagged DEL must not retire a PVID that now owns key zero. */
    seed();
    net[FTTR].master = NULL;
    dev.fttr_fdb[0].vid12 = dev.l2_fdb_shadow[0].vid12 = row.vid = expected_vid = 0;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(!queued && !sdt1_attempts && !sdt13_attempts && !freed && sdt1 && sdt13);
    assert(!dev.fttr_fdb[0].del_pending && dev.l2_fdb_shadow[0].br_raw_vid == VID);

    /* Once detached, the same raw VID can mean either a tag or the old
     * port's PVID. Neither the notifier nor a mismatched DEL may guess. */
    for (int pvid = 0; pvid <= 1; ++pvid) {
        seed();
        net[FTTR].master = NULL;
        expected_vid = dev.fttr_fdb[0].vid12 = dev.l2_fdb_shadow[0].vid12 = pvid ? 0 : VID;
        row.vid = VID + 1;
        deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
        assert(!queued && !sdt1_attempts && !freed && sdt1 && sdt13);
        assert(!dev.fttr_fdb[0].del_pending && !dev.fttr_fdb[2].del_pending);
        row.vid = VID;
        notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
        assert(adds == 2 && !queued && !pending.br_ifindex && !pending.vid12);
        assert(!pending.is_add && pending.br_raw_vid == VID);
        apply();
        assert(queued && dev.fttr_fdb[0].del_pending && !sdt1 && sdt13 && freed == 1);
        sync_work();
        assert(!sdt13 && !dev.fttr_fdb[0].active && dev.fttr_fdb[2].hw_installed);
    }
}

static void primary_fttr_del_cases(void)
{
    /* An obsolete PVID DEL must not enqueue GEM withdrawal before SDT1
     * validates the raw bridge key, even on the primary FTTR port. */
    seed();
    net[FTTR].pvid = net[1].pvid = VID;
    dev.fttr_fdb[0].vid12 = dev.l2_fdb_shadow[0].vid12 = row.vid = expected_vid = 0;
    bridge_add();
    assert(l2_writes == 1 && !dev.l2_fdb_shadow[0].br_raw_vid);
    row.vid = VID;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(pending.br_ifindex == 1 && !pending.vid12 && pending.br_raw_vid == VID);
    assert(!queued && !dev.fttr_fdb[0].del_pending && !freed && sdt1 && sdt13);
    assert(!sdt1_attempts && !sdt13_attempts && dev.l2_fdb_shadow[0].active);
    row.vid = 0;
    notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(adds == 3 && !queued && !dev.fttr_fdb[0].del_pending);
    apply();
    assert(queued && dev.fttr_fdb[0].del_pending && !sdt1 && freed == 1);
    sync_work();
    assert(!sdt13 && !dev.fttr_fdb[0].active);

    /* A GEM may exist before the first SDT1 install. After detach, only
     * a raw zero DEL can identify such a binding unambiguously. */
    for (int detached = 0; detached <= 1; ++detached) {
        seed();
        dev.l2_fdb_shadow[0].active = dev.l2_fdb_shadow[0].has_stat = sdt1 = false;
        drv.l2_fdb_installed = 0;
        if (detached) {
            net[FTTR].master = NULL;
            dev.fttr_fdb[0].vid12 = expected_vid = 0;
            deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
            assert(!queued && !dev.fttr_fdb[0].del_pending && sdt13 && !sdt1_attempts);
            row.vid = 0;
        }
        deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
        assert(queued && dev.fttr_fdb[0].del_pending && !sdt1_attempts && !freed);
        sync_work();
        assert(!sdt13 && !dev.fttr_fdb[0].active);
    }
}

static void fttr_del_relearn_cases(void)
{
    /* A same-tick RX supersedes the queued DEL, including a refresh with
     * an unchanged GEM. A detached DEL gets the key from its shadow. */
    for (int detached = 0; detached <= 1; ++detached) {
        for (u16 gem = 0x100; gem <= 0x101; ++gem) {
            seed();
            if (detached)
                net[FTTR].master = NULL;
            notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
            assert(adds == 1 && !queued && !pending.is_add && pending.br_ifindex == !detached);
            assert(pending.br_raw_vid == VID && dev.fttr_fdb[0].last_jiffies == jiffies);
            nnp_fttr_learn_rx(&dev, sta, VID, gem);
            apply();
            assert(sdt1 && sdt13 && !freed && !sdt1_attempts && !sdt13_attempts);
            assert(dev.l2_fdb_shadow[0].active && dev.l2_fdb_shadow[0].has_stat);
            assert(!dev.fttr_fdb[0].del_pending && dev.fttr_fdb[0].last_jiffies == jiffies);
            assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == gem);
            assert(queued == (gem != 0x100) && dev.fttr_fdb[0].dirty == (gem != 0x100));
            if (queued) {
                sync_work();
                assert(gem_writes == 1 && programmed == gem && !dev.fttr_fdb[0].dirty);
                assert(sdt1 && sdt13 && !freed && !sdt1_attempts && !sdt13_attempts);
            }
        }
    }

    /* Two notifications can both be waiting by the time the worker
     * starts. Only the second DEL was issued after this RX. */
    seed();
    notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    struct nnp_l2_fdb_event first = pending;
    nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
    notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(adds == 2 && !queued);
    mutex_lock(&dev.base.datapath_lock);
    nnp_l2_fdb_apply_one_locked(&dev, &first);
    mutex_unlock(&dev.base.datapath_lock);
    assert(!queued && !freed && sdt1 && sdt13 && !dev.fttr_fdb[0].del_pending);
    apply();
    assert(queued && freed == 1 && !sdt1 && dev.fttr_fdb[0].del_pending);
    sync_work();
    assert(!sdt13 && !dev.fttr_fdb[0].active);

    /* Traffic for a different key cannot rescue the deleted binding. */
    seed();
    notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    nnp_fttr_learn_rx(&dev, other, VID, 0x102);
    nnp_fttr_learn_rx(&dev, sta, VID + 1, 0x103);
    apply();
    assert(queued && freed == 1 && !sdt1 && dev.fttr_fdb[0].del_pending);
    sync_work();
    assert(!sdt13 && !dev.fttr_fdb[0].active);
    assert(nnp_fttr_lookup_tx_gem(&dev, other, VID) == 0x102);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID + 1) == 0x103);

    /* The first learn may allocate a new GEM slot after the DEL. */
    seed();
    memset(&dev.l2_fdb_shadow[0], 0, sizeof(dev.l2_fdb_shadow[0]));
    memset(&dev.fttr_fdb[0], 0, sizeof(dev.fttr_fdb[0]));
    sdt1 = sdt13 = false;
    drv.l2_fdb_installed = 0;
    notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(adds == 1 && !queued);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
    apply();
    assert(queued && dev.fttr_fdb[0].dirty && !dev.fttr_fdb[0].del_pending);
    sync_work();
    assert(sdt1 && sdt13 && programmed == 0x101 && gem_writes == 1 && l2_writes == 1);
    assert(!sdt1_attempts && !sdt13_attempts && !freed);
}

static void bridge_age_cases(void)
{
    unsigned long start = jiffies;
    for (int moved_port = 0; moved_port <= 1; ++moved_port) {
        seed();
        rearms = refreshes = expires = 0;
        stat_pkts = 1;
        net[FTTR].pvid = net[1].pvid = VID;
        dev.fttr_fdb[0].vid12 = dev.l2_fdb_shadow[0].vid12 = expected_vid = 0;
        /* Only notify the bridge that owned the raw VID. A port can move
         * while the old hardware row still has valid statistics. */
        if (moved_port)
            net[FTTR].master = &net[2];
        nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
        assert(rearms == 1 && refreshes == !moved_port && !expires);
        assert(dev.l2_fdb_shadow[0].ext_learned && dev.l2_fdb_shadow[0].last_pkts == 1);
        jiffies = start + 300 * HZ;
        nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
        assert(rearms == 2 && !expires && !sdt1_attempts && !queued);
        ++jiffies;
        delete_fail = &sdt1;
        nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
        assert(rearms == 3 && !expires && sdt1_attempts == 1 && !freed && !queued);
        assert(dev.l2_fdb_shadow[0].active && dev.l2_fdb_shadow[0].has_stat && sdt1 && sdt13);
        delete_fail = NULL;
        nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
        assert(rearms == 4 && refreshes == !moved_port && expires == !moved_port);
        assert(sdt1_attempts == 2 && freed == 1 && !sdt1 && !dev.l2_fdb_shadow[0].active);
        assert(queued && dev.fttr_fdb[0].del_pending && sdt13 && !rcu);
        sync_work();
        assert(!sdt13 && !dev.fttr_fdb[0].active);
        jiffies = start;
    }
#ifdef NNP_L2_FLUSH_ATTEMPTS
    /* A retiring SDT1 row must neither refresh the bridge nor withdraw
     * its live SDT13 GEM. Only successful retirement requests replay. */
    seed();
    replay_jobs = rearms = refreshes = expires = 0;
    stat_pkts = 5;
    delete_fail = &sdt1;
    mutex_lock(&dev.base.datapath_lock);
    assert(!nnp_l2_fdb_drop_slot_locked(&dev, 0));
    mutex_unlock(&dev.base.datapath_lock);
    nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
    assert(rearms == 1 && !refreshes && !expires && !replay_jobs);
    assert(sdt1_attempts == 2 && !freed && sdt1 && sdt13 && !queued);
    delete_fail = NULL;
    nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
    assert(rearms == 2 && !refreshes && !expires && replay_jobs == 1);
    assert(sdt1_attempts == 3 && freed == 1 && !sdt1 && sdt13 && !queued);
    nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
    assert(rearms == 3 && replay_jobs == 1 && sdt1_attempts == 3 && !queued);
#endif
}

static void seed_secondary(void)
{
    seed();
    net[ETH] = (struct net_device){ .ifindex = ETH, .master = &net[2] };
    net[SUBIF] = (struct net_device){
        .ifindex = SUBIF, .master = &net[2], .real_dev = &net[ETH],
        .vlan_proto = htons(ETH_P_8021Q), .vlan_id = 23
    };
    dev.base.primary_ndev = &net[ETH];
    dev.base.primary_hw_port = 3;
    dev.l2_bridges[1].active = true;
    dev.l2_bridges[1].br_ifindex = 2;
    dev.l2_bridges[1].untagged_vid12 = NNP_L2_PSEUDO_VID_TOP;
    row.dev = &net[ETH];
}

#ifdef NNP_L2B_H_MAX_VLANS
static void pon_pvid_fttr_cases(void)
{
    /* Neither an unmapped pon.<vid> nor an excluded companion LAN port
     * on a mapped PON VLAN owns the same MAC's untagged FTTR binding. */
    for (int pon = 0; pon <= 1; ++pon) {
        seed_secondary();
        dev.fttr_fdb[0].vid12 = dev.l2_fdb_shadow[0].vid12 = expected_vid = 0;
        dev.l2_fdb_shadow[0].br_raw_vid = 0;
        net[1].pvid = VID;
        if (pon) {
            dev.base.has_pon_port = true;
            dev.base.pon_ndev = &net[ETH];
            dev.base.primary_ndev = net[ETH].master = NULL;
            dev.base.pon_hw_port = 6;
            row.dev = &net[SUBIF];
            row.dev->master = &net[1];
        } else {
            dev.base.comp_hw_port = 4;
            dev.l2b_h_vlans[0] = (typeof(dev.l2b_h_vlans[0])){
                .active = true, .br_ifindex = 1, .br_vid = VID,
                .pon_vid = 23, .lan_key_vid = 23, .untagged_lan_hp_mask = BIT_ULL(3)
            };
            row.dev = &net[LAN];
        }
        row.dev->pvid = VID;
        deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
        assert(pending.is_add && pending.br_ifindex == 1 && pending.vid12 == VID);
        assert(pending.is_pon == pon && pending.push_comp_0703 == !pon);
        assert(!l2_writes && !queued && !freed && !sdt1_attempts && !sdt13_attempts);
        assert(sdt1 && sdt13 && !dev.fttr_fdb[0].del_pending);
        assert(dev.l2_fdb_shadow[0].ifindex == FTTR && !dev.l2_fdb_shadow[0].vid12);
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, 0) == 0x100);
    }
}
#endif

static void bridge_owner_cases(void)
{
    seed_secondary();
    dev.l2_subif_sink_vid12 = 100;
    dev.mdb_shadow[0].active = true;
    dev.mdb_shadow[0].br_ifindex = 2;
    dev.mdb_shadow[0].vid12 = 101;
    mutex_lock(&dev.base.datapath_lock);
    assert(nnp_l2_bridge_vid_allowed_locked(&dev, 1, 0));
    assert(!nnp_l2_bridge_vid_allowed_locked(&dev, 2, 0));
    assert(!nnp_l2_bridge_vid_allowed_locked(&dev, 1, NNP_L2_PSEUDO_VID_TOP));
    assert(nnp_l2_bridge_vid_allowed_locked(&dev, 2, NNP_L2_PSEUDO_VID_TOP));
    assert(!nnp_l2_bridge_vid_allowed_locked(&dev, 1, 100));
    assert(!nnp_l2_bridge_vid_allowed_locked(&dev, 2, 100));
    assert(!nnp_l2_bridge_vid_allowed_locked(&dev, 1, 101));
    assert(nnp_l2_bridge_vid_allowed_locked(&dev, 2, 101));
    mutex_unlock(&dev.base.datapath_lock);

    /* Another active bridge cannot replace the primary FTTR destination
     * with a wired ADD or evict it through a local/non-wired ADD. */
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(pending.is_add && pending.br_ifindex == 2 && pending.vid12 == VID);
    row.dev = &net[2];
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(pending.any_port && !pending.is_add);
    net[LAN].master = &net[2];
    row.dev = &net[LAN];
    row.vid = 0;
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(pending.push_comp_0703 && pending.is_add);
    assert(!l2_writes && !queued && !freed && !sdt1_attempts && !sdt13_attempts);
    assert(sdt1 && sdt13 && !dev.fttr_fdb[0].del_pending);
    assert(dev.l2_fdb_shadow[0].ifindex == FTTR && dev.l2_fdb_shadow[0].br_ifindex == 1);

    /* A secondary SDT1 owner survives primary Wi-Fi takeover, including
     * the no-match fallback when another MAC already owns this VID. */
    for (int match = 0; match <= 1; ++match) {
        seed_secondary();
        dev.l2_fdb_shadow[0].br_ifindex = 2;
        dev.l2_fdb_shadow[0].ifindex = ETH;
        dev.l2_fdb_shadow[0].hw_port = dev.base.primary_hw_port;
        if (!match)
            ether_addr_copy(dev.l2_fdb_shadow[0].dmac, other);
        mutex_lock(&dev.base.datapath_lock);
        assert(nnp_wifi_fdb_takeover_locked(&dev, sta, VID) == 0);
        mutex_unlock(&dev.base.datapath_lock);
        assert(!sdt1_attempts && sdt13_attempts == 1 && sdt1 && !sdt13 && !freed);
        assert(dev.l2_fdb_shadow[0].active && !dev.fttr_fdb[0].active);
    }
}

#ifdef NNP_L2_FLUSH_ATTEMPTS
static void retry_wired_delete(bool detached, bool replace)
{
    seed_secondary();
    memset(&dev.l2_fdb_shadow[0], 0, sizeof(dev.l2_fdb_shadow[0]));
    sdt1 = false;
    expected_vid = NNP_L2_PSEUDO_VID_TOP;
    net[ETH].pvid = net[2].pvid = VID;
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(sdt1 && dev.l2_fdb_shadow[0].has_stat && !dev.l2_fdb_shadow[0].ext_learned);
    if (detached)
        net[ETH].master = NULL;
    replay_jobs = rearms = refreshes = expires = 0;
    delete_fail = &sdt1;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(sdt1_attempts == 1 && !freed && sdt1 && dev.l2_flush_pending);
    stat_pkts = 3;
    nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
    assert(sdt1_attempts == 2 && !freed && !replay_jobs && !refreshes && !expires);
    delete_fail = NULL;
    if (replace) {
        net[ETH].master = &net[2];
        deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
        assert(!dev.l2_fdb_shadow[0].flush_failures && sdt1);
        stat_pkts = dev.l2_fdb_shadow[0].last_pkts;
    }
    nnp_l2_fdb_age_work_fn(&dev.l2_fdb_age_work.work);
    assert(rearms == 2 && replay_jobs == 1 && !refreshes && !expires);
    assert(sdt1_attempts == (replace ? 2U : 3U) && freed == !replace);
    assert(sdt1 == replace && dev.l2_fdb_shadow[0].active == replace);
    assert(!dev.l2_flush_pending && sdt13 && !queued && !rcu);
}
#endif

static void secondary_vid_cases(void)
{
    seed_secondary();
    memset(&dev.l2_fdb_shadow[0], 0, sizeof(dev.l2_fdb_shadow[0]));
    sdt1 = false;
    net[ETH].pvid = net[2].pvid = VID;
    expected_vid = NNP_L2_PSEUDO_VID_TOP;
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(pending.br_ifindex == 2 && !pending.vid12 && pending.br_raw_vid == VID);
    assert(sdt1 && l2_writes == 1 && !queued && !dev.fttr_fdb[0].del_pending);
    assert(dev.l2_fdb_shadow[0].has_stat && dev.l2_fdb_shadow[0].vid12 == expected_vid);
    assert(dev.l2_fdb_shadow[0].br_raw_vid == VID && dev.l2_fdb_shadow[0].ifindex == ETH);
    assert(dev.l2_fdb_shadow[0].br_ifindex == 2);

    /* Same hardware key, different Linux bridge key. */
    dev.l2_fdb_shadow[0].ext_learned = true;
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(l2_writes == 2 && dev.l2_fdb_shadow[0].ext_learned);
    row.vid = 0;
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(l2_writes == 3 && !dev.l2_fdb_shadow[0].ext_learned);
    assert(!dev.l2_fdb_shadow[0].br_raw_vid && dev.l2_fdb_shadow[0].vid12 == expected_vid);
    /* A delayed DEL for the old PVID still resolves to the same hardware
     * key on the same live port. The newer untagged row owns that key. */
    row.vid = VID;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(pending.br_ifindex == 2 && pending.br_raw_vid == VID && !pending.vid12);
    assert(!sdt1_attempts && !freed && sdt1 && dev.l2_fdb_shadow[0].active);
    net[ETH].master = NULL;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(!sdt1_attempts && !freed && sdt1);
    row.vid = 0;
    delete_fail = &sdt1;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(sdt1_attempts == 1 && !freed && sdt1 && dev.l2_fdb_shadow[0].active);
    delete_fail = NULL;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(sdt1_attempts == 2 && freed == 1 && !sdt1 && !dev.l2_fdb_shadow[0].active);
    assert(!queued && sdt13 && !dev.fttr_fdb[0].del_pending);
}

static void subif_cases(void)
{
    seed_secondary();
    net[ETH].master = NULL;
    row.dev = &net[SUBIF];
    net[SUBIF].real_dev = &net[LAN];
    assert(!nnp_owns_wired_lan_netdev_ex(&dev.base, row.dev, NULL, NULL));
    net[SUBIF].real_dev = &net[ETH];
    assert(!nnp_owns_wired_lan_netdev(&dev.base, row.dev, NULL));
    dev.l2_bridges[1].subif_only = true;
    dev.l2_bridges[1].untagged_vid12 = expected_vid = 23;
    memset(&dev.l2_fdb_shadow[0], 0, sizeof(dev.l2_fdb_shadow[0]));
    sdt1 = false;
    /* A tagged bridge entry on a VLAN subinterface would add a second tag. */
    notify_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(!adds && !queued);
    row.vid = 0;
    net[SUBIF].vlan_id = 24;
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(pending.subif_vid == 24 && !l2_writes && !sdt1);
    net[SUBIF].vlan_id = 23;
    deliver_fdb(SWITCHDEV_FDB_ADD_TO_DEVICE);
    assert(pending.subif_vid == 23 && !pending.vid12 && sdt1 && l2_writes == 1);
    assert(dev.l2_fdb_shadow[0].vid12 == 23 && !dev.l2_fdb_shadow[0].br_raw_vid);
    assert(dev.l2_fdb_shadow[0].ifindex == SUBIF && dev.l2_fdb_shadow[0].br_ifindex == 2);
    net[SUBIF].master = NULL;
    row.vid = VID;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(pending.subif_vid == 23 && pending.br_raw_vid == VID && !pending.br_ifindex);
    assert(!sdt1_attempts && !freed && sdt1 && dev.l2_fdb_shadow[0].active);
    row.vid = 0;
    net[SUBIF].vlan_id = 24;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(!sdt1_attempts && !freed && sdt1);
    net[SUBIF].vlan_id = 23;
    deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(sdt1_attempts == 1 && freed == 1 && !sdt1 && sdt13 && !queued);
}
#endif

static void companion_cases(void)
{
    /* A 0x0703 LAN ADD may beat the old FTTR withdrawal or the roam ioctl.
     * Exercise both the shared primary port and a separate companion port.
     */
    for (int split = 0; split < 2; ++split) {
        seed();
        dev.base.comp_hw_port = split ? 4 : 0;
        row.dev = &net[LAN];
        rtnl_lock();
        rcu_read_lock();
        nnp_switchdev_event(&dev.switchdev_nb, SWITCHDEV_FDB_ADD_TO_DEVICE, &row);
        rcu_read_unlock();
        rtnl_unlock();
        assert(queued && adds == 1 && pending.is_add && pending.push_comp_0703);
        assert(pending.ifindex == LAN && pending.hw_port == (split ? 4 : 5));
        apply();
        assert(sdt1 && sdt13 && !freed && dev.l2_fdb_shadow[0].ifindex == LAN);
        if (split)
            assert(roam(LAN) == 1);
        sync_work();
        if (!split)
            assert(roam(LAN) == 0);
        assert(sdt1 && !sdt13 && !freed && dev.l2_fdb_shadow[0].has_stat);
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == NNP_NNP_FTTR_BC_GEM_ID);

        /* The same station returns through FTTR. Do not inherit the LAN tag. */
        row.dev = &net[FTTR];
        nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
        sync_work();
        assert(sdt13 && programmed == 0x101 && walks == 1 && adds == 1);
        /* A replay must not steal the LAN destination. A live ADD may move it. */
        assert(l2_writes == 1 && dev.l2_fdb_shadow[0].ifindex == LAN);
        bridge_add();
        assert(l2_writes == 2 && adds == 2);
        assert(sdt1 && !freed && dev.l2_fdb_shadow[0].ifindex == FTTR);
        assert(dev.l2_fdb_shadow[0].hw_port == NNP_NNP_FTTR_UNI_PORT);
    }
}

static void replay_cases(void)
{
    DECLARE_BITMAP(batch, NNP_FTTR_FDB_MAX) = {0};
    __set_bit(0, batch);
    seed();
    assert(roam(FTTR) == 2);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
    sync_work();
    assert(walks == 1 && !adds && sdt13 && programmed == 0x100 && sdt1);
    assert(!dev.fttr_fdb[0].dirty && dev.fttr_fdb[0].hw_installed);
    assert(l2_writes == 1 && dev.l2_fdb_shadow[0].ifindex == FTTR);
    /* A change to the GEM alone does not need a second bridge walk. */
    nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
    sync_work();
    assert(sdt13 && programmed == 0x101 && walks == 1 && l2_writes == 1);

    /* The key may change again while switchdev's ADD waits for the worker. */
    seed();
    rtnl_lock();
    rcu_read_lock();
    nnp_switchdev_event(&dev.switchdev_nb, SWITCHDEV_FDB_ADD_TO_DEVICE, &row);
    rcu_read_unlock();
    rtnl_unlock();
    assert(adds == 1 && pending.ifindex == FTTR && !pending.push_comp_0703);
    sdt1 = dev.l2_fdb_shadow[0].active = false;
    dev.fttr_fdb[0].del_pending = true;
    apply();
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(!sdt1 && !walks);
    dev.fttr_fdb[0].del_pending = false;
    dev.fttr_fdb[0].dirty = true;
    apply();
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(!sdt1 && !walks);
    dev.fttr_fdb[0].dirty = false;
    /* A queued ADD must still refer to the forwarding port on this bridge. */
    net[FTTR].stp = 0;
    apply();
    assert(dev.fttr_fdb[0].l2_pending && !dev.fttr_fdb[0].dirty);
    age_tick(false);
    net[FTTR].stp = BR_STATE_FORWARDING;
    net[FTTR].master = &net[2];
    apply();
    net[FTTR].master = &net[1];
    dev.base.companion_fttr_ndev = &net[LAN];
    apply();
    dev.base.companion_fttr_ndev = &net[FTTR];
    assert(!sdt1 && !l2_writes && !freed && !queued);
    apply();
    assert(sdt1 && dev.l2_fdb_shadow[0].active && dev.l2_fdb_shadow[0].ifindex == FTTR);
    assert(!dev.fttr_fdb[0].l2_pending);
    age_tick(false);

    /* A change in STP state during replay must defer only the SDT1 write. */
    seed();
    sdt1 = dev.l2_fdb_shadow[0].active = false;
    block_after_walk = true;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(walks == 1 && !sdt1 && !l2_writes && !freed && !queued);
    assert(dev.fttr_fdb[0].l2_pending && !dev.fttr_fdb[0].dirty);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
    age_tick(false);
    block_after_walk = false;
    net[FTTR].stp = BR_STATE_FORWARDING;
    age_tick(true);
    sync_work();
    assert(sdt1 && walks == 2 && !gem_writes && !dev.fttr_fdb[0].l2_pending);
    age_tick(false);

    /* A blocked port before the walk needs the same recovery without a new ADD. */
    seed();
    sdt1 = dev.l2_fdb_shadow[0].active = false;
    net[FTTR].stp = 0;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(!walks && dev.fttr_fdb[0].l2_pending);
    age_tick(false);
    net[FTTR].stp = BR_STATE_FORWARDING;
    net[FTTR].master = &net[2];
    age_tick(false);
    net[FTTR].master = &net[1];
    age_tick(true);
    sync_work();
    assert(sdt1 && walks == 1 && !gem_writes && !dev.fttr_fdb[0].l2_pending);
    age_tick(false);

    /* Allocation failures must retry without another bridge ADD or RX. */
    seed();
    sdt1 = dev.l2_fdb_shadow[0].active = false;
    fail_alloc = true;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(dev.fttr_fdb[0].l2_pending && !dev.fttr_fdb[0].dirty);
    assert(!dev.fttr_fdb[1].l2_pending && !dev.fttr_fdb[2].l2_pending);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
    assert(!queued);
    age_tick(true);
    sync_work();
    assert(!walks && !allocated && !l2_writes && !sdt1 && dev.fttr_fdb[0].l2_pending);
    fail_alloc = false;
    age_tick(true);
    sync_work();
    assert(walks == 1 && sdt1 && l2_writes == 1 && !dev.fttr_fdb[0].dirty);
    assert(!gem_writes && !dev.fttr_fdb[0].l2_pending);
    age_tick(false);

    /* Only the exact dynamic bridge entry in this learned batch may replay. */
    seed();
    sdt1 = dev.l2_fdb_shadow[0].active = false;
    net[FTTR].stp = 0;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    net[FTTR].stp = BR_STATE_FORWARDING;
    dev.l2_br_ifindex = 2;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(!walks && !allocated);
    dev.l2_br_ifindex = 1;
    /* Conflicting rows veto a match from the same replay snapshot. */
    conflict = row;
    conflict.is_local = true;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    conflict.is_local = false;
    conflict.dev = &net[LAN];
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    conflict.dev = NULL;
    row.dev = &net[LAN];
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    row.dev = &net[FTTR];
    row.is_local = true;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    row.is_local = false;
    row.addr = other;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    row.addr = sta;
    row.vid = VID + 1;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    row.vid = VID;
    dev.fttr_up_hw_active = false;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    dev.fttr_up_hw_active = true;
    dev.fttr_onu_mask_set = true;
    dev.fttr_onu_mask = BIT(1);
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    dev.fttr_onu_mask = BIT(0);
    ether_addr_copy(dev.fttr_fdb[0].mac, other);
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(!sdt1 && !adds && !l2_writes && !allocated);

    /* A PVID bridge record is keyed as untagged in both SDTs. */
    ether_addr_copy(dev.fttr_fdb[0].mac, sta);
    net[1].pvid = net[FTTR].pvid = VID;
    dev.fttr_fdb[0].vid12 = 0;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(sdt1 && l2_writes == 1 && dev.l2_fdb_shadow[0].vid12 == 0);
#ifdef HAVE_MULTI_BRIDGE
    assert(dev.l2_fdb_shadow[0].br_ifindex == 1 && dev.l2_fdb_shadow[0].br_raw_vid == VID);
#endif
    net[1].pvid = net[FTTR].pvid = 0;

    /* A newer GEM arrives during SDT13 programming. Only it can replay. */
    seed();
    assert(roam(FTTR) == 2);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
    change_gem = true;
    sync_work();
    assert(!sdt13 && !sdt1 && !adds && dev.fttr_fdb[0].dirty);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == 0x101);
    change_gem = false;
    sync_work();
    assert(!adds && l2_writes == 1 && sdt13 && programmed == 0x101);
    assert(sdt1);

    seed();
    nnp_fttr_fdb_evict_mac(&dev, sta, VID);
    dev.l2_fdb_shadow[0].ifindex = LAN;
    dev.l2_fdb_shadow[0].hw_port = 5;
    sync_work();
    assert(!sdt13 && sdt1 && !freed && dev.l2_fdb_shadow[0].active);
}

static void l2_cases(void)
{
    /* A transient SDT1 error must replay the current GEM without another RX. */
    seed();
    assert(roam(FTTR) == 2);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
    fail_l2 = true;
    sync_work();
    assert(sdt13 && programmed == 0x101 && walks == 1 && l2_writes == 1);
    assert(!sdt1 && sdt13 && freed == 2 && !dev.l2_fdb_shadow[0].active);
    assert(dev.fttr_fdb[0].l2_pending && !dev.fttr_fdb[0].dirty);
    assert(!dev.fttr_fdb[1].l2_pending && !dev.fttr_fdb[2].l2_pending);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
    assert(!queued);
    fail_l2 = false;
    age_tick(true);
    sync_work();
    assert(walks == 2 && programmed == 0x101 && !dev.fttr_fdb[0].dirty);
    assert(sdt1 && l2_writes == 2 && dev.l2_fdb_shadow[0].active);
    assert(gem_writes == 1 && !dev.fttr_fdb[0].l2_pending);
    age_tick(false);

    /* A full SDT1 shadow admits an update, never a replacement of slot zero. */
    DECLARE_BITMAP(batch, NNP_FTTR_FDB_MAX) = {0};
    __set_bit(0, batch);
    __set_bit(1, batch);
    seed();
    dev.l2_fdb_shadow[0].ifindex = LAN;
    dev.l2_fdb_shadow[0].hw_port = 5;
    for (unsigned i = 1; i < ARRAY_SIZE(dev.l2_fdb_shadow); ++i) {
        dev.l2_fdb_shadow[i] = dev.l2_fdb_shadow[0];
        dev.l2_fdb_shadow[i].has_stat = false;
        dev.l2_fdb_shadow[i].vid12 = VID + i;
    }
    row.addr = other;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(!l2_writes && !freed && dev.l2_fdb_shadow[0].ifindex == LAN);
    assert(dev.l2_fdb_shadow[0].has_stat && ether_addr_equal(dev.l2_fdb_shadow[0].dmac, sta));
    assert(!dev.fttr_fdb[0].l2_pending && dev.fttr_fdb[1].l2_pending && !dev.fttr_fdb[2].l2_pending);
    nnp_fttr_learn_rx(&dev, other, VID, 0x102);
    assert(!dev.fttr_fdb[1].dirty && !queued);
    /* Keep both bridge destinations live in the second snapshot. Omitting
     * the pending key here would model an FDB age-out, not a full SDT1. */
    conflict = row;
    row.addr = sta;
    nnp_fttr_restore_l2_fdb_slots(&dev, batch);
    assert(walks == 2 && !l2_writes && dev.l2_fdb_shadow[0].ifindex == LAN);
    assert(dev.fttr_fdb[1].l2_pending && !dev.fttr_fdb[0].l2_pending);
    conflict.dev = NULL;
    bridge_add();
    assert(walks == 2 && l2_writes == 1 && !freed && dev.l2_fdb_shadow[0].ifindex == FTTR);

    /* Stay rate-limited while full. Retry the missed key after space opens. */
    row.addr = other;
    age_tick(true);
    sync_work();
    assert(walks == 3 && l2_writes == 1 && !freed && dev.fttr_fdb[1].l2_pending);
    assert(roam(FTTR) == 2 && freed == 1 && !sdt1);
    assert(!sdt13 && !other_sdt1 && other_sdt13);
    age_tick(true);
    sync_work();
    assert(walks == 4 && l2_writes == 2 && other_sdt1 && !dev.fttr_fdb[1].dirty);
    assert(!sdt1 && !sdt13 && other_sdt13);
    assert(!gem_writes && !dev.fttr_fdb[1].l2_pending);
    assert(dev.l2_fdb_shadow[0].active && ether_addr_equal(dev.l2_fdb_shadow[0].dmac, other));
    age_tick(false);

    /* A previously deferred key absent from the bridge must not reappear. */
    seed();
    dev.fttr_fdb[1].l2_pending = true;
    assert(ether_addr_equal(row.addr, sta));
    age_tick(true);
    sync_work();
    assert(walks == 1 && !l2_writes && !gem_writes);
    assert(!dev.fttr_fdb[1].l2_pending && !dev.fttr_fdb[1].dirty);
    age_tick(false);
}

static void defer_lan_move(bool blocked)
{
    seed();
    dev.l2_fdb_shadow[0].ifindex = LAN;
    dev.l2_fdb_shadow[0].hw_port = 5;
    if (blocked)
        net[FTTR].stp = 0;
    fail_l2 = !blocked;
    bridge_add();
    fail_l2 = false;
    assert(dev.l2_fdb_shadow[0].ifindex == LAN && !freed && l2_writes == !blocked);
    assert(dev.fttr_fdb[0].l2_pending && !dev.fttr_fdb[0].dirty && !queued);
    assert(dev.fttr_fdb[0].l2_move.ifindex == LAN && dev.fttr_fdb[0].l2_move.hw_port == 5);
}

static void deferred_move_cases(void)
{
    /* A real FTTR ADD failed to replace a wired destination. No new RX is needed. */
    defer_lan_move(false);
    age_tick(true);
    sync_work();
    assert(dev.l2_fdb_shadow[0].ifindex == FTTR && !dev.fttr_fdb[0].l2_pending);
    assert(l2_writes == 2 && !gem_writes && !freed && walks == 1 && adds == 1);
    age_tick(false);

    /* Neither STP nor another failure may turn this into an ordinary replay. */
    defer_lan_move(true);
    age_tick(false);
    net[FTTR].stp = BR_STATE_FORWARDING;
    fail_alloc = true;
    age_tick(true);
    sync_work();
    assert(!walks && !l2_writes && dev.fttr_fdb[0].l2_pending);
    fail_alloc = false;
    for (int i = 1; i <= 2; ++i) {
        fail_l2 = true;
        age_tick(true);
        sync_work();
        assert(dev.fttr_fdb[0].l2_pending && dev.l2_fdb_shadow[0].ifindex == LAN);
        nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
        assert(!queued && !freed && l2_writes == i);
    }
    fail_l2 = false;
    age_tick(true);
    sync_work();
    assert(dev.l2_fdb_shadow[0].ifindex == FTTR && !dev.fttr_fdb[0].l2_pending);
    assert(l2_writes == 3 && !gem_writes && !freed && walks == 3 && adds == 1);
    age_tick(false);

    /* The former owner or the current FDB view changed before the retry. */
    for (int i = 0; i < 5; ++i) {
        defer_lan_move(false);
        if (i == 0)
            dev.l2_fdb_shadow[0].ifindex = 7;
        if (i == 1)
            dev.l2_fdb_shadow[0].hw_port = 4;
        if (i == 2)
            net[LAN].master = &net[2];
        if (i == 3) {
            conflict = row;
            conflict.dev = &net[LAN];
        }
        if (i == 4)
            row.is_local = true;
        age_tick(true);
        sync_work();
        assert(!dev.fttr_fdb[0].l2_pending && dev.l2_fdb_shadow[0].ifindex != FTTR);
        assert(l2_writes == 1 && !gem_writes && !freed);
        age_tick(false);
    }

    /* A wired ADD cancels immediately. A port DEL validates the previous
     * wired owner under datapath_lock before cancelling the move. */
    for (int del = 0; del < 2; ++del) {
        defer_lan_move(false);
        if (!del)
            row.dev = &net[LAN];
        rtnl_lock();
        rcu_read_lock();
        nnp_switchdev_event(&dev.switchdev_nb,
                            del ? SWITCHDEV_FDB_DEL_TO_DEVICE : SWITCHDEV_FDB_ADD_TO_DEVICE,
                            &row);
        rcu_read_unlock();
        rtnl_unlock();
#ifdef HAVE_MULTI_BRIDGE
        if (del)
            assert(!queued && !dev.fttr_fdb[0].del_pending && dev.fttr_fdb[0].l2_pending);
        else
#endif
            assert(queued && dev.fttr_fdb[0].del_pending && !dev.fttr_fdb[0].l2_pending);
        apply();
        assert(queued && dev.fttr_fdb[0].del_pending && !dev.fttr_fdb[0].l2_pending);
        sync_work();
        assert(dev.l2_fdb_shadow[0].ifindex == LAN && sdt1 && !sdt13 && !freed);
        age_tick(false);
    }

#ifdef HAVE_MULTI_BRIDGE
    /* A refresh keeps the pending move alive even when the old LAN
     * destination still matches the queued FTTR DEL. */
    defer_lan_move(false);
    notify_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
    assert(adds == 2 && !queued);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
    apply();
    assert(!queued && !dev.fttr_fdb[0].del_pending && dev.fttr_fdb[0].l2_pending);
    assert(sdt1 && sdt13 && !freed && dev.l2_fdb_shadow[0].ifindex == LAN);
    age_tick(true);
    sync_work();
    assert(dev.l2_fdb_shadow[0].ifindex == FTTR && !dev.fttr_fdb[0].l2_pending);
    assert(!gem_writes && l2_writes == 2 && !freed);

    /* A different LAN owner or a superseded move cannot authorize GEM retirement. */
    for (int changed = 0; changed < 3; ++changed) {
        defer_lan_move(false);
        if (changed == 0)
            dev.l2_fdb_shadow[0].ifindex = 7;
        else if (changed == 1)
            dev.l2_fdb_shadow[0].hw_port = 4;
        else
            dev.fttr_fdb[0].l2_pending = false;
        deliver_fdb(SWITCHDEV_FDB_DEL_TO_DEVICE);
        assert(!queued && !dev.fttr_fdb[0].del_pending && !sdt1_attempts && !sdt13_attempts);
        assert(sdt1 && sdt13 && !freed && dev.fttr_fdb[0].l2_pending == (changed != 2));
    }
#endif

    /* A new GEM cannot inherit permission to take over an existing LAN entry. */
    defer_lan_move(false);
    nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
    assert(!dev.fttr_fdb[0].l2_pending && dev.fttr_fdb[0].dirty);
    sync_work();
    assert(dev.l2_fdb_shadow[0].ifindex == LAN && l2_writes == 1 && gem_writes == 1);
    age_tick(false);

    /* Revocation marks the binding dirty. Reauthorization is a new install. */
    defer_lan_move(false);
    dev.fttr_onu_mask_set = true;
    dev.fttr_onu_mask = BIT(1);
    dev.fttr_fdb[0].dirty = true;
    age_tick(true);
    sync_work();
    assert(!sdt13 && sdt1 && !dev.fttr_fdb[0].l2_pending);
    age_tick(false);
    dev.fttr_onu_mask = BIT(0);
    age_tick(true);
    sync_work();
    assert(sdt13 && dev.l2_fdb_shadow[0].ifindex == LAN && l2_writes == 1 && !freed);
    age_tick(false);
}

static void reject_reserved_vid(const u8 *fresh)
{
    nnp_fttr_learn_rx(&dev, fresh, 0x0fff, 0x101);
    nnp_fttr_learn_rx(&dev, fresh, 0xffff, 0x101);
    assert(!queued && !dev.fttr_fdb[0].del_pending);
    assert(nnp_fttr_lookup_tx_gem(&dev, fresh, 0x0fff) == NNP_NNP_FTTR_BC_GEM_ID);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == 0x100);
}

static void invalidate_cases(void)
{
    struct zte_npu_mesh_roam_req req = { .vid = VID };
    ether_addr_copy(req.sta_mac, sta);

    /* Even with no firmware, the CPU must stop selecting a stale GEM. */
    seed();
    drv.fw_loaded = false;
    assert(!nnp_ctl_mesh_roam(&ctl, &req));
    assert(!req.flushed_fdb && !req.flushed_flows && !freed && !queued && !resync);
    assert(sdt13 && sdt1 && !dev.fttr_fdb[0].active);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == NNP_NNP_FTTR_BC_GEM_ID);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID + 1) == 0x103);
    assert(nnp_fttr_lookup_tx_gem(&dev, other, VID) == 0x102);

    /* VID 0 invalidates every VLAN for this MAC. Exercise both bitmap
     * words and more than eight hardware bindings without touching other.
     */
    seed();
    req.vid = 0;
    wildcard = true;
    sdt1 = dev.l2_fdb_shadow[0].active = false;
    for (unsigned i = 0; i < NNP_FTTR_FDB_MAX; ++i) {
        if (i == 1)
            continue;
        dev.fttr_fdb[i] = dev.fttr_fdb[0];
        dev.fttr_fdb[i].vid12 = i;
        tagged[i] = true;
    }
    assert(!nnp_ctl_mesh_roam(&ctl, &req));
    assert(req.flushed_fdb == NNP_FTTR_FDB_MAX - 1 && !queued);
    assert(req.flushed_flows == 1 && resync == 1 && moved == -1);
    for (unsigned i = 0; i < NNP_FTTR_FDB_MAX; ++i)
        assert(!tagged[i] && dev.fttr_fdb[i].active == (i == 1));
    assert(nnp_fttr_lookup_tx_gem(&dev, other, VID) == 0x102);
    assert(!dev.base.datapath_lock && !dev.fttr_fdb_lock && !g_nnp_ctl_lock && !rcu);

    /* A fresh RX for every retired VLAN cannot extend the original snapshot. */
    seed();
    wildcard = late_rx = true;
    for (unsigned i = 0; i < NNP_FTTR_FDB_MAX; ++i) {
        dev.fttr_fdb[i] = dev.fttr_fdb[0];
        dev.fttr_fdb[i].vid12 = i;
        tagged[i] = true;
    }
    assert(!nnp_ctl_mesh_roam(&ctl, &req));
    assert(req.flushed_fdb == NNP_FTTR_FDB_MAX && sdt13_attempts == NNP_FTTR_FDB_MAX);
    for (unsigned i = 0; i < NNP_FTTR_FDB_MAX; ++i)
        assert(!tagged[i] && dev.fttr_fdb[i].dirty && !dev.fttr_fdb[i].del_pending);
}

static void wifi_takeover_cases(void)
{
    /* Wi-Fi and roam use one withdrawal, with errno preserved for SDT12. */
    for (int i = 0; i < 3; ++i) {
        seed();
        delete_fail = i == 1 ? &sdt1 : i == 2 ? &sdt13 : NULL;
        mutex_lock(&dev.base.datapath_lock);
        int rc = nnp_wifi_fdb_takeover_locked(&dev, sta, VID);
        mutex_unlock(&dev.base.datapath_lock);
        assert(rc == (i ? -EIO : 0));
        assert(sdt1_attempts == 1 && sdt13_attempts == (i != 1));
        assert(sdt1 == (i == 1) && sdt13 == (i != 0));
        assert(dev.fttr_fdb[0].del_pending == (i != 0));
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID + 1) == 0x103);
        if (i) {
            delete_fail = NULL;
            sync_work();
        }
        assert(!sdt1 && !sdt13 && !dev.fttr_fdb[0].active && freed == 1);
        age_tick(false);
    }
    /* No software FTTR slot exists to carry a retry for a wired-only key. */
    seed();
    dev.fttr_fdb[0].active = sdt13 = false;
    delete_fail = &sdt1;
    mutex_lock(&dev.base.datapath_lock);
    assert(nnp_wifi_fdb_takeover_locked(&dev, sta, VID) == -EIO);
    mutex_unlock(&dev.base.datapath_lock);
    assert(!queued && sdt1_attempts == 1 && !sdt13_attempts && sdt1);
}

static void error_cases(void)
{
    seed();
    age_tick(false);
    memset(dev.fttr_fdb, 0, sizeof(dev.fttr_fdb));
    age_tick(false);

    /* Software-only bindings must retire even when the manifest lacks SDT13. */
    seed();
    drv.manifest = dev.fttr_up_hw_active = false;
    dev.fttr_fdb[0].hw_installed = sdt13 = false;
    assert(roam(FTTR) == 1 && !sdt1 && freed == 1 && !dev.fttr_fdb[0].active);
    age_tick(false);

    /* The identical errno on a supported table is still a real write error. */
    seed();
    unsupported_write = true;
    assert(roam(FTTR) == 1 && !sdt1 && sdt13 && freed == 1);
    sync_work();
    assert(dev.fttr_fdb[0].del_pending && sdt13 && !queued);
    unsupported_write = false;
    age_tick(true);
    sync_work();
    assert(!sdt13 && !dev.fttr_fdb[0].active);
    age_tick(false);

    /* Keep ownership and the statistic slot until hardware confirms deletion. */
    for (int i = 0; i < 2; ++i) {
        seed();
        delete_fail = i ? &sdt13 : &sdt1;
        assert(roam(FTTR) == (unsigned)i);
        assert(sdt13 && sdt1 == !i && freed == i);
        assert(dev.fttr_fdb[0].active && dev.fttr_fdb[0].del_pending && queued);
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == NNP_NNP_FTTR_BC_GEM_ID);
        sync_work();
        assert(sdt13 && sdt1 == !i && freed == i && dev.fttr_fdb[0].del_pending);
        delete_fail = NULL;
        age_tick(true);
        sync_work();
        assert(!sdt1 && !sdt13 && freed == 1 && !dev.fttr_fdb[0].active);
        age_tick(false);
    }

    /* A late RX or a periodic retry may not requeue during removal. */
    seed();
    dev.fttr_stopping = true;
    nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
    age_tick(false);
    assert(!queued && !dev.l2_fdb_q_lock);

    /* Both a port DEL and a local ADD retire the SDT1 destination. */
    for (int local = 0; local < 2; ++local) {
        seed();
        row.is_local = local;
        rtnl_lock();
        rcu_read_lock();
        nnp_switchdev_event(&dev.switchdev_nb,
                            local ? SWITCHDEV_FDB_ADD_TO_DEVICE : SWITCHDEV_FDB_DEL_TO_DEVICE,
                            &row);
        rcu_read_unlock();
        rtnl_unlock();
        assert(!pending.is_add && pending.any_port == local);
        delete_fail = &sdt1;
        apply();
        assert(sdt1 && !freed && dev.l2_fdb_shadow[0].active && dev.l2_fdb_shadow[0].has_stat);
        delete_fail = NULL;
        if (!local) {
            /* A newer LAN ADD has already replaced this port's entry. */
            dev.l2_fdb_shadow[0].hw_port = 5;
            apply();
            assert(sdt1 && !freed && dev.l2_fdb_shadow[0].active);
            dev.l2_fdb_shadow[0].hw_port = NNP_NNP_FTTR_UNI_PORT;
        }
        sdt1 = false; /* hardware now returns -ENOENT */
        apply();
        assert(freed == 1 && !dev.l2_fdb_shadow[0].active && !dev.l2_fdb_shadow[0].has_stat);
    }

    seed();
    nnp_fttr_learn_rx(&dev, sta, VID, 0x101);
    fail_upsert = true;
    delete_fail = &sdt1;
    sync_work();
    assert(sdt1 && sdt13 && dev.fttr_fdb[0].hw_installed && dev.fttr_fdb[0].dirty);
    /* A disabled uplink still needs to retire the old GEM. */
    delete_fail = NULL;
    dev.fttr_up_hw_active = false;
    age_tick(true);
    sync_work();
    assert(!sdt1 && !sdt13 && dev.fttr_fdb[0].dirty);
    age_tick(false);
    dev.fttr_up_hw_active = true;
    dev.fttr_onu_mask_set = true;
    dev.fttr_onu_mask = BIT(0);
    age_tick(false);
    dev.fttr_onu_mask = BIT(1);
    age_tick(true);
    sync_work();
    assert(!sdt13 && dev.fttr_fdb[0].dirty);
    fail_upsert = false;
    age_tick(true);
    sync_work();
    assert(sdt13 && !dev.fttr_fdb[0].dirty);
    age_tick(false);
    assert(sdt1);

    /* A full table retires its oldest owner before reusing the slot. */
    const u8 fresh[6] = {2, 0, 0, 0, 1, 1};
    seed();
    reject_reserved_vid(fresh);
    assert(!dev.fttr_fdb[3].active);
    dev.fttr_fdb[0].last_jiffies = 1;
    for (unsigned i = 3; i < NNP_FTTR_FDB_MAX; ++i) {
        dev.fttr_fdb[i] = dev.fttr_fdb[1];
        dev.fttr_fdb[i].mac[5] = (u8)i;
    }
    reject_reserved_vid(fresh);
    nnp_fttr_learn_rx(&dev, fresh, VID, 0x101);
    assert(queued && dev.fttr_fdb[0].del_pending && ether_addr_equal(dev.fttr_fdb[0].mac, sta));
    sync_work();
    assert(!sdt1 && !sdt13 && !dev.fttr_fdb[0].active);
    nnp_fttr_learn_rx(&dev, fresh, VID, 0x101);
    assert(dev.fttr_fdb[0].dirty && ether_addr_equal(dev.fttr_fdb[0].mac, fresh));
}
#endif

int main(void)
{
    net[1].ifindex = 1;
    net[2].ifindex = 2;
    net[FTTR].ifindex = FTTR;
    net[LAN].ifindex = LAN;
    for (unsigned gem = 0x100; gem <= 0x101; ++gem) {
        /* A late ioctl can arrive after the bridge and GEM installs. */
        seed();
        nnp_fttr_learn_rx(&dev, sta, VID, 0x100);
        assert(!queued);
        u32 removed = roam(FTTR);
        assert(!sdt13 && !sdt1 && freed == 1);
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == NNP_NNP_FTTR_BC_GEM_ID);
        assert(removed == 2);
        assert(!dev.fttr_fdb[0].hw_installed && !dev.l2_fdb_shadow[0].active);
        nnp_fttr_learn_rx(&dev, sta, VID, gem);
        assert(queued == 1 && dev.fttr_fdb[0].dirty && !dev.fttr_fdb[0].del_pending);
        assert(dev.fttr_fdb[0].onu_id == gem - 0x100U);
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == gem);
    }

    /* The old owner can already have queued removal or be awaiting install. */
    for (int del = 0; del < 2; ++del) {
        seed();
        dev.fttr_fdb[0].dirty = !del;
        dev.fttr_fdb[0].del_pending = del;
        dev.fttr_fdb[0].hw_installed = sdt13 = del;
        assert(roam(0) == 1U + del);
        assert(!sdt13 && !sdt1 && !dev.fttr_fdb[0].active);
        assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == NNP_NNP_FTTR_BC_GEM_ID);
    }

    /* A new LAN entry can precede the stale FTTR owner's notification. */
    seed();
    dev.l2_fdb_shadow[0].hw_port = 5;
    dev.l2_fdb_shadow[0].ifindex = LAN;
    assert(roam(LAN) == 1);
    assert(!sdt13 && sdt1 && !freed && dev.l2_fdb_shadow[0].active);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == NNP_NNP_FTTR_BC_GEM_ID);

    seed();
    dev.l2_fdb_shadow[0].hw_port = 5;
    dev.l2_fdb_shadow[0].ifindex = LAN;
    dev.l2_br_ifindex = 2;
    assert(roam(LAN) == 2 && !sdt1 && freed == 1);

    /* RX can acquire fttr_fdb_lock while the ioctl retires the SDT13 entry. */
    seed();
    late_rx = true;
    assert(roam(FTTR) == 2 && queued == 1);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == 0x101);
    assert(dev.fttr_fdb[0].dirty && !dev.fttr_fdb[0].hw_installed);

    seed();
    all = true;
    assert(roam(FTTR) == 0);
    assert(sdt13 && sdt1 && !freed && !queued);
    assert(nnp_fttr_lookup_tx_gem(&dev, sta, VID) == 0x100);
#ifdef HAVE_ROAM_WORKER
    companion_cases();
#ifdef HAVE_MULTI_BRIDGE
    secondary_vid_cases();
#ifdef NNP_L2_FLUSH_ATTEMPTS
    retry_wired_delete(false, false);
    retry_wired_delete(true, false);
    retry_wired_delete(false, true);
    retry_wired_delete(true, true);
#endif
    subif_cases();
    primary_fttr_del_cases();
    detached_fttr_cases();
    fttr_del_relearn_cases();
    bridge_age_cases();
    bridge_owner_cases();
#ifdef NNP_L2B_H_MAX_VLANS
    pon_pvid_fttr_cases();
    puts("PASS PON PVID isolation from untagged FTTR GEM and FDB");
#endif
    puts("PASS multi-bridge FDB ownership, stale DEL, ageing, raw VID, detached FTTR and VLAN subinterfaces");
#endif
    bridge_scope_cases();
    replay_cases();
    l2_cases();
    deferred_move_cases();
    invalidate_cases();
    wifi_takeover_cases();
    error_cases();
#endif
    puts("PASS FTTR late roam, same and changed GEM, pending work, VLAN and LAN isolation, 0x0703");
}
'''

with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    (path / 'test.c').write_text(harness, encoding='utf8')
    subprocess.run([os.getenv('CC', 'cc'), '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', 'test.c', '-o', 'test'], cwd=path, check=True)
    subprocess.run([str(path / 'test')], cwd=path, check=True)
