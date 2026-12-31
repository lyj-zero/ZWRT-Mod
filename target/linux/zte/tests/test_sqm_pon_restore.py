#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Exercise PON SQM stop, clear and restart using the patched driver's C code.

    python3 target/linux/zte/tests/test_sqm_pon_restore.py <patched kernel tree>

Model USCH_CFG and indirect RAM, including write and readback failures.
The WAN rate, clock and PON mode follow issue #794. No hardware access.
"""
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

tree = Path(sys.argv[1])
drivers = tree / "drivers/net/ethernet/zte"
native = (drivers / "zx279133-native.c").read_text()
np = (drivers / "zx279133-np.c").read_text()
qos = (drivers / "zx279133-qos.c").read_text()
qh = (drivers / "zx279133-qos.h").read_text()
hdr = (drivers / "zx279133.h").read_text()
abi = (tree / "include/linux/zte_nppt_native.h").read_text()


def pick(source, pattern):
    match = re.search(pattern, source, re.M | re.S)
    if not match:
        sys.exit("Missing driver declaration: " + pattern)
    return match[0]


def functions(source, names):
    return "".join(pick(source, r"^[\w ]+ zx279133_" + name + r"\([^;{}]*\)\n\{.*?^\}\n")
                   for name in names.split())


def defines(source, names):
    return "".join(pick(source, r"^#define " + name + r"\b[^\n]*(?<!\\)\n")
                   for name in names.split())


pre = r"""
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
#define U32_MAX UINT32_MAX
#define BIT(n) (1U << (n))
#define GENMASK(h, l) ((UINT32_MAX << (l)) & (UINT32_MAX >> (31 - (h))))
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define clamp_t(t, x, lo, hi) ((t)(x) < (t)(lo) ? (t)(lo) : min_t(t, x, hi))
#define div64_u64(a, b) ((a) / (b))
#define lockdep_assert_held(p) ((void)0)
#define mutex_lock(p) assert(++*(p) == 1)
#define mutex_unlock(p) assert(--*(p) == 0)
"""

declarations = defines(abi, "ZTE_NPPT_SHAPER_PORT ZTE_NPPT_SHAPER_CONTROL_OWNER")
declarations += defines(qh, "ZX279133_QOS_PORTS ZX279133_QOS_PORT_PON")
declarations += defines(qos, "ZX279133_SSCH_RATE_CLOCK_NUM ZX279133_SSCH_RATE_CLOCK_DEN")
declarations += defines(native, "USCH_SQM_TCONT_FIRST USCH_SQM_TCONT_LAST USCH_SQM_PQ_TCONT_LAST")
declarations += defines(hdr, "ZX279133_SSCH_CFG ZX279133_USCH_CFG")
declarations += pick(hdr, r"^#define ZX279133_USCH_PQ_SHARP_EN\b.*?^#define ZX279133_USCH_PQ_SHARP_TCONTS\b[^\n]*\n")
for name in ("ssch_shaper", "ssch_global", "shaper_request", "shaper_status", "red_buffer"):
    declarations += pick(abi, r"^struct zte_nppt_" + name + r" \{.*?^\};\n")
declarations += pick(qh, r"^struct zx279133_shaper_policy \{.*?^struct zx279133_scheduler_policy \{.*?^\};\n")
declarations += pick(qos, r"^static const u8 zx279133_qos_ports\[.*?^\};\n")

model = r"""
struct net_device { int slot; };
struct zx279133_eth {
	u8 *base, pon_mode;
	u32 usch_saved[1];
	int np_ind_lock;
	bool has_pon_port, hardware_prepared, usch_prepared, ssch_prepared;
	bool multi_port_mode, epon_1g_cap_applied, epon_usch_quiesced;
	bool red_prepared, ppu_sqm_ext_active, zx201_tagging;
	struct { const char *id; u64 clk; } clocks[1];
	struct {
		struct zx279133_shaper_policy policy[ZX279133_QOS_PORTS][9];
		struct zx279133_scheduler_policy scheduler[ZX279133_QOS_PORTS];
		bool secsch_configured, secsch_applied;
		u32 secsch_weight[4];
	} qos;
};
static struct zx279133_eth e;
static struct net_device pon = { ZX279133_QOS_PORT_PON };
static bool experimental_sqm;
static u8 qos_live_default_qmask;
static u32 cfg, ram[7][8 * ZX279133_USCH_PQ_SHARP_TCONTS];
static u8 regs[ZX279133_SSCH_CFG + 1];
static int io_failure, fail_writes, errors, writes;
static bool must_disable, stuck;

