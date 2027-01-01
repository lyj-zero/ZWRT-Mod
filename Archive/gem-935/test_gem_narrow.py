# SPDX-License-Identifier: GPL-2.0-only
"""Offline comparison of the upstream 64c064e522 PON selectors and a candidate.

CC=gcc python3 -B test_gem_narrow.py BASE_SRC --candidate NEW_SRC \
    --extra nnp_pon_unique_untagged_gem --strict
BASE_SRC must be an unmodified package/kernel/nnp/src for 64c064e522.
Candidate files override it individually. --extra accepts a static helper
name or a path to a C snippet. Only --strict enforces the new policy on the
candidate. Explicit untagged lookup uses 0xfffe only after normalization.
Unknown VID 0 and ambiguous flows must match the upstream observations.
"""
import argparse
import collections
import hashlib
import itertools
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

if not __debug__ or sys.platform != "linux":
    raise SystemExit("Use a Linux build host with assertions enabled.")
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("src", type=Path)
parser.add_argument("--candidate", type=Path)
parser.add_argument("--extra", action="append", default=[])
parser.add_argument("--strict", action="store_true")
parser.add_argument("--verbose", action="store_true")
args = parser.parse_args()
if not args.candidate and (args.strict or args.extra):
    parser.error("--strict/--extra require --candidate")
src = args.src.resolve(strict=True)


def part(text, start, end="\n}"):
    i = text.index(start)
    return text[i:text.index(end, i) + len(end)] + "\n"





def build_harness(variant, base):
    def read(name):
        path = base / name
        if not path.exists():
            path = src / name
        return path.read_text(encoding="utf8")
    hw, head, api, pon = map(read, ("nnp_pon_hw.c", "nnp_pon_hw.h",
                                    "nnp_pon_uapi.c", "nnp_pon.c"))
    finish = part(hw, "void nnp_pon_hw_finish_datapath(")
    if variant != "candidate":
        assert hashlib.sha256(finish.encode()).hexdigest() == (
            "c75429254d58dc2a40da5b6a817b091df13c3c17b70fb78c1679494a903d49e0"
        ), "Use the unmodified upstream 64c064e522 source as BASE_SRC."
    extra = ""
    if variant == "candidate":
        for arg in args.extra:
            if Path(arg).is_file():
                extra += Path(arg).read_text(encoding="utf8") + "\n"
            else:
                assert re.fullmatch(r"[a-zA-Z_]\w*", arg), arg
                defs = re.findall(r"(?ms)^static [^\n]*?\b" + arg +
                                  r"\s*\([^;{}]*?\)\s*\{.*?^\}", hw + "\n" + api + "\n" + pon)
                assert len(defs) == 1, (arg, len(defs))
                extra += defs[0] + "\n"
    harness = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "zte_pon_uapi.h"
#include "nnp_pon.h"

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
'''
    for name in ("NNP_PON_MAX_TCONTS", "NNP_PON_MAX_GEMS"):
        harness += part(head, "#define " + name, "\n")
    for name in ("nnp_pon_tcont_cfg", "nnp_pon_gem_cfg"):
        harness += part(head, "struct " + name + " {", "\n};")
    harness += r'''
