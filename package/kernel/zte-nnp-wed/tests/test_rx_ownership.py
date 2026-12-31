# SPDX-License-Identifier: GPL-2.0-only
"""Exercise real RX ring, slot and quarantine transitions with emulated MMIO."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path, help='path to zte-nnp-wed/src')
src = parser.parse_args().source.resolve()
core = (src / 'zte_nnp_woe_core.h').read_text(encoding='utf8')
rx = (src / 'zte_nnp_woe_rx.c').read_text(encoding='utf8')
hw = (src / 'zte_nnp_woe_core.c').read_text(encoding='utf8')
ops = (src / 'zte_nnp_wed_ops.c').read_text(encoding='utf8')


def function(signature, source=rx):
    start = source.index(signature)
    return source[start:source.index('\n}', start) + 2]


types = core[core.index('#define ZTE_NNP_WOE_MAX_BANDS'):core.index('#define ZTE_NNP_WOE_BA_BAR_SLOTS')]
slots = core[core.index('u8  rx_slot_state['):core.index('struct delayed_work rx_recycle_work;')]
functions = '\n'.join(function(s) for s in (
    'void zte_nnp_woe_rx_slab_init(',
    'static inline u32 zte_rx_chunk_capacity(',
    'static void zte_rx_release_chunk_locked(',
    'static void zte_rx_sync_hw_consumed_locked(',
    'static u32 zte_rx_refill_band_ring_locked(',
    'static u32 zte_rx_forward_didx_locked(',
    'int zte_nnp_woe_rx_band_seed(',
    'void zte_nnp_woe_rx_enter_ser_quarantine(',
    'int zte_nnp_woe_rx_ingest_free_pa_locked(',
    'static u32 zte_rx_flush_pend_band(',
    'u32 zte_nnp_woe_rx_poll_band(',
    'void zte_nnp_woe_ser_quar_gc_work_fn(',
    'void zte_nnp_woe_rx_didx_timer_start(',
    'void zte_nnp_woe_rx_didx_timer_stop(',
))
functions += '\n' + '\n'.join((
    function('static void zte_woe_rx_ungate_locked(', hw),
    function('void zte_nnp_woe_hw_resume_rx(', hw),
    function('void zte_nnp_woe_hw_band_set_enable(', hw),
    function('void zte_nnp_woe_rx_seed_work_fn('),
    function('static void zte_nnp_wed_start(', ops),
    function('static void zte_nnp_wed_stop(', ops),
))
timeout = next(line for line in rx.splitlines() if line.startswith('#define ZTE_SER_QUAR_TIMEOUT_MS'))

harness = r'''
#include <assert.h>
#include <endian.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include "zte_nnp_woe_regs.h"

#define __iomem
#define __force
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x,v) ((x) = (v))
#define unlikely(x) (x)
#define min_t(t,a,b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t,a,b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define max(a,b) ((a) > (b) ? (a) : (b))
#define BIT(x) (1U << (x))
#define le32_to_cpu le32toh
#define cpu_to_le32 htole32
#define readl(p) (*(u32 *)(p))
#define writel(v,p) (*(u32 *)(p) = (v))
#define wmb() do {} while (0)
#define rmb() wmb()
#define smp_wmb() wmb()
#define ktime_get_ns() 1ULL
#define ZTE_WFDMA_RING_CIDX_OFF 0x08U
#define ZTE_WFDMA_RING_DIDX_OFF 0x0cU
#define ZTE_RX_RECYCLE_BATCH 32U
typedef int spinlock_t;
struct work_struct { int unused; };
struct delayed_work { struct work_struct work; bool pending; };
static unsigned long jiffies;
static unsigned int reschedules;
#define mutex_lock(p) assert(!(*(p))++)
#define mutex_unlock(p) assert(!--(*(p)))
#define spin_lock_irqsave(p,f) do { (f) = 1; assert(!(*(p))++); } while (0)
#define spin_unlock_irqrestore(p,f) do { assert((f) && !--(*(p))); } while (0)
#define container_of(ptr,type,field) ((type *)((char *)(ptr) - offsetof(type,field)))
#define to_delayed_work(p) container_of(p,struct delayed_work,work)
#define schedule_delayed_work(p,delay) do { assert((delay) > 0); (p)->pending = true; reschedules++; } while (0)
#define cancel_delayed_work_sync(p) ((p)->pending = false)
#define cancel_work_sync(p) ((void)0)
#define msecs_to_jiffies(ms) (ms)
#define time_after_eq(a,b) ((long)((a) - (b)) >= 0)
#define hrtimer_start(p,delay,mode) ((*(p))++)
#define hrtimer_cancel(p) ((*(p)) = 0)
#define synchronize_irq(irq) ((void)0)
#define dev_err(...) ((void)0)
#define nnp_wifi_hw_tx_band_drop(b,d) ((void)0)
#define zte_nnp_woe_tx_band_seed(b) 0
#define zte_nnp_woe_hw_band_apply_rings(b) ((void)0)
#define zte_nnp_wed_ba_bar_rearm(w) ((void)0)
#define zte_nnp_wed_ba_bar_quiesce(w) ((void)0)
#define zte_nnp_woe_rx_napi_enable(w) ((void)0)
#define zte_nnp_woe_rx_napi_disable(w) ((void)0)
struct mtk_wed_device {
    bool running;
    struct {
        int (*offload_enable)(struct mtk_wed_device *);
        void (*offload_disable)(struct mtk_wed_device *);
    } wlan;
};
struct poll_ops { int (*tm_free_ring_poll)(u8, u32 *, u32); };
struct sk_buff;
''' + timeout + '\n' + types + r'''
static struct zte_nnp_woe_dev {
    struct zte_nnp_woe_ddr_ledger ledger;
    struct zte_nnp_woe_band_ctx bands[ZTE_NNP_WOE_MAX_BANDS];
    void *regs;
    bool is_zx279132, ser_in_progress, ext_rx_spa_active, rx_didx_timer_active;
    unsigned int rx_didx_timer;
    u8 max_bands, active_num_bands;
    int lease_lock, tx_irqs[3], rx_irqs[3];
    struct poll_ops *nnp_ops;
    u32 ser_quar_chunk_releases, ser_quar_timeout_releases;
    unsigned long ser_quar_deadline;
    bool ser_quar_flush_ok;
    spinlock_t rx_slab_lock, mmio_lock;
    struct delayed_work ser_quar_gc_work, rx_recycle_work;
    ''' + slots + r'''
} w;
static struct zte_nnp_woe_dev *zte_nnp_woe_get_singleton(void) { return &w; }
''' + functions + r'''

static void check(bool zx132)
{
    static u32 regs[2 * ZX132_WOE_CORE_STRIDE / sizeof(u32)];
    struct zte_nnp_wfdma_desc desc[4] = {};
    struct zte_nnp_woe_band_ctx *b = &w.bands[1];
    const u32 base = 0x08000000U;
    const u32 stride = ZTE_NNP_WOE_RX_SLAB_SLOT_BYTES;
    const u32 rd = zx132 ? ZX132_WOE_CORE_STRIDE + ZX132_WOE_RX_DESC_Q_RD
                         : ZX133_WOE_RX_DESC_Q_RD(2);

    memset(&w, 0, sizeof(w));
    memset(regs, 0, sizeof(regs));
    w.regs = regs;
    w.is_zx279132 = zx132;
    w.max_bands = 2;
    w.ledger.rx_slab_slots = 4;
    w.ledger.rx_slab_pa = base;
    memset(w.rx_slot_band, ZTE_NNP_WOE_UNMAPPED_BAND, sizeof(w.rx_slot_band));
    for (int i = 3; i >= 0; --i)
        w.rx_free_stack[w.rx_free_top++] = i;
    b->parent = &w;
    b->band_idx = 1;
    b->hw_ring_idx = zx132 ? 1 : 2;
    b->wfdma_rx_desc_va = desc;
    b->rx_ring_depth = 4;
    b->attached = b->started = b->rx_seeded = true;
    assert(zte_rx_refill_band_ring_locked(b) == 3);
    assert(w.rx_in_wfdma == 3 && w.rx_free_top == 1);

    /* RD passed A. A stale release of B must not put B on the stack. */
    writel(1, w.regs + rd);
    zte_rx_sync_hw_consumed_locked(b, false);
    assert(w.rx_in_ppu_ba == 1 && w.rx_in_wfdma == 2);
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 1, base + stride) < 0);
    assert(w.rx_slot_state[1] == ZTE_RX_SLOT_IN_WFDMA);
    assert(w.rx_free_top == 1 && w.rx_in_wfdma == 2);
    assert(zte_rx_refill_band_ring_locked(b) == 1);
    assert(le32_to_cpu(desc[3].buf0) == base + 3 * stride);
    assert(le32_to_cpu(desc[1].buf0) == base + stride);

    /* No owner or no MMIO must not turn the descriptor into a free slot. */
    w.rx_slot_band[1] = 2;
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 0, base + stride) < 0);
    w.rx_slot_band[1] = 1;
    w.regs = NULL;
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 0, base + stride) < 0);
    w.regs = regs;
    assert(w.rx_slot_state[1] == ZTE_RX_SLOT_IN_WFDMA && !w.rx_free_top);

    /* A different return ring can report B after its owner's RD advances. */
    writel(0x10002U, w.regs + rd);
    assert(!zte_nnp_woe_rx_ingest_free_pa_locked(&w, 0, base + stride + 44));
    assert(b->rx_sync_idx == 2 && desc[1].buf0 == 0);
    if (zx132)
        assert(readl(w.regs + ZX132_WOE_CORE_STRIDE + ZX132_WOE_RX_DESC_Q_CPU_RD_PTR) == 2);
    else
        assert(readl(w.regs + ZX133_WOE_RX_CPU_RD_SOFT(2)) == 0x10002U);
    assert(w.rx_free_top == 1 && w.rx_in_wfdma == 2 && w.rx_in_ppu_ba == 1);
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 1, base + stride) == -EALREADY);
    assert(zte_rx_refill_band_ring_locked(b) == 1);
    assert(le32_to_cpu(desc[0].buf0) == base + stride);
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 0, base + stride) < 0);
    assert(w.rx_free_top == 0 && w.rx_in_wfdma == 3);
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 0, base + 512) == -ERANGE);
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 0, base + 4 * stride) == -ERANGE);

    /* Slot 0 belongs to a stopped HIF. Live HIF 1 still owns slots 1..3. */
    w.rx_slot_band[0] = 0;
    zte_nnp_woe_rx_enter_ser_quarantine(&w, BIT(0), true);
    assert(w.rx_slot_state[0] == ZTE_RX_SLOT_SER_PENDING);
    writel(3, w.regs + rd);
    assert(!zte_nnp_woe_rx_ingest_free_pa_locked(&w, 0, base + 2 * stride));
    assert(w.quar_chunks[0].in_flight_slots == 1 && w.rx_quarantined_slots == 1);
    assert(!w.rx_free_top && !w.ser_quar_chunk_releases);
    writel(0, w.regs + rd);
    zte_rx_sync_hw_consumed_locked(b, false);
    assert(w.rx_slot_state[3] == ZTE_RX_SLOT_IN_PPU_BA);
    if (zx132) {
        jiffies = w.ser_quar_deadline;
        zte_nnp_woe_ser_quar_gc_work_fn(&w.ser_quar_gc_work.work);
        assert(w.ser_quar_timeout_releases == 1);
    } else {
        assert(!zte_nnp_woe_rx_ingest_free_pa_locked(&w, 1, base + 52));
    }
    assert(!w.quar_chunks[0].draining && w.ser_quar_chunk_releases == 1);
    assert(w.rx_free_top == 2 && w.rx_in_wfdma == 1 && w.rx_in_ppu_ba == 1);
    assert(!w.rx_quarantined_slots && w.rx_slot_state[3] == ZTE_RX_SLOT_IN_PPU_BA);
    assert(zte_nnp_woe_rx_ingest_free_pa_locked(&w, 1, base) == -EALREADY);
    assert(!zte_nnp_woe_rx_ingest_free_pa_locked(&w, 1, base + 3 * stride));
    assert(w.rx_free_top == 3 && !w.rx_in_ppu_ba && w.rx_in_wfdma == 1);
}

static void check_resets(u32 total, u32 occupied)
{
    bool seen[ZTE_NNP_WOE_RX_SLAB_SLOTS] = {};
    const u32 base = 0x08000000U;
    memset(&w, 0, sizeof(w));
    w.max_bands = 2;
    w.ledger.rx_slab_slots = total;
    w.ledger.rx_slab_pa = base;
    zte_nnp_woe_rx_slab_init(&w);
    for (u32 i = 0; i < occupied; i++) {
        u16 id = w.rx_free_stack[--w.rx_free_top];
        assert(id == i);
        w.rx_slot_state[id] = ZTE_RX_SLOT_IN_PPU_BA;
        w.rx_slot_band[id] = i & 1;
        w.rx_in_ppu_ba++;
    }

    /* A failed flush supersedes the previous deadline, even across wrap. */
    jiffies = ~0UL - ZTE_SER_QUAR_TIMEOUT_MS / 2;
    zte_nnp_woe_rx_enter_ser_quarantine(&w, BIT(0), true);
    unsigned long old = w.ser_quar_deadline;
    jiffies++;
    zte_nnp_woe_rx_enter_ser_quarantine(&w, BIT(0), false);
    assert(!w.rx_free_top && w.rx_quarantined_slots == total - occupied);
    assert(w.rx_slot_state[1] == ZTE_RX_SLOT_IN_PPU_BA);
    reschedules = 0;
    jiffies = old;
    zte_nnp_woe_ser_quar_gc_work_fn(&w.ser_quar_gc_work.work);
    assert(reschedules == 1 && !w.rx_free_top);
    jiffies++;
    zte_nnp_woe_ser_quar_gc_work_fn(&w.ser_quar_gc_work.work);
    assert(!w.ser_quar_timeout_releases && !w.rx_free_top && reschedules == 1);
    assert(w.rx_in_ppu_ba == occupied);
    assert(!zte_nnp_woe_rx_ingest_free_pa_locked(&w, 1, base));
    assert(!w.rx_free_top && w.rx_in_ppu_ba == occupied - 1);

    /* A later global flush covers the old pending slots too. */
    zte_nnp_woe_rx_enter_ser_quarantine(&w, BIT(1), true);
    assert(w.rx_slot_state[2] == ZTE_RX_SLOT_SER_PENDING);
    assert(w.rx_slot_state[1] == ZTE_RX_SLOT_SER_PENDING);
    jiffies = w.ser_quar_deadline;
    w.ser_in_progress = true;
    zte_nnp_woe_ser_quar_gc_work_fn(&w.ser_quar_gc_work.work);
    assert(!w.rx_free_top && !w.ser_quar_timeout_releases);
    w.ser_in_progress = false;
    zte_nnp_woe_ser_quar_gc_work_fn(&w.ser_quar_gc_work.work);
    zte_nnp_woe_ser_quar_gc_work_fn(&w.ser_quar_gc_work.work);
    assert(w.ser_quar_timeout_releases == occupied - 1);
    assert(w.rx_free_top == total && !w.rx_quarantined_slots && !w.rx_in_ppu_ba);
    for (u32 i = 0; i < total; i++) {
        u16 id = w.rx_free_stack[i];
        assert(id < total && !seen[id]);
        seen[id] = true;
        assert(w.rx_slot_state[id] == ZTE_RX_SLOT_FREE_POOL);
        assert(w.rx_slot_band[id] == ZTE_NNP_WOE_UNMAPPED_BAND);
    }
}

static u32 returned;
static u8 return_band;
static int poll_return(u8 band, u32 *pas, u32 budget)
{
    if (!returned || !budget || band != return_band) return 0;
    *pas = returned;
    returned = 0;
    return 1;
}

enum recovery { TIMEOUT_GC, LATE_RING, LATE_PUNT, STOPPED_RING, STOPPED_PUNT, STOP, DETACH };

static void check_reseed(bool zx132, enum recovery how)
{
    static u32 regs[2 * ZX132_WOE_CORE_STRIDE / sizeof(u32)];
    const u32 base = 0x08000000U, cb = ZX132_WOE_CORE_STRIDE;
    struct zte_nnp_wfdma_desc desc[4] = {}, peer_desc[4] = {};
    struct mtk_wed_device dev = {}, other = {};
    struct poll_ops poll = { .tm_free_ring_poll = poll_return };
    struct zte_nnp_woe_band_ctx *b = &w.bands[1];
    u32 dma[4] = {}, peer_dma[4] = {};
    const bool stopped_peer = how == STOPPED_RING || how == STOPPED_PUNT;
    const bool flush_ok = !stopped_peer && how != LATE_RING && how != LATE_PUNT;
    const u32 active = flush_ok ? 8 : 1;

    memset(&w, 0, sizeof(w));
    memset(regs, 0, sizeof(regs));
    w.regs = regs;
    w.nnp_ops = &poll;
    w.is_zx279132 = zx132;
    w.max_bands = w.active_num_bands = 2;
    w.ledger.rx_slab_slots = 8;
    w.ledger.rx_slab_pa = base;
    zte_nnp_woe_rx_slab_init(&w);
    for (u32 i = 0; i < active; i++) {
        u16 id = w.rx_free_stack[--w.rx_free_top];
        w.rx_slot_state[id] = ZTE_RX_SLOT_IN_PPU_BA;
        w.rx_slot_band[id] = 1;
        w.rx_in_ppu_ba++;
    }
    for (u32 i = 0; i < 2; i++) {
        w.bands[i] = (struct zte_nnp_woe_band_ctx){
            .parent = &w, .wed = i ? &dev : &other, .attached = true,
            .band_idx = i, .hw_ring_idx = zx132 ? i : i * 2,
            .tx_ring_ready = true, .tx_seeded = true,
            .rx_ring_ready = true, .rx_offload_en = true,
            .started = !i, .rx_seeded = !i
        };
    }
    b->rx_ring_depth = 4;
    b->wfdma_rx_desc_va = desc;
    b->wfdma_rx_desc_pa = 0x4000U;
    b->wfdma_rx_regs = dma;
    w.bands[0].rx_ring_depth = 4;
    w.bands[0].wfdma_rx_desc_va = peer_desc;
    w.bands[0].wfdma_rx_regs = peer_dma;
    zte_nnp_woe_hw_band_set_enable(&w.bands[0], true);
    if (!zx132) {
        writel(BIT(2), w.regs + ZX133_WOE_RX_RING_SER_EN);
        writel(BIT(14), w.regs + ZX133_WOE_RX_SER_CTRL);
    }
    zte_nnp_woe_rx_enter_ser_quarantine(&w, BIT(1), flush_ok);
    assert(!w.rx_free_top && w.rx_in_ppu_ba == active);
    zte_nnp_wed_start(&dev, 0);
    assert(dev.running && b->started && !b->rx_seeded && b->rx_seed_work.pending);
    assert(!dma[2] && !w.rx_in_wfdma && !w.lease_lock);
    if (zx132) {
        assert(readl(w.regs + cb + ZX132_WOE_CTRL) ==
               (ZX133_WOE_CTRL_GLOBAL_EN | ZX133_WOE_CTRL_TX_EN));
        assert(!readl(w.regs + cb + ZX132_WOE_RX_INT_CFG));
        writel(0, w.regs + cb + ZX132_WOE_TX_INT_CFG); /* throttled */
    } else {
        assert(readl(w.regs + ZX133_WOE_RX_RING_EN) == 1);
        assert(readl(w.regs + ZX133_WOE_RX_RING_SER_EN) == BIT(2));
        assert(readl(w.regs + ZX133_WOE_TX_RING_EN) == 0x3145);
    }
    b->rx_seed_work.pending = false;
    zte_nnp_woe_rx_seed_work_fn(&b->rx_seed_work.work);
    assert(b->rx_seed_work.pending && !b->rx_seeded && !w.rx_in_wfdma);
    if (stopped_peer) {
        zte_nnp_wed_stop(&other);
        assert(!w.bands[0].started && w.bands[0].rx_seeded && b->started);
    }
    if (how == STOP || how == DETACH) {
        zte_nnp_wed_stop(&dev);
        assert(!b->started && !b->rx_seed_work.pending && !dev.running);
        if (how == DETACH) {
            b->attached = false;
            b->wed = NULL;
            b->wfdma_rx_regs = NULL;
        }
    }
    jiffies = w.ser_quar_deadline;
    zte_nnp_woe_ser_quar_gc_work_fn(&w.ser_quar_gc_work.work);
    if (!flush_ok) {
        assert(!w.ser_quar_gc_work.pending);
        assert(!w.rx_free_top && w.rx_in_ppu_ba == 1 && !w.ser_quar_timeout_releases);
        /* The last pending slot is owned by band 1. A different HIF's
         * stopped ring can receive it after GC has stopped polling. */
        return_band = stopped_peer ? 0 : 1;
        struct zte_nnp_woe_band_ctx *from = &w.bands[return_band];
        if (how == LATE_RING || how == STOPPED_RING) returned = base;
        else from->rx_pend_pa[from->rx_pend_cnt++] = base + 44;
    } else {
        assert(w.rx_free_top == 8 && w.ser_quar_timeout_releases == active);
    }
    b->rx_seed_work.pending = w.rx_recycle_work.pending = false;
    w.rx_didx_timer = 0; /* Previous callback returned NORESTART. */
    zte_nnp_woe_rx_seed_work_fn(&b->rx_seed_work.work);
    assert(!w.lease_lock && !w.mmio_lock && !w.rx_slab_lock && !b->rx_seed_work.pending);
    assert(!returned && !b->rx_pend_cnt && !w.rx_in_ppu_ba && !w.rx_quarantined_slots);
    assert(w.bands[0].started == !stopped_peer && w.bands[0].rx_seeded);
    if (stopped_peer) {
        assert(w.bands[0].rx_recycled_slots == 1 && !b->rx_recycled_slots);
        assert(!w.bands[0].rx_pend_cnt && !w.bands[0].rx_refilled_descs);
        assert(!peer_dma[2] && !peer_desc[0].buf0 && !w.bands[0].rx_fill_idx);
    }
    if (how == STOP || how == DETACH) {
        assert(!b->rx_seeded && w.rx_free_top == 8 && !dma[2]);
        assert(!w.rx_didx_timer && !w.rx_recycle_work.pending);
        if (zx132) assert(!readl(w.regs + cb + ZX132_WOE_CTRL));
        else assert(readl(w.regs + ZX133_WOE_RX_RING_EN) == 1);
        return;
    }
    assert(b->rx_seeded && dma[2] == 3 && w.rx_in_wfdma == 3 && w.rx_free_top == 5);
    assert(w.rx_didx_timer == 1 && w.rx_recycle_work.pending == !zx132);
    if (zx132) {
        assert(readl(w.regs + cb + ZX132_WOE_CTRL) == 7);
        assert(readl(w.regs + cb + ZX132_WOE_RX_INT_CFG) == BIT(1));
        assert(!readl(w.regs + cb + ZX132_WOE_TX_INT_CFG));
        assert(readl(w.regs + ZX132_WOE_CTRL) == (stopped_peer ? 0U : 7U));
    } else {
        assert(readl(w.regs + ZX133_WOE_RX_RING_EN) == (stopped_peer ? 4U : 5U));
        assert(!readl(w.regs + ZX133_WOE_RX_RING_SER_EN));
        assert(!readl(w.regs + ZX133_WOE_RX_SER_CTRL));
        assert(readl(w.regs + ZX133_WOE_TX_RING_EN) == (stopped_peer ? 0x2104U : 0x3145U));
    }
    zte_nnp_woe_rx_seed_work_fn(&b->rx_seed_work.work);
    assert(!zte_nnp_woe_rx_band_seed(b));
    assert(w.rx_in_wfdma == 3 && w.rx_free_top == 5 && w.rx_didx_timer == 1);
}

int main(void)
{
    check(false);
    check(true);
    check_resets(8, 4);
    check_resets(ZTE_NNP_WOE_RX_SLAB_SLOTS, ZTE_NNP_WOE_RX_SLAB_SLOTS);
    for (int how = TIMEOUT_GC; how <= DETACH; how++) {
        check_reseed(false, how);
        check_reseed(true, how);
    }
    puts("PASS RX empty start, GC, late ring and punt, stop and detach on both chips");
    puts("PASS RX stopped HIF returns another band's last slot without refilling itself");
    puts("PASS RX owner RD, duplicate returns, partial SER, repeat reset, flush failure and full slab");
    return 0;
}
'''

with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    (path / 'test.c').write_text(harness, encoding='utf8')
    subprocess.run([os.getenv('CC', 'cc'), '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', '-I', str(src), 'test.c', '-o', 'test'], cwd=path, check=True)
    subprocess.run([str(path / 'test')], check=True)