static u32 readl(u8 *p)
{
	assert(p == regs + ZX279133_USCH_CFG);
	return cfg;
}

static void writel(u32 val, u8 *p)
{
	assert(p == regs + ZX279133_USCH_CFG && e.np_ind_lock);
	if (!stuck)
		cfg = val;
}

static int zx279133_native_usch_ind_io(struct zx279133_eth *eth, u8 n,
				      u16 idx, u32 *val, bool write)
{
	assert(eth == &e && (n == 2 || n == 3 || n == 5 || n == 6));
	assert(idx < (n < 4 ? ARRAY_SIZE(ram[0]) : ZX279133_USCH_TCONT_COUNT));
	if (write && fail_writes) {
		fail_writes--;
		return -ETIMEDOUT;
	}
	if ((write && io_failure == 1) || (!write && io_failure == 4))
		return -ETIMEDOUT;
	if (write) {
		assert(!must_disable || !(cfg & ZX279133_USCH_TCONT_SHARP_EN));
		ram[n][idx] = *val;
		writes++;
	} else {
		*val = ram[n][idx];
		if ((io_failure == 2 && n == 5) || (io_failure == 3 && n == 6))
			*val ^= 1;
	}
	return 0;
}

#define clk_get_rate(c) (c)
#define zx279133_p1376_rate_get() 0
#define zx279133_p1376_stock_rate_get() 0
#define zx279133_nppt_rate_get() 0
#define zx279133_native_usch_global_get(e, g) ((g)->fill_time = 1024, (g)->shaping = true, 0)
#define zx279133_native_ssch_global_get(...) (-EOPNOTSUPP)
#define zx279133_native_ssch_queue_get(...) (-EOPNOTSUPP)
#define zx279133_native_ssch_port_get(...) (-EOPNOTSUPP)
#define zx279133_native_ssch_exact_set(...) (-EOPNOTSUPP)
#define zx279133_native_ssch_disable(...) assert(false)
#define zx279133_native_usch_secsch_set(e, m, s, w) ((void)(w), -EOPNOTSUPP)
#define zx279133_qos_slot(e, d) ((d)->slot)
#define zx279133_qos_scheduler_release(...) (-EOPNOTSUPP)
#define zx279133_qos_scheduler_apply(...) (-EOPNOTSUPP)
#define zx279133_qos_red_restore(...) ((void)0)
#define zx279133_qos_red_apply(...) ((void)0)
#define zx279133_qos_recalc_qmask_locked(...) false
#define zx279133_flow_offload_wan_dl_sync(...) 0
#define zx279133_flow_offload_sqm_sync(...) ((void)0)
#define zx279133_wifi_sync_global_locked(...) ((void)0)
#define zx279133_eram_pre_qmg_block(...) 0U
#define zx279133_ppu_sqm_hooks_set(...) 0
#define zx279133_smmu0_read(e, a, d, ...) ((void)(a), memset(d, 0, sizeof(d)), 0)
#define zx279133_smmu0_write(...) 0
#define synchronize_rcu() ((void)0)
#define dev_err(...) (++errors)
"""

driver = functions(native, """usch_is_epon usch_tcont_is_data usch_ref_tcont
    native_usch_shaper_get native_usch_exact_set native_usch_disable""")
driver += functions(qos, """qos_enabled qos_is_epon qos_cap qos_plan qos_read qos_equal
    qos_write qos_hw_disable qos_sync_epon_1g_cap qos_sync_pon_mode qos_apply
    qos_uncertain qos_set qos_clear qos_stop qos_resume""")
driver += functions(np, "np_sqm_runtime_sync")

tests = r"""
#define PORT ZTE_NPPT_SHAPER_PORT
#define OWNER ZTE_NPPT_SHAPER_CONTROL_OWNER
#define TC ZX279133_USCH_TCONT_SHARP_EN
#define PQ ZX279133_USCH_PQ_SHARP_EN
#define FLAT ZX279133_USCH_FLAT_CFG_MASK
#define POLICY e.qos.policy[ZX279133_QOS_PORT_PON][PORT]
static const struct zte_nppt_shaper_request request = { .rate_kbps = 104500 };