struct nnp_priv { struct nnp_pon_ctx *pon; bool pon_has_vlan_rewrite, has_pon_port; };
struct nnp_pon_ctx {
    struct nnp_priv *core;
    u8 *pon_base;
    u8 epon_llid_idx;
    u16 epon_assigned_llid;
    bool disabled, emergency_stop;
    unsigned lock;
    void *ndev;
    bool mac_initialized, data_tx_enabled, untagged_bridge_pass, service_ready;
    u8 pon_mode, onu_state, default_tcont, default_qid;
    u16 onu_id, omcc_gem_id, default_data_gem, last_tx_vid, flow_count;
    u32 active_data_meta4, last_tx_meta4;
    struct nnp_pon_vlan_cfg vlan_cfg;
    struct { u16 data_alloc_ids[NNP_PON_MAX_UOPC_DATA_TCONTS]; bool keys_derived; } ploam_fsm;
    struct nnp_pon_tcont_cfg tconts[NNP_PON_MAX_TCONTS];
    struct nnp_pon_gem_cfg gems[NNP_PON_MAX_GEMS];
    struct zte_pon_flow uapi_flows[ZTE_PON_MAX_FLOWS];
};
struct sk_buff {
    u8 storage[96], *data;
    unsigned len, priority, mark;
    void *dev;
    u16 protocol;
    bool has_tag;
    u16 tci;
};
#define ETH_HLEN 14U
#define ETH_P_8021Q 0x8100U
#define ETH_P_8021AD 0x88a8U
#define skb_vlan_tag_present(skb) ((skb)->has_tag)
#define skb_vlan_tag_get_id(skb) ((skb)->tci & 0xfffU)
static u16 get_unaligned_be16(const u8 *b) { return ((u16)b[0] << 8) | b[1]; }
#define READ_ONCE(x) (x)
#define BIT(n) (1U << (n))
#define spin_lock_irqsave(lockptr, flags) do { assert(!*(lockptr)); (flags) = 1; *(lockptr) = 1; } while (0)
#define spin_unlock_irqrestore(lockptr, flags) do { assert(*(lockptr) == 1 && (flags) == 1); *(lockptr) = 0; } while (0)
#define netif_is_bridge_port(ndev) false
#define nnp_pon_clear_stale_data_hw_keep_tconts(p) assert(false)
#define nnp_pon_clear_stale_data_hw(p) assert(false)
#define nnp_pon_sync_carrier(p) assert(!(p)->lock)
#define nnp_pon_uapi_notify_state(p) assert(!(p)->lock)

/* Model a linear skb. Keep TX VLAN rewrite itself in upstream C. */
#define NET_IP_ALIGN 2
static struct sk_buff temporary;
static struct sk_buff *__vlan_hwaccel_push_inside(struct sk_buff *s)
{
    assert(s->has_tag && s->len >= ETH_HLEN && s->len + 4U <= sizeof(s->storage));
    memmove(s->data + 16, s->data + 12, s->len - 12U);
    s->data[12] = 0x81;
    s->data[13] = 0;
    s->data[14] = s->tci >> 8;
    s->data[15] = s->tci & 0xffU;
    s->has_tag = false;
    s->len += 4U;
    return s;
}
static struct sk_buff *netdev_alloc_skb(void *dev, unsigned cap)
{
    assert(cap <= sizeof(temporary.storage));
    temporary = (struct sk_buff){.dev = dev};
    temporary.data = temporary.storage;
    return &temporary;
}
static void skb_reserve(struct sk_buff *s, unsigned n)
{
    assert(!s->len && n <= sizeof(s->storage));
    s->data += n;
}
static void skb_put(struct sk_buff *s, unsigned n)
{
    assert((size_t)(s->data - s->storage) + s->len + n <= sizeof(s->storage));
    s->len += n;
}
static u16 eth_type_trans(struct sk_buff *s, void *dev)
{
    assert(dev == s->dev && s->len >= ETH_HLEN);
    u16 proto = get_unaligned_be16(s->data + 12);
    s->data += ETH_HLEN;
    s->len -= ETH_HLEN;
    return proto;
}
static void skb_push(struct sk_buff *s, unsigned n)
{
    assert(n <= (unsigned)(s->data - s->storage));
    s->data -= n;
    s->len += n;
}
#define skb_reset_mac_header(s) assert((s)->data == (s)->storage + NET_IP_ALIGN)
#define dev_consume_skb_any(s) assert((s) != &temporary)
#define dev_kfree_skb_any(s) assert((s) == &temporary)

