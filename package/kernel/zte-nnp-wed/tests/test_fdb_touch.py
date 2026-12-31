# SPDX-License-Identifier: GPL-2.0-only
"""Exercise a late WED station refresh after the bridge learns a new port."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path, help='path to zte-nnp-wed/src')
parser.add_argument('--patch', type=Path, help='ZTE bridge patch 369')
args = parser.parse_args()
src = args.source.resolve()


def function(text, signature):
    start = text.index(signature)
    return text[start:text.index('\n}', start) + 2] + '\n'


touch = function((src / 'zte_nnp_wed_flow.c').read_text(encoding='utf8'),
                 'int zte_nnp_wed_flow_fdb_touch(')
ops = (src / 'zte_nnp_wed_ops.c').read_text(encoding='utf8')
start = ops.index('if (cmd_id == MTK_WED_MSG_STA_FDB_TOUCH)')
command = ops[start:ops.index('\n\t}', start) + 3]
request = function((src / 'zte_nnp_woe_core.h').read_text(encoding='utf8'),
                   'struct zte_wed_sta_fdb_msg {')
if 'br_fdb_refresh_same_port_rcu(' in touch:
    patch = args.patch or (src.parents[3] / 'target/linux/zte/patches-7.3' /
                           '369-net-bridge-export-fdb-replay-and-stp-rcu.patch')
    diff = patch.read_text(encoding='utf8').split('+++ b/net/bridge/br_fdb.c\n', 1)[1]
    added = '\n'.join(line[1:] for line in diff.splitlines() if line.startswith('+'))
    refresh = function(added, 'int br_fdb_refresh_same_port_rcu(')
else:
    refresh = ''

harness = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint16_t __u16;
#define ETH_ALEN 6
#define BIT(i) (1UL << (i))
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define test_bit(i, bits) (*(bits) & BIT(i))
enum { BR_FDB_LOCAL, BR_FDB_STATIC, BR_FDB_ADDED_BY_USER, BR_FDB_LOCKED,
       BR_FDB_STICKY, BR_FDB_ADDED_BY_EXT_LEARN, BR_FDB_INACTIVE };
struct net_bridge { int id; } br0, br1;
struct net_bridge_port { struct net_bridge *br; } ap = {&br0}, fttr = {&br0};
struct net_device {
    struct net_bridge_port *port;
    struct net_bridge *master;
    u16 vlan, pvid;
} wifi = {.port = &ap}, bridge = {.master = &br0}, *upper = &bridge;
struct net_bridge_fdb_entry {
    struct net_bridge_port *dst;
    unsigned long flags, updated, used;
} entries[4096];
static const u8 phone[6] = {2, 0, 0, 0, 0, 1};
static bool in_rcu, detached, vlan_filter, pvid_error;
static unsigned int notifications, touches, pvid_reads;
static int nnp_result;
static unsigned long jiffies = 100;

#define NNP_WIFI_MAX_WCID 4096U
static struct zte_flow_sta {
    u8 mac[ETH_ALEN], mld_mac[ETH_ALEN];
    u8 valid, is_mlo;
    u16 bss_vid12;
} stations[NNP_WIFI_MAX_WCID];
static struct { bool lock; struct zte_flow_sta *sta; } g_flow = {.sta = stations};
#define spin_lock_bh(ptr) do { assert(!in_rcu && !*(ptr)); *(ptr) = true; } while (0)
#define spin_unlock_bh(ptr) do { assert(!in_rcu && *(ptr)); *(ptr) = false; } while (0)
#define ether_addr_equal(a, b) (assert(g_flow.lock), !memcmp((a), (b), ETH_ALEN))
#define is_valid_ether_addr(mac) (!((mac)[0] & 1) && memcmp(mac, (u8[6]){0}, 6))
#define netif_is_bridge_port(dev) ((dev)->port != NULL)
#define netif_is_bridge_master(dev) ((dev)->master != NULL)
#define is_vlan_dev(dev) ((dev)->vlan != 0)
#define vlan_dev_vlan_id(dev) ((dev)->vlan)
#define netdev_master_upper_dev_get_rcu(dev) (assert(in_rcu && (dev) == &wifi), upper)
#define br_vlan_enabled(dev) (assert(in_rcu && (dev) == &bridge), vlan_filter)
#define br_vlan_get_pvid_rcu(dev, vid) (assert(in_rcu), pvid_reads++, *(vid) = (dev)->pvid, pvid_error ? -1 : 0)
static void rcu_read_lock(void) { assert(!in_rcu && !g_flow.lock); in_rcu = true; }
static void rcu_read_unlock(void) { assert(in_rcu); in_rcu = false; }
static int nnp_wifi_l2_fdb_touch(const u8 *mac)
{
    assert(!in_rcu && !g_flow.lock && !memcmp(mac, phone, 6));
    touches++;
    return nnp_result;
}
'''
legacy = r'''
/* The old ADD_TO_BRIDGE notification moves an existing dynamic entry. */
struct switchdev_notifier_fdb_info {
    int info;
    const u8 *addr;
    u16 vid;
    bool added_by_user, offloaded;
};
#define call_switchdev_notifiers(event, dev, data, extack) \
    (entries[((struct switchdev_notifier_fdb_info *)(data))->vid].dst = (dev)->port)
'''
bridge = r'''
#define netdev_priv(dev) (assert(in_rcu), (dev)->master)
#define br_port_get_rcu(dev) (assert(in_rcu), detached ? NULL : (dev)->port)
#define RTM_NEWNEIGH 1
static struct net_bridge_fdb_entry *br_fdb_find_rcu(struct net_bridge *br, const u8 *mac, u16 vid)
{
    assert(in_rcu && br == &br0 && !memcmp(mac, phone, 6) && vid < 4096);
    return entries[vid].dst ? &entries[vid] : NULL;
}
static bool __fdb_mark_active(struct net_bridge_fdb_entry *f)
{
    bool inactive = test_bit(BR_FDB_INACTIVE, &f->flags);
    assert(in_rcu && f->updated == jiffies);
    f->flags &= ~BIT(BR_FDB_INACTIVE);
    return inactive;
}
static void fdb_notify(struct net_bridge *br, struct net_bridge_fdb_entry *f, int type, bool swdev)
{
    assert(in_rcu && br == &br0 && f->dst == &ap && type == RTM_NEWNEIGH && swdev);
    assert(!test_bit(BR_FDB_INACTIVE, &f->flags));
    notifications++;
}
'''
harness += (bridge + refresh if refresh else legacy) + touch + request + r''';

/* Exercise the real WED message branch, including its no-op return codes. */
enum { MTK_WED_MSG_STA_FDB_TOUCH = 1 };
struct counters { uint64_t fdb_touches, fdb_touch_moved; };
static int dispatch(struct counters *w, int cmd_id, void *data, int len)
{
''' + command + r'''
    return -EINVAL;
}

static int tick(struct net_device *dev)
{
    int err = zte_nnp_wed_flow_fdb_touch(1, phone, dev);
    assert(!in_rcu);
    return err;
}
static void reject(struct net_bridge_port *dst, unsigned long flags, int expected)
{
    entries[0] = (struct net_bridge_fdb_entry){dst, flags, 1, 2};
    int err = tick(&wifi);
    assert(entries[0].dst == dst && entries[0].flags == flags);
    assert(entries[0].updated == 1 && entries[0].used == 2);
    assert(err == expected && !touches && !notifications);
}
static void expect_vid(u16 wcid, u16 wanted, bool use_pvid)
{
    const u16 vids[] = {0, 24, 42};
    unsigned before = touches;
    for (unsigned i = 0; i < 3; i++)
        entries[vids[i]] = (struct net_bridge_fdb_entry){&ap, 0, 1, 2};
    pvid_reads = 0;
    assert(!zte_nnp_wed_flow_fdb_touch(wcid, phone, &wifi));
    assert(touches == before + 1 && !in_rcu && !g_flow.lock);
    for (unsigned i = 0; i < 3; i++)
        assert(entries[vids[i]].updated == (vids[i] == wanted ? jiffies : 1));
    assert(pvid_reads == (unsigned)use_pvid);
}

static void tagged_vlan(void)
{
    struct zte_flow_sta *s = &stations[1];
    s->valid = 1;
    memcpy(s->mac, phone, ETH_ALEN);
    s->bss_vid12 = 0xa000 | 42;
    wifi.pvid = 0;
    vlan_filter = true;
    expect_vid(1, 42, false);
    wifi.pvid = 24;
    expect_vid(1, 42, false);
    vlan_filter = false;
    expect_vid(1, 0, false);
    vlan_filter = true;

    /* The tagged entry moved. Do not refresh the still-local PVID instead. */
    entries[42].dst = &fttr;
    unsigned before = touches;
    assert(tick(&wifi) == -EXDEV && touches == before);
    assert(entries[42].updated == 1 && entries[24].updated == 1 && !pvid_reads);

    /* Ignore a reused index unless the link MAC or active MLD MAC matches. */
    s->mac[5]++;
    memcpy(s->mld_mac, phone, ETH_ALEN);
    expect_vid(1, 24, true);
    s->is_mlo = 1;
    expect_vid(1, 42, false);
    s->mld_mac[5]++;
    expect_vid(1, 24, true);
    wifi.pvid = 0;
    expect_vid(1, 0, true);
    wifi.pvid = 24;

    s->mac[5]--;
    s->valid = 0;
    expect_vid(1, 24, true);
    s->valid = 1;
    s->bss_vid12 = 0;
    expect_vid(1, 24, true);
    s->bss_vid12 = 42;
    stations[0] = stations[NNP_WIFI_MAX_WCID - 1] = *s;
    expect_vid(0, 24, true);
    expect_vid(NNP_WIFI_MAX_WCID - 1, 42, false);
    expect_vid(NNP_WIFI_MAX_WCID, 24, true);
    g_flow.sta = NULL;
    expect_vid(1, 24, true);
    g_flow.sta = stations;
}

int main(void)
{
    /* The old station's 15 s timer fires after the first frame on fttr0. */
    reject(&fttr, 0, -EXDEV);
    reject(&fttr, BIT(BR_FDB_ADDED_BY_EXT_LEARN), -EXDEV);
    for (unsigned i = BR_FDB_LOCAL; i <= BR_FDB_STICKY; i++)
        reject(&ap, BIT(i), -EPERM);
    detached = true;
    reject(&ap, 0, -ENOENT);
    detached = false;
    ap.br = &br1;
    reject(&ap, 0, -ENOENT);
    ap.br = &br0;
    upper = NULL;
    reject(&ap, 0, -ENOENT);
    upper = &wifi;
    reject(&ap, 0, -ENOENT);
    upper = &bridge;

    /* A genuine return on the AP permits refresh without changing ownership. */
    entries[0] = (struct net_bridge_fdb_entry){&fttr, 0, 1, 2};
    entries[0].dst = &ap;
    assert(!tick(&wifi) && touches == 1 && !notifications);
    assert(entries[0].dst == &ap && !entries[0].flags);
    assert(entries[0].updated == jiffies && entries[0].used == 2);

    /* The same MAC can have independent owners on VID 0, the PVID and a VLAN. */
    entries[0].dst = &fttr;
    wifi.pvid = 9;
    assert(tick(&wifi) == -EXDEV && touches == 1);
    vlan_filter = true;
    pvid_error = true;
    assert(tick(&wifi) == -EXDEV && touches == 1);
    pvid_error = false;
    /* An empty lookup must not allocate an entry or call the NNP. */
    nnp_result = -ENOMEM;
    assert(tick(&wifi) == -ENOENT && !entries[9].dst && !notifications && touches == 1);
    nnp_result = 0;
    assert(tick(&wifi) == -ENOENT && !entries[9].dst && !notifications && touches == 1);
    /* First learning now belongs to ingress, never the activity sample. */
    entries[9] = (struct net_bridge_fdb_entry){&ap, BIT(BR_FDB_ADDED_BY_EXT_LEARN) |
                                                   BIT(BR_FDB_INACTIVE), 1, 2};
    assert(!tick(&wifi) && entries[9].dst == &ap && notifications == 1 && touches == 2);
    assert(entries[9].updated == jiffies && entries[9].used == 2);
    wifi.vlan = 17;
    jiffies++;
    assert(!tick(&wifi) && notifications == 1 && touches == 3);
    assert(entries[9].updated == jiffies && entries[9].used == 2 && !entries[17].dst);
    assert(entries[9].flags == BIT(BR_FDB_ADDED_BY_EXT_LEARN));
    wifi.pvid = 17;
    entries[17] = (struct net_bridge_fdb_entry){&ap, BIT(BR_FDB_INACTIVE), jiffies, 3};
    assert(!tick(&wifi) && entries[17].flags == BIT(BR_FDB_INACTIVE) && notifications == 1);
    jiffies++;
    assert(!tick(&wifi) && entries[17].dst == &ap && notifications == 2 && touches == 5);
    assert(entries[0].dst == &fttr && entries[9].dst == &ap && entries[9].updated < jiffies);

    const u8 invalid[6] = {1};
    assert(zte_nnp_wed_flow_fdb_touch(1, invalid, &wifi) == -EINVAL);
    assert(zte_nnp_wed_flow_fdb_touch(1, NULL, &wifi) == -EINVAL && touches == 5);
    struct net_device standalone = {0};
    nnp_result = -ENOENT;
    assert(!tick(&standalone) && touches == 6);
    nnp_result = -EIO;
    assert(tick(NULL) == -EIO && touches == 7 && notifications == 2);

    struct counters w = {0};
    struct zte_wed_sta_fdb_msg req = {.wcid = 1, .ndev = &wifi};
    memcpy(req.mac, phone, sizeof(req.mac));
    const int cmd = MTK_WED_MSG_STA_FDB_TOUCH;
    assert(dispatch(&w, cmd, &req, sizeof(req) - 1) == -EINVAL);
    assert(dispatch(&w, cmd, NULL, sizeof(req)) == -EINVAL);
    assert(dispatch(NULL, cmd, &req, sizeof(req)) == -EINVAL);
    wifi.pvid = 0;
    assert(!dispatch(&w, cmd, &req, sizeof(req)) && w.fdb_touch_moved == 1);
    wifi.pvid = 24;
    assert(!dispatch(&w, cmd, &req, sizeof(req)) && !entries[24].dst);
    entries[24] = (struct net_bridge_fdb_entry){&ap, BIT(BR_FDB_STATIC), 1, 2};
    assert(!dispatch(&w, cmd, &req, sizeof(req)) && entries[24].updated == 1);
    assert(w.fdb_touch_moved == 1 && !w.fdb_touches && touches == 7);
    entries[24].flags = 0;
    nnp_result = -ENOMEM;
    assert(dispatch(&w, cmd, &req, sizeof(req)) == -ENOMEM && !w.fdb_touches);
    nnp_result = 0;
    assert(!dispatch(&w, cmd, &req, sizeof(req)));
    assert(w.fdb_touch_moved == 1 && w.fdb_touches == 1 && touches == 9);
    assert(!in_rcu && notifications == 2);
    tagged_vlan();
    assert(notifications == 2);
    puts("PASS WED FDB same-port refresh, roam, WCID tagged VLAN, PVID, MLO, protections, RCU and command counters");
}
'''

with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    (path / 'test.c').write_text(harness, encoding='utf8')
    subprocess.run([os.environ.get('CC', 'cc'), '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', *shlex.split(os.environ.get('CFLAGS', '')), 'test.c', '-o', 'test'],
                   cwd=path, check=True)
    subprocess.run([str(path / 'test')], cwd=path, check=True)