static void init(u8 mode)
{
	e = (struct zx279133_eth){
		.base = regs, .pon_mode = mode, .multi_port_mode = true,
		.usch_prepared = true, .hardware_prepared = true, .has_pon_port = true,
		.clocks = { { "woe1-wclk", 416666666 } },
	};
	cfg = FLAT;
	memset(ram, 0xff, sizeof(ram));
	io_failure = fail_writes = errors = writes = 0;
	stuck = must_disable = experimental_sqm = false;
	zx279133_native_usch_disable(&e, PORT);
	zx279133_qos_sync_pon_mode(&e);
}

static void run(bool enabled)
{
	experimental_sqm = enabled;
	assert(zx279133_np_sqm_runtime_sync(&e, enabled) == 0);
	assert(!e.np_ind_lock);
}

static void start(void)
{
	assert(!zx279133_qos_set(&e, &pon, PORT, OWNER, &request));
	run(true);
	assert(POLICY.status.applied && POLICY.status.hardware.fill == 8226);
	assert((cfg & TC) && !e.epon_1g_cap_applied);
}

static void restart(u8 mode)
{
	init(mode);
	struct zte_nppt_ssch_shaper cap;
	assert(!zx279133_qos_read(&e, pon.slot, PORT, &cap));
	assert(cap.enabled && e.epon_1g_cap_applied && cap.fill == 78720);
	start();
	/* Normal policy stop clears the port before dropping the SQM flags. */
	assert(!zx279133_qos_clear(&e, &pon, PORT, OWNER));
	run(false);
	u32 after = cfg;
	start();
	struct zte_nppt_ssch_shaper saved = POLICY.original;
	int clear = zx279133_qos_clear(&e, &pon, PORT, OWNER);
	run(false);
	int retry = zx279133_qos_clear(&e, &pon, PORT, OWNER);
	int stage = zx279133_qos_set(&e, &pon, PORT, OWNER, &request);
	fprintf(stderr, "mode %u cfg=%#x saved=%u/%u/%d clear=%d retry=%d stage=%d uncertain=%d\n",
		mode, after, saved.fill, saved.cap, saved.enabled, clear, retry, stage,
		POLICY.status.uncertain);
	assert(after == (FLAT | TC) && zx279133_qos_equal(&cap, &saved));
	assert(!clear && !retry && !stage && !errors);
	run(true);
	run(false);
	assert(!zx279133_qos_uncertain(&e) && !POLICY.status.applied);
	assert(cfg == (FLAT | TC) && e.epon_1g_cap_applied);
	assert(ram[5][0] == cap.fill && ram[6][0] == cap.cap);
	assert(ram[5][1] == ZX279133_USCH_SHARP_FILL_MASK);
}

static void retain(void)
{
	/* A failed cap re-apply must not manufacture an enable bit. */
	for (unsigned int bits = 0; bits < 16; bits++) {
		init(1);
		cfg = FLAT | (bits & 1 ? TC : 0) | (bits & 2 ? PQ : 0);
		e.epon_1g_cap_applied = !!(bits & 4);
		e.epon_usch_quiesced = !!(bits & 8);
		io_failure = 1;
		run(false);
		assert(!!(cfg & TC) == ((bits & 5) == 5));
		assert(!!(cfg & PQ) == ((bits & 10) == 10));
	}
	init(4);
	start();
	run(false);
	assert(cfg == FLAT && !e.epon_1g_cap_applied && !errors);
}

static void disabled(void)
{
	struct zte_nppt_ssch_shaper orig = { .fill = 78720, .cap = 16000 };

	init(1);
	start();
	assert(ram[5][0] != orig.fill && ram[6][0] != orig.cap);
	must_disable = true;
	stuck = true;
	writes = 0;
	assert(zx279133_qos_write(&e, pon.slot, PORT, &orig) == -EIO);
	assert(!writes && (cfg & TC));
	stuck = false;
	assert(!zx279133_qos_write(&e, pon.slot, PORT, &orig));
	assert(!(cfg & TC) && ram[5][0] == orig.fill && ram[6][0] == orig.cap);
	assert(ram[5][1] == ZX279133_USCH_SHARP_FILL_MASK);
	assert(ram[6][1] == ZX279133_USCH_SHARP_MAX_MASK);
	zx279133_native_usch_disable(&e, PORT);
	assert(!(cfg & TC) && ram[5][0] == ZX279133_USCH_SHARP_FILL_MASK);
	assert(ram[6][0] == ZX279133_USCH_SHARP_MAX_MASK);

	/* Disabling one queue must leave it open while a peer remains shaped. */
	ram[2][0] = ram[2][1] = 123U;
	ram[3][0] = ram[3][1] = 456U;
	cfg |= PQ;
	assert(!zx279133_native_usch_exact_set(&e, 0, &orig));
	assert(ram[2][0] == ZX279133_USCH_SHARP_FILL_MASK);
	assert(ram[3][0] == ZX279133_USCH_SHARP_MAX_MASK);
	assert((cfg & PQ) && ram[2][1] == 123U && ram[3][1] == 456U);
}