static u8 base[0x140008];
static unsigned tc_writes, ugems, dgems, primary_writes;
static u32 primary;
static u32 readl(const u8 *addr)
{
    assert(addr == base + 0x58800U || addr == base + 0x5a040U);
    return 0;
}
static void writel(u32 val, u8 *addr)
{
    if (addr == base + 0x140004U) {
        ++primary_writes;
        primary = val;
    } else {
        assert(addr == base + 0x58800U && val == 0xdU);
    }
}
static void nnp_pon_hw_write_tcont(struct nnp_pon_ctx *p, u8 slot, u16 alloc, bool on)
{
    assert(p->mac_initialized && !p->lock && on && slot >= 1 && slot <= NNP_PON_MAX_UOPC_DATA_TCONTS);
    assert(alloc == 511U + slot);
    ++tc_writes;
}
static void nnp_pon_hw_write_dgem(struct nnp_pon_ctx *p, u16 gem, u8 flag)
{
    assert(p->mac_initialized && !p->lock);
    if (flag == 1U)
        assert(gem == 0x3feU || gem == 0x3ffU);
    else
        assert((flag == 2U || flag == 3U) && gem >= 1023U);
    ++dgems;
}
static void nnp_pon_hw_write_ugem(struct nnp_pon_ctx *p, u16 gem, bool aes)
{
    assert(p->mac_initialized && !p->lock && !aes && gem >= 1023U);
    ++ugems;
}
'''
    for sig in ("int nnp_pon_encode_itu_tx_meta4(", "void nnp_pon_decode_itu_tx_meta4(",
                "int nnp_pon_encode_epon_tx_meta4(", "int nnp_pon_validate_vlan_cfg(",
                "static bool nnp_pon_tpid_is_vlan(", "int nnp_pon_rewrite_vlan_frame("):
        harness += part(pon, sig)
    # Candidate helper definitions must be visible to both TX and offload.
    harness += extra
    harness += "#define NARROW_CANDIDATE %d\n" % (variant == "candidate")
    for sig in ("int nnp_pon_provision_tcont(", "int nnp_pon_provision_gem(",
                "void nnp_pon_epon_sync_data_tx_locked(",
                "static u16 nnp_pon_extract_skb_vid(", "bool nnp_pon_select_tx_meta4(",
                "int nnp_pon_resolve_offload_uplink(", "int nnp_pon_tx_vlan_fixup("):
        harness += part(hw, sig)
    harness += finish
    harness += part(api, "static u8 nnp_pon_first_pbit(")
    harness += part(api, "static int nnp_pon_apply_uapi_datapath(")
    return harness + application


application = r'''
/* Recreate the Ethernet header of PPPoE Discovery, inline-tagged and
 * offloaded-tag variants, without sending any traffic. */
enum tag { BARE, INLINE_Q, INLINE_AD, OFFLOADED };
static int fixup_called;
static unsigned final_len, final_tag;
static u8 final_frame[96];
static u32 send_one(struct nnp_priv *core, enum tag tag, u16 vid, u8 priority)
{
    struct sk_buff skb = { .len = 60, .priority = priority, .mark = 13 };
    skb.data = skb.storage;
    struct nnp_pon_ctx *p = core->pon;
    unsigned pos = 12;
    /* 4094 with PCP=7, DEI=1 is 0xfffe as a raw TCI. */
    u16 tci = vid == 4094U ? 0xfffeU : (5U << 13) | vid;
    u32 meta = 0;
    u8 tc = 0, qid = 0;
    u16 gem = 0;
    bool enabled = false;
    memset(skb.data, 0xff, 6);
    skb.data[6] = 2;
    if (tag == INLINE_Q || tag == INLINE_AD) {
        u16 proto = tag == INLINE_Q ? ETH_P_8021Q : ETH_P_8021AD;
        skb.data[pos++] = proto >> 8;
        skb.data[pos++] = proto & 255U;
        skb.data[pos++] = tci >> 8;
        skb.data[pos++] = tci & 255U;
    } else if (tag == OFFLOADED) {
        skb.has_tag = true;
        skb.tci = tci;
    }
    skb.data[pos++] = 0x88;
    skb.data[pos++] = 0x63;
    skb.data[pos++] = 0x11;
    skb.data[pos] = 0x09;
    assert(nnp_pon_extract_skb_vid(&skb) == vid);
    bool ok = nnp_pon_select_tx_meta4(core, &skb, &meta);
    assert(!p->lock);
    if (ok && !nnp_pon_mode_is_epon(p->pon_mode)) {
        assert(p->last_tx_vid == vid && p->last_tx_meta4 == meta);
        nnp_pon_decode_itu_tx_meta4(meta, &enabled, &tc, &qid, &gem);
        assert(enabled && (meta & 65535U) == gem);
        assert(meta == (0x08000000U | ((u32)tc << 19) | ((u32)qid << 16) | gem));
    }
    /* nnp_kmod.c selects metadata first and rewrites only when enabled. */
    struct sk_buff *result = &skb;
    fixup_called = ok && core->pon_has_vlan_rewrite;
    if (fixup_called) {
        assert(nnp_pon_tx_vlan_fixup(core, &result) == 0);
        assert(result == &temporary && !result->has_tag);
        if (tag == BARE && p->vlan_cfg.mode == NNP_PON_VLAN_MODE_PUSH_ANI) {
            /* Verify the production RX inverse, without simulating a NIC. */
            u8 recovered[96];
            size_t len = 0;
            assert(nnp_pon_rewrite_vlan_frame(&p->vlan_cfg, false, result->data,
                       result->len, recovered, sizeof(recovered), &len) == 0);
            assert(len == skb.len && !memcmp(recovered, skb.data, len));
        }
    }
    assert(!p->lock && result->priority == priority && result->mark == 13);
    assert(result->len <= sizeof(final_frame));
    final_len = result->len;
    final_tag = result->has_tag ? (0x10000U | result->tci) : 0U;
    memcpy(final_frame, result->data, final_len);
    return ok ? meta : 0;
}

