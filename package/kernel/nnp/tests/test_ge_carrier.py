# SPDX-License-Identifier: GPL-2.0-only
"""Check direct GE carrier state at registration and on PHY changes."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path, help='path to package/kernel/nnp/src')
kmod = (parser.parse_args().source / 'nnp_kmod.c').read_text(encoding='utf8')


def function(signature):
    start = kmod.index(signature)
    return kmod[start:kmod.index('\n}', start) + 2] + '\n'


harness = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef uint8_t u8;
typedef uint32_t u32;
struct device_node { int unused; };
struct phy_device { bool link; int speed, duplex; };
struct nnp_netdev_priv {
    struct nnp_priv *core;
    u8 hw_port, mac_idx;
    bool is_primary_xmac;
};
struct net_device {
    struct nnp_netdev_priv priv;
    struct phy_device *phydev;
    bool carrier;
    int pcpu_stat_type;
    const int *netdev_ops, *ethtool_ops;
};
struct nnp_ge_subport {
    struct nnp_priv *priv;
    struct net_device *ndev;
    struct device_node *phy_np;
    u8 hw_port, mac_idx, phy_mode;
    bool active;
};
#define NNP_MAX_GE_PORTS 1
struct nnp_priv {
    struct nnp_ge_subport ge_ports[NNP_MAX_GE_PORTS];
    unsigned int ge_port_count;
};

static struct device_node ge, port, phy;
static struct net_device dev;
static const int nnp_netdev_ops, nnp_ethtool_ops;
static bool has_phy, fail_registration, mac_up;
static unsigned int registrations, frees, puts_phy, flushes;

#define of_get_child_by_name(...) (&ge)
#define of_device_is_available(n) ((n) == &ge)
#define for_each_available_child_of_node(n, p) for ((p) = &port; (p); (p) = NULL)
#define of_node_name_eq(n, name) ((n) == &port)
#define of_property_read_u32(n, key, v) (*(v) = 1U, 0)
#define of_property_read_string(...) (-ENOENT)
#define dev_valid_name(...) true
#define strscpy(...) ((void)0)
#define of_get_phy_mode(...) (-ENOENT)
#define PHY_INTERFACE_MODE_GMII 1
#define of_parse_phandle(...) (has_phy ? &phy : NULL)
#define of_node_put(n) ((void)(puts_phy += (n) == &phy))
#define alloc_etherdev(size) (&dev)
#define free_netdev(d) do { assert((d) == &dev); frees++; } while (0)
#define SET_NETDEV_DEV(...) ((void)0)
#define NETDEV_PCPU_STAT_TSTATS 1
#define eth_hw_addr_random(...) ((void)0)
#define nnp_setup_netdev_features(...) ((void)0)
#define netdev_priv(d) (&(d)->priv)
#define netif_carrier_off(d) ((d)->carrier = false)
#define netif_carrier_on(d) ((d)->carrier = true)
#define phy_get_pause(p, tx, rx) do { *(tx) = false; *(rx) = true; } while (0)
#define nnp_smac_link_up(core, idx, speed, duplex, pause) \
    do { assert((idx) == 1 && (speed) == 1000 && (duplex) && (pause)); mac_up = true; } while (0)
#define nnp_smac_link_down(core, idx) do { assert((idx) == 1); mac_up = false; } while (0)
#define nnp_flow_offload_flush_port(core, hp) do { assert((hp) == 2); flushes++; } while (0)

static int register_netdev(struct net_device *d)
{
    struct nnp_ge_subport *gp = &d->priv.core->ge_ports[0];
    assert(gp->ndev == d && gp->phy_np == (has_phy ? &phy : NULL));
    /* The netdev becomes visible here, before ndo_open attaches the PHY. */
    assert(!d->phydev && d->carrier == !has_phy);
    registrations++;
    return fail_registration ? -EIO : 0;
}
'''
harness += function('static int nnp_register_ge_ports(')
harness += function('static void nnp_ge_adjust_link(')
harness += r'''
static void check(bool with_phy, bool fail)
{
    struct nnp_priv priv = {0};
    struct nnp_ge_subport *gp = &priv.ge_ports[0];
    struct phy_device peer = { .link = true, .speed = 1000, .duplex = 1 };

    dev = (struct net_device){ .carrier = true };
    has_phy = with_phy;
    fail_registration = fail;
    registrations = frees = puts_phy = flushes = 0;
    mac_up = false;
    assert(nnp_register_ge_ports(&priv) == 0);
    assert(registrations == 1 && !mac_up && !flushes);
    if (fail) {
        assert(!priv.ge_port_count && !gp->active && !gp->phy_np && !gp->ndev);
        assert(frees == 1 && puts_phy == (unsigned int)with_phy);
        return;
    }
    assert(priv.ge_port_count == 1 && gp->active && !frees && !puts_phy);
    nnp_ge_adjust_link(&dev);
    assert(dev.carrier == !with_phy && !mac_up && !flushes);
    if (!with_phy)
        return;
    dev.phydev = &peer;
    nnp_ge_adjust_link(&dev);
    assert(dev.carrier && mac_up && !flushes);
    peer.link = false;
    nnp_ge_adjust_link(&dev);
    assert(!dev.carrier && !mac_up && flushes == 1);
    peer.link = true;
    nnp_ge_adjust_link(&dev);
    assert(dev.carrier && mac_up && flushes == 1);
}

int main(void)
{
    check(true, false);
    check(false, false);
    check(true, true);
    check(false, true);
    puts("PASS GE registration, no PHY, link changes and registration failure");
}
'''

with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    (path / 'test.c').write_text(harness, encoding='utf8')
    subprocess.run([*shlex.split(os.getenv('CC', 'cc')), '-std=gnu11', '-O2',
                    '-Wall', '-Wextra', '-Werror', 'test.c', '-o', 'test'],
                   cwd=path, check=True)
    subprocess.run([str(path / 'test')], cwd=path, check=True)