static void fail_first_apply(void)
{
	const struct zte_nppt_ssch_shaper dormant = { .fill = 12345, .cap = 16000 };
	struct zte_nppt_ssch_shaper now;

	/* A staged request has no saved snapshot yet. Fail both the first
	 * application and its rollback, then let the stop path restore it.
	 */
	init(4);
	assert(!zx279133_qos_write(&e, pon.slot, PORT, &dormant));
	assert(!zx279133_qos_set(&e, &pon, PORT, OWNER, &request));
	assert(POLICY.status.configured && !POLICY.status.applied);
	fail_writes = 2;
	experimental_sqm = true;
	assert(zx279133_np_sqm_runtime_sync(&e, true) == -EUCLEAN);
	assert(!fail_writes && !POLICY.status.applied);
	assert(!zx279133_qos_read(&e, pon.slot, PORT, &now));
	assert(zx279133_qos_equal(&now, &dormant));
	assert(zx279133_qos_equal(&POLICY.original, &dormant));

	/* When all writes fail, even restoring the 1G cap is unverified.
	 * Its old flag must not keep the port enabled across a stop.
	 */
	init(1);
	assert((cfg & TC) && e.epon_1g_cap_applied);
	assert(!zx279133_qos_set(&e, &pon, PORT, OWNER, &request));
	io_failure = 1;
	experimental_sqm = true;
	assert(zx279133_np_sqm_runtime_sync(&e, true) == -EUCLEAN);
	assert(POLICY.status.uncertain && !POLICY.status.applied);
	run(false);
	assert(POLICY.status.uncertain && !(cfg & TC) && !e.epon_1g_cap_applied);
	io_failure = 0;
	assert(!zx279133_qos_clear(&e, &pon, PORT, OWNER));
	assert(!zx279133_qos_uncertain(&e) && (cfg & TC) && e.epon_1g_cap_applied);

	/* An update of an active policy must keep its original baseline. */
	init(1);
	start();
	const struct zte_nppt_ssch_shaper cap = POLICY.original;
	const struct zte_nppt_shaper_request update = { .rate_kbps = 50000 };
	fail_writes = 2;
	assert(zx279133_qos_set(&e, &pon, PORT, OWNER, &update) == -EUCLEAN);
	assert(POLICY.status.uncertain && zx279133_qos_equal(&cap, &POLICY.original));
	assert(!zx279133_qos_clear(&e, &pon, PORT, OWNER));
}

static void fail_restore(int fault)
{
	init(1);
	start();
	io_failure = fault;
	run(false);
	assert(errors && POLICY.status.uncertain && !POLICY.status.applied);
	assert(zx279133_qos_clear(&e, &pon, PORT, OWNER) == -EUCLEAN);
	assert(zx279133_qos_set(&e, &pon, PORT, OWNER, &request) == -EUCLEAN);
	io_failure = 0;
	assert(!zx279133_qos_clear(&e, &pon, PORT, OWNER));
	assert(!zx279133_qos_uncertain(&e));
}

int main(void)
{
	restart(1);
	restart(0);
	retain();
	disabled();
	fail_first_apply();
	fail_restore(1); /* write timeout */
	fail_restore(2); /* fill mismatch */
	fail_restore(3); /* cap mismatch */
	fail_restore(4); /* read timeout */
	puts("PASS PON shaper restore, restart, quiesce and fault handling");
	return 0;
}
"""

with tempfile.TemporaryDirectory() as tmp:
    source, exe = Path(tmp) / "test.c", Path(tmp) / "test"
    source.write_text(pre + declarations + model + driver + tests)
    flags = ["-std=gnu11", "-Wall", "-Wextra", "-Werror", "-O2", "-UNDEBUG"]
    subprocess.run(shlex.split(os.environ.get("CC", "cc")) + flags + ["-o", exe, source], check=True)
    sys.exit(subprocess.run([exe]).returncode)