/* Emit independent direct-packet and live-offload measurements. */
static void measure(unsigned id, unsigned n, struct nnp_priv *core,
                    enum tag tag, u16 vid, u8 priority)
{
    u32 meta = send_one(core, tag, vid, priority);
    struct nnp_pon_ctx *p = core->pon;
    /* Upstream sees TCI. The proposed contract consumes normalized VID or
     * explicit UNTAGGED. Zero stays the unknown/priority-tagged case.
     * This simulates the contract, not an end-to-end flow-offload caller. */
    u16 raw = vid == 4094U ? 0xfffeU : (u16)((5U << 13) | vid);
    u16 input = tag == BARE ? 0U : raw;
    if (NARROW_CANDIDATE)
        input = (tag == BARE && !nnp_pon_mode_is_epon(p->pon_mode)) ?
                ZTE_PON_VLAN_UNTAGGED : (input & 0x0fffU);
    u16 qid9 = UINT16_MAX, gem = UINT16_MAX;
    int ret = nnp_pon_resolve_offload_uplink(core, input, &qid9, &gem);
    u16 unknown_qid9 = UINT16_MAX, unknown_gem = UINT16_MAX;
    int unknown_rc = nnp_pon_resolve_offload_uplink(core, 0U, &unknown_qid9, &unknown_gem);
    assert(!p->lock && (ret || qid9 < 512));
    printf("%u %u %u %u %u %u %u %u %u %u %d %u %u %d %u ",
           id, n, primary_writes, primary, (unsigned)p->default_data_gem,
           (unsigned)p->default_tcont, (unsigned)p->default_qid, p->active_data_meta4,
           (unsigned)p->data_tx_enabled, meta, ret, (unsigned)gem, (unsigned)qid9,
           fixup_called, final_tag);
    printf("%d %u %u ", unknown_rc, (unsigned)unknown_gem, (unsigned)unknown_qid9);
    for (unsigned k = 0; k < final_len; ++k)
        printf("%02x", (unsigned)final_frame[k]);
    putchar('\n');
}

