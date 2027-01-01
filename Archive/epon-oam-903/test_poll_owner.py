# SPDX-License-Identifier: GPL-2.0-only
"""Check EPON OAM allocation and delivery against the active NAPI poll."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path, help='path to package/kernel/nnp/src')
src = parser.parse_args().source
mod = (src / 'nnp_kmod.c').read_text(encoding='utf8')
hdr = (src / 'nnp_pon_hw.h').read_text(encoding='utf8')
pon = (src / 'nnp_pon_hw.c').read_text(encoding='utf8')

start = mod.index('static int nnp_napi_poll_group(')
poll = mod[start:mod.index('\n}', start)]
assert re.search(r'nnp_pon_rx_ctrl_ingest\(\s*priv,\s*napi,\s*&cinfo,', poll)
assert 'napi_gro_receive(napi, skb);' in poll

# Compile the real declaration, definition signature and OAM handoff.
# The preceding OMCI ring operations are independent of NAPI ownership.
name = 'void nnp_pon_rx_ctrl_ingest('
decl = hdr[hdr.index(name):hdr.index(';', hdr.index(name)) + 1]
start = pon.index(name)
signature = pon[start:pon.index('\n{', start)]
handoff = pon[pon.index('if (info->kind == NNP_PON_RX_CTRL_EPON_OAM &&', start):
              pon.index('\n}', start)]
assert pon.index('if (!priv || !info || !payload', start) < pon.index('ring_len = info->wire_len;', start)
assert 'napi_gro_receive(' not in handoff
harness = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
typedef uint8_t u8;
typedef uint32_t u32;
enum { NET_IP_ALIGN = 2, NNP_PON_RX_CTRL_EPON_OAM = 1 };
struct napi_struct { unsigned group; };
struct net_device { bool running, tstats; unsigned bytes; };
struct nnp_pon_ctx { struct net_device *ndev; };
struct nnp_priv { struct napi_struct napi; struct nnp_pon_ctx *pon; };
struct nnp_pon_rx_ctrl_info { unsigned kind, wire_len; };
struct sk_buff { int protocol; };
static struct sk_buff packet;
static struct napi_struct *allocated;
static struct net_device *fallback;
static bool received;
static bool fail_alloc;
#define netif_running(d) ((d)->running)
#define skb_reserve(s, n) assert((s) == &packet && (n) == NET_IP_ALIGN)
#define skb_put_data(s, p, n) assert((s) == &packet && (p) && (n) == 64)
#define eth_type_trans(s, d) 0
#define dev_sw_netstats_rx_add(d, n) ((d)->bytes += (n))
static struct sk_buff *napi_alloc_skb(struct napi_struct *owner, unsigned size)
{
    assert(owner && !allocated && size == 64 + NET_IP_ALIGN);
    allocated = owner;
    return fail_alloc ? NULL : &packet;
}
static struct sk_buff *netdev_alloc_skb(struct net_device *dev, unsigned size)
{
    assert(dev && !allocated && !fallback && size == 64 + NET_IP_ALIGN);
    fallback = dev;
    return fail_alloc ? NULL : &packet;
}
static int netif_receive_skb(struct sk_buff *skb)
{
    assert(!received && skb == &packet);
    received = true;
    return 0;
}
''' + decl + '\n' + signature + r'''
{
    struct nnp_pon_ctx *pon = priv->pon;
    (void)raw_w1;
''' + handoff + r'''
}
static void check(struct nnp_priv *priv, struct napi_struct *owner,
                  bool running, bool fail)
{
    struct net_device dev = { .running = running, .tstats = true };
    struct nnp_pon_ctx pon = { .ndev = &dev };
    const struct nnp_pon_rx_ctrl_info info = { NNP_PON_RX_CTRL_EPON_OAM, 64 };
    const u8 data[64] = {0};
    priv->pon = &pon;
    allocated = NULL;
    fallback = NULL;
    received = false;
    fail_alloc = fail;
    nnp_pon_rx_ctrl_ingest(priv, owner, &info, data, 0);
    assert(allocated == (running ? owner : NULL));
    assert(fallback == (running && !owner ? &dev : NULL));
    assert(received == (running && !fail));
    assert(dev.bytes == (running && !fail ? 64U : 0U));
    priv->pon = NULL;
}
int main(void)
{
    struct nnp_priv priv = {0};
    struct napi_struct local = {1}, wifi = {2};
    struct napi_struct *groups[] = { &priv.napi, &local, &wifi, NULL };
    for (unsigned i = 0; i < 4; i++) {
        check(&priv, groups[i], true, false);
        check(&priv, groups[i], false, false);
        check(&priv, groups[i], true, true);
    }
    puts("PASS EPON OAM poll owner: 3 groups and no NAPI x (up, down, allocation failure)");
}
'''

with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    (path / 'test.c').write_text(harness, encoding='utf8')
    subprocess.run([os.getenv('CC', 'cc'), '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', 'test.c', '-o', 'test'], cwd=path, check=True)
    subprocess.run([str(path / 'test')], cwd=path, check=True)