int main(void)
{
    unsigned id, mode, llid, count, tests;
    while (scanf("%u %u %u %u %u", &id, &mode, &llid, &count, &tests) == 5) {
        struct nnp_pon_ctx p = {
            .pon_base = base, .mac_initialized = true, .pon_mode = mode,
            .onu_state = 5, .onu_id = 7, .omcc_gem_id = 1023,
        };
        struct nnp_priv core = { .pon = &p, .has_pon_port = true };
        struct zte_pon_datapath dp = { .count = count, .service_ready = 1 };
        bool epon = nnp_pon_mode_is_epon(mode);
        assert(count <= ZTE_PON_MAX_FLOWS);
        p.core = &core;
        if (epon) {
            p.epon_assigned_llid = 0x2100U + llid;
            p.onu_id = p.epon_llid_idx = llid;
        }
        tc_writes = ugems = dgems = primary_writes = primary = 0;
        for (unsigned i = 0; i < NNP_PON_MAX_UOPC_DATA_TCONTS; ++i)
            p.ploam_fsm.data_alloc_ids[i] = 512U + i;
        for (unsigned i = 0; i < count; ++i) {
            unsigned gem, slot, qid, uni, ani, act, multicast;
            assert(scanf("%u %u %u %u %u %u %u", &gem, &slot, &qid, &uni,
                         &ani, &act, &multicast) == 7);
            assert(qid < 8 && slot <= NNP_PON_MAX_UOPC_DATA_TCONTS);
            dp.flows[i] = (struct zte_pon_flow){
                .gem_id = gem, .alloc_id = slot ? 511U + slot : 0U,
                .pbit_mask = 1U << qid, .uni_vid = uni, .ani_vid = ani,
                .vlan_act = act, .multicast = multicast
            };
        }
        assert(nnp_pon_apply_uapi_datapath(&p, &dp) == 0);
        assert(!p.lock && p.service_ready && p.flow_count == count);
        if (epon)
            assert(!tc_writes && !ugems && !dgems && !primary_writes);
        for (unsigned n = 0; n < tests; ++n) {
            unsigned tag, vid, priority;
            assert(scanf("%u %u %u", &tag, &vid, &priority) == 3);
            assert(tag <= OFFLOADED && vid <= 4094U && priority <= 7U);
            measure(id, n, &core, (enum tag)tag, (u16)vid, (u8)priority);
        }
    }
    assert(feof(stdin));
    return 0;
}
'''

# A fixed synthetic PLOAM allocation makes T-CONT and QID errors visible
# even if a tested path happens to get the GEM ID right.
UNTAGGED, UNSPEC = 0xFFFE, 0xFFFF
PASS, TRANSLATE, PUSH = 0, 1, 2
U = (1032, 1, 1, UNTAGGED, UNTAGGED, PASS, 0)
B = (1288, 2, 2, 8, 8, PASS, 0)
C = (1544, 3, 4, 30, 30, PASS, 0)
D = (1800, 4, 6, 100, 100, PASS, 0)
other_u = (1900, 5, 3, UNTAGGED, UNTAGGED, PASS, 0)
omcc = (1023, 6, 3, UNTAGGED, UNTAGGED, PASS, 0)
multicast = (2070, 0, 0, UNTAGGED, UNTAGGED, PASS, 1)
tag4094 = (1904, 5, 3, 4094, 4094, PASS, 0)
raw0 = (1905, 5, 3, 0, 0, PASS, 0)
modes = {6: "GPON", 7: "XG-PON", 8: "XGS-PON", 0: "EPON", 1: "10G-asym", 4: "10G-sym"}
cases = []


def add(name, mode, flows, policy, *, llid=0, tags=(), order=""):
    checks = [(0, 0, 0), (0, 0, 7)]
    # 777 is absent from all rules. Include priority-only and unmatched tests.
    for vid in dict.fromkeys((*tags, 0, 777)):
        checks += [(tag, vid, pr) for tag in (1, 2, 3) for pr in (0, 7)]
    cases.append((name, mode, flows, policy, llid, checks, order))


def both(name, mode, flows, policy, tags=()):
    add(name + "_fwd", mode, flows, policy, tags=tags)
    add(name + "_rev", mode, flows[::-1], policy, tags=tags)


# All untagged cases use a PPPoE discovery header. Use different VLAN
# directions and QIDs so selecting by position cannot satisfy the oracle.
tag1 = (1901, 7, 5, 1, 1, PASS, 0)
invalid = [
    ("two_explicit", other_u),
    ("unspecified", (1902, 5, 3, UNSPEC, UNSPEC, PASS, 0)),
    ("one_unspecified", (1902, 5, 3, 42, UNSPEC, PASS, 0)),
    ("raw_zero", raw0),
    ("raw_ani_zero", (1905, 5, 3, 42, 0, PASS, 0)),
    ("raw_uni_zero", (1905, 5, 3, 0, 42, PASS, 0)),
    ("vid4095", (1906, 5, 3, 4095, 4095, PASS, 0)),
    ("push_ani", (1903, 5, 3, UNTAGGED, 24, PUSH, 0)),
    ("translate", (1904, 5, 3, 12, 24, TRANSLATE, 0)),
    ("only_ani_untagged", (1904, 5, 3, 12, UNTAGGED, PASS, 0)),
    ("only_uni_untagged", (1904, 5, 3, UNTAGGED, 12, PASS, 0)),
    ("non_pass_sentinels", (1904, 5, 3, UNTAGGED, UNTAGGED, TRANSLATE, 0)),
    ("pass_vid_mismatch", (1904, 5, 3, 12, 24, PASS, 0)),
    ("duplicate_gem_tagged", (1288, 2, 2, 24, 24, PASS, 0)),
    ("duplicate_gem_untagged", (1032, 1, 1, 24, 24, PASS, 0)),
    ("duplicate_vid", (1906, 5, 3, 8, 8, PASS, 0)),
    ("duplicate_same_tag_row", B),
    ("duplicate_same_u_row", U),
]
for mode in (7, 6, 8):
    for order in itertools.permutations("0123"):
        flows = [(U, B, C, D)[int(i)] for i in order]
        add("four_pass", mode, flows, "unique", tags=(8, 30, 100), order="".join(order))
    # Always keep U between two ordinary tagged services for these negative
    # cases. A change from primary to U then shows up in either direction.
    for name, bad in invalid:
        both(name, mode, [B, U, bad, C], "keep", (0, 8, 12, 24, 30))
    for name, flows in (
        ("no_explicit", [B, C, D]),
        ("multicast_no_uc_u", [multicast, B, C]),
        ("omcc_only_explicit", [B, omcc, C]),
        ("raw_zero_only", [B, raw0, C]),
        ("no_explicit_mixed", [B, (1904, 5, 3, 12, 24, TRANSLATE, 0), C]),
    ):
        both(name, mode, flows, "keep", (0, 8, 12, 24, 30))
    add("only_mcast", mode, [multicast], "keep")
    for name, flows in (
        ("mc_and_uc", [multicast, B, U, C]),
        ("omcc_and_uc", [omcc, B, U, C]),
        ("omcc_mc_and_uc", [omcc, multicast, B, U, C]),
    ):
        both(name, mode, flows, "unique", (0, 8, 30))
    add("u_only", mode, [U], "unique", tags=(0,))
    both("priority_tag", mode, [B, U, C], "unique", (0, 8, 30))
    both("vlan_bounds", mode, [B, U, tag4094, tag1, C], "unique", (0, 1, 8, 30, 4094))
    both("vid4094_only", mode, [U, tag4094], "unique", (0, 4094))
# OAM flow rows use no ITU GEM; the live EPON mapping comes from LLID index.
for mode in (0, 1, 4):
    for llid in range(8):
        for flows in ([], [(0, 0, 0, 41, 41, PASS, 0)]):
            add("epon", mode, flows, "epon", llid=llid, tags=(41,))
request = []
for ident, (_, mode, flows, _, llid, checks, _) in enumerate(cases):
    request.append((ident, mode, llid, len(flows), len(checks)))
    request.extend(flows)
    request.extend(checks)
stdin = "".join(" ".join(map(str, row)) + "\n" for row in request)
Sample = collections.namedtuple("Sample", "writes reg gem tc qid active enabled meta rc hwgem qid9 rewrite tag unknown_rc unknown_gem unknown_qid9 frame")


def execute(variant, base):
    source = build_harness(variant, base)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)
        (path / "gem.c").write_text(source, encoding="utf8")
        subprocess.run([*shlex.split(os.getenv("CC", "cc")), "-std=gnu11", "-Wall", "-Wextra",
                        "-Werror", "-O2", "-I", str(base), "-I", str(src), "gem.c", "-o", "gem"],
                       cwd=path, check=True)
        output = subprocess.check_output([str(path / "gem")], cwd=path, text=True, input=stdin)
    out = {}
    for line in output.splitlines():
        values, frame = line.rsplit(" ", 1)
        i, j, *values = map(int, values.split())
        assert (i, j) not in out
        out[i, j] = Sample(*values, bytes.fromhex(frame))
    assert set(out) == {(i, j) for i, c in enumerate(cases) for j in range(len(c[5]))}
    return out


def tx(row, epon=False):
    if not row.meta:
        return None
    shift = 4 if epon else 3
    return row.meta & 65535, (row.meta >> (16 + shift)) & (511 >> shift), (row.meta >> 16) & ((1 << shift) - 1)


def off(row, epon=False):
    if row.rc:
        return None
    shift = 4 if epon else 3
    return row.hwgem, row.qid9 >> shift, row.qid9 & ((1 << shift) - 1)


def fmt(t):
    return "/".join(map(str, t)) if t else "NA"


def score(rows, wanted):
    ok = [sum(bool(row) and row[i] == expected[i] for row, expected in zip(rows, wanted)) for i in range(3)]
    return "/".join(map(str, ok)) + f" tuples={sum(a==b for a,b in zip(rows,wanted))}/{len(rows)}"


def summarize(variant, results, ref):
    failures = []
    def check(valid, what):
        if not valid:
            failures.append(what)

    print(variant, "triples=GEM/TCONT/QID (EPON=LLID/slot/QID)")
    for mode in (7, 6, 8):
        pairs = [(i, c) for i, c in enumerate(cases) if c[1] == mode and c[6]]
        slots = [0, 0, 0, 0]
        offslots = [0, 0, 0, 0]
        packets, uplinks, pkt_tag, hw_tag, expect_pkt, expect_hw = [], [], [], [], [], []
        for i, (_, _, flows, _, _, checks, order) in pairs:
            row = results[i, 0]
            pos = order.index("0")
            atx, aoff = tx(row), off(row)
            packets.append(atx)
            uplinks.append(aoff)
            slots[pos] += atx == U[:3]
            offslots[pos] += aoff == U[:3]
            if args.verbose or (mode == 7 and order in ("0123", "1023", "1230")):
                print(" order", order, "reg", row.reg, "default", fmt(row[2:5]), "tx", fmt(atx), "off", fmt(aoff))
            for j, (tag, vid, pr) in enumerate(checks):
                if not tag or vid not in (8, 30, 100):
                    continue
                target = {8: B, 30: C, 100: D}[vid]
                pkt_tag.append(tx(results[i, j]))
                hw_tag.append(off(results[i, j]))
                expect_pkt.append((*target[:2], pr or target[2]))
                expect_hw.append(target[:3])
        wanted = [U[:3]] * len(pairs)
        print(" ", modes[mode], "bare tx", score(packets, wanted), "pos", slots, "off", score(uplinks, wanted),
              "pos", offslots, "tx_off_equal", sum(a == b and a is not None for a, b in zip(packets, uplinks)))
        print(" ", modes[mode], "tagged tx", score(pkt_tag, expect_pkt),
              "off_lookup", score(hw_tag, expect_hw))
    counts = collections.Counter()
    for i, (name, mode, flows, policy, llid, checks, order) in enumerate(cases):
        row = results[i, 0]
        ep = policy == "epon"
        counts[policy] += 1
        if args.verbose and not order:
            print(f" {name} {modes[mode]} reg={row.reg} tx={fmt(tx(row,ep))} off={fmt(off(row,ep))}")
        # Check software defaults against the actual upstream result below.
        # They need not equal the GEM chosen for an explicit bare frame.
        gem = None if ep else next((f[0] for f in flows if not f[6] and f[0] != 1023), None)
        check((row.writes, row.reg) == (int(gem is not None), gem or 0), (name, order, "primary", row.reg))
        for j, (tag, vid, priority) in enumerate(checks):
            r = results[i, j]
            counts["samples"] += 1
            if ref is not None:
                old = ref[i, j]
                counts["default_equal"] += r[:7] == old[:7]
                check(r[:7] == old[:7], (name, mode, order, "primary or software default changed", r[:7], old[:7]))
                unknown = (r.unknown_rc, r.unknown_gem, r.unknown_qid9)
                counts["unknown_equal"] += unknown == (old.unknown_rc, old.unknown_gem, old.unknown_qid9)
                check(unknown == (old.unknown_rc, old.unknown_gem, old.unknown_qid9),
                      (name, mode, order, "unknown lookup changed", unknown))
                if not tag:
                    check(unknown == (old.rc, old.hwgem, old.qid9), (name, mode, order, "unknown vs original zero"))
                check((r.rewrite, r.frame, r.tag) == (old.rewrite, old.frame, old.tag),
                      (name, mode, tag, vid, "frame changed"))
            if r.rewrite:
                counts["fixup"] += 1
                if name.startswith("push_ani") and tag == 0:
                    counts["push"] += 1
                    check(len(r.frame) == 64 and r.frame[12:18] == bytes.fromhex("810060188863"),
                          (name, mode, "PUSH output"))
                if name.startswith(("translate_", "no_explicit_mixed_")) and vid == 12:
                    counts["translate"] += 1
                    check(r.frame[14:18] == bytes.fromhex("60188863"), (name, mode, "TRANSLATE output"))
            if tag and vid in (0, 777):
                if ref is not None:
                    label = "pcp_only" if vid == 0 else "missing_vid"
                    counts[label] += 1
                    counts[label + "_equal"] += r == old
                    check(r == old, (name, mode, tag, vid, priority, label, tx(r), off(r), tx(old), off(old)))
                if policy == "unique":
                    continue
            if ep:
                check(tx(r, True) == (llid, llid, priority) and off(r, True) == (llid, llid, 0),
                      (name, mode, llid, tag, priority, r))
                if ref is not None:
                    check(r == old, (name, mode, llid, "EPON changed", tag))
            elif policy == "keep":
                if ref is not None:
                    counts["compare"] += 1
                    counts["equal"] += r == old
                    check(r == old, (name, mode, tag, vid, priority, "fallback changed", r, old))
            else:
                assert policy == "unique"
                service = {0: U, 1: tag1, 8: B, 30: C, 100: D, 4094: tag4094}[vid]
                want = (*service[:2], priority or service[2])
                good_tx, good_off = tx(r) == want, off(r) == service[:3]
                check(good_tx and good_off, (name, mode, order, tag, vid, priority, tx(r), off(r), want))
                check(not r.rewrite, (name, "unexpected rewrite"))
                if tag and vid in (1, 4094):
                    key = str(vid)
                    counts[key] += 1
                    counts["tx" + key] += good_tx
                    counts["off" + key] += good_off
    print(" groups", {n: counts[n] for n in ("unique", "keep", "epon")},
          "samples", counts["samples"], "fixup", counts["fixup"],
          "push_pop", counts["push"], "translate", counts["translate"])
    for key in ("1", "4094"):
        print(" VID" + key, "tx", counts["tx" + key], "off", counts["off" + key], "of", counts[key])
    check(min(counts[k] for k in ("1", "4094", "push", "translate", "epon", "keep")) > 0,
          ("missing coverage", counts))
    if ref is not None:
        print(" fallback exact", counts["equal"], "of", counts["compare"])
        print(" defaults equal", counts["default_equal"], "zero input equal", counts["unknown_equal"],
              "of", counts["samples"])
        for label in ("pcp_only", "missing_vid"):
            print(" ", label, counts[label + "_equal"], "of", counts[label])
            check(counts[label] > 0, (label, "no coverage"))
        check(counts["compare"] > 0, ("no comparison",))
    print(" policy discrepancies", len(failures), "(includes repeated probes)")
    if failures and args.verbose:
        for issue in failures[:10]:
            print(" ", issue)
    if variant == "candidate" and args.strict and failures:
        raise AssertionError((len(failures), failures[:6]))


print("XG-PON/GPON/XGS-PON. 0123 = 1032 untagged, 1288/8, 1544/30, 1800/100.")
print("Fixed T-CONTs 1,2,3,4. QIDs 1,2,4,6. Offload input: upstream TCI, candidate normalized VID or explicit UNTAGGED.")
print("Live lookup, metadata and TX VLAN fixup with linear skbs. No HW, offload caller, fallback, SDT writes or PPPoE session.")
sources = [("upstream-0022", src)]
if args.candidate:
    sources.append(("candidate", args.candidate.resolve(strict=True)))
reference = None
for name, directory in sources:
    results = execute(name, directory)
    summarize(name, results, reference)
    if name == "upstream-0022":
        reference = results
