# SPDX-License-Identifier: GPL-2.0-only
"""Run the daemon's datapath sync with mocked sysfs and a monotonic clock."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

src = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1] / 'src'
daemon = (src / 'zte_fttrd.c').read_text(encoding='utf-8')
# Stub the reboot guard, which normally touches persistent files. Keep
# the real context, upstream timer, flag reads and sync functions.
def routine(name):
    start = daemon.rindex('\n', 0, daemon.index(name + '('))
    return daemon[start:daemon.index('\n}\n', start) + 3]

write = (routine('write_sysfs_value') if 'write_sysfs_value(' in daemon else '') + routine('write_sysfs_str')
sync = daemon[daemon.index('\n#define FTTR_UP_HW\t'):daemon.index('\nvoid fttr_flush_onu_datapath(')]
harness = r'''
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "zte_fttrd.h"

static struct fttr_ctx ctx;
static int64_t fake_now;
static const char *paths[] = {
	"fttr_up_hw", "fttr_hairpin", "hairpin_mode", "fttr_onu_mask", "fttr_up_hw_active",
	"multicast_to_unicast"
};
enum { UP, DEV, BR, MASK, ACTIVE, MCAST };
static const char *values[] = { "1\n", "1\n", "1\n", "0x00000000\n" };
static int missing = BR, denied = -1, partial = -1, opened = -1;
static int close_error = -1;
static char active = '1', mcast = '0';
static unsigned seen, mcast_writes;
static bool can_enable = true, writing;

static int mock_open(const char *path, int flags)
{
	for (int fd = UP; fd <= MCAST; fd++) {
		if (strcmp(strrchr(path, '/') + 1, paths[fd]))
			continue;
		writing = (flags & O_ACCMODE) == O_WRONLY;
		assert(flags == (O_CLOEXEC | (writing ? O_WRONLY : O_RDONLY)));
		assert(fd == MCAST || (writing == (fd <= MASK) && !(seen & (1U << fd))));
		assert(opened < 0);
		if (fd == missing) {
			seen |= 1U << fd;
			errno = ENOENT;
			return -1;
		}
		opened = fd;
		return fd;
	}
	abort();
}

static ssize_t mock_write(int fd, const void *buf, size_t n)
{
	assert(writing && fd == opened);
	if (fd == MCAST) {
		const char *s = buf;
		assert((seen & (1U << MCAST)) && n == 2 && s[1] == '\n');
		assert(s[0] == '0' || s[0] == '1');
		mcast_writes++;
		mcast = s[0];
		return n;
	}
	assert(fd == opened && fd >= UP && fd <= MASK);
	assert(!(seen & (1U << fd)));
	seen |= 1U << fd;
	assert(n == strlen(values[fd]) && !memcmp(buf, values[fd], n));
	if (fd == denied) {
		errno = EACCES;
		return -1;
	}
	return fd == partial ? n - 1 : n;
}

static ssize_t mock_read(int fd, void *buf, size_t n)
{
	assert(!writing && fd >= ACTIVE && opened == fd && n >= 1);
	assert(fd == MCAST || !(seen & (1U << fd)));
	seen |= 1U << fd;
	*(char *)buf = fd == ACTIVE ? active : mcast;
	return 1;
}

static int mock_close(int fd)
{
	assert(fd >= 0 && opened == fd && (seen & (1U << fd)));
	opened = -1;
	if (writing && fd == close_error) {
		errno = EIO;
		return -1;
	}
	return 0;
}

#define open mock_open
#define read mock_read
#define write mock_write
#define close mock_close
#define fttr_up_hw_allowed(ctx) can_enable
#define access(path, flags) (assert((flags) == F_OK && !strcmp((path), FTTR_UP_HW)), 0)
#define fttr_mono_sec() fake_now
''' + write + routine('read_small_file') + sync + r'''
static void step(bool force, unsigned expected)
{
	seen = 0;
	fttr_sync_datapath_sysfs(&ctx, force);
	if (opened != -1 || seen != (expected | (1U << MCAST)))
		fprintf(stderr, "observed writes/reads %#x, expected %#x\n",
			seen, expected | (1U << MCAST));
	assert(opened == -1 && seen == (expected | (1U << MCAST)));
}

int main(void)
{
	const unsigned hp = (1U << BR) | (1U << DEV);
	const unsigned data = hp | (1U << MASK);
	const unsigned all = data | (1U << UP) | (1U << ACTIVE);

	/* Bridge joins late. Missing brport must not reprogram the mask
	 * or change the existing 60-second upstream check.
	 */
	ctx.cfg.hw_upstream = ctx.cfg.hairpin = true;
	step(false, all);
	fake_now = 59;
	step(false, 1U << BR);
	fake_now = 60;
	step(false, (1U << BR) | (1U << ACTIVE));
	missing = -1;
	step(false, 1U << BR);
	step(false, 0);

	close_error = BR;
	step(true, all);
	close_error = -1;
	step(false, 1U << BR);
	step(false, 0);

	/* A forced write invalidates earlier success, even at the same value. */
	denied = DEV;
	partial = MASK;
	step(true, all);
	partial = -1;
	step(false, (1U << DEV) | (1U << MASK));
	step(false, 1U << DEV);

	/* Reapply the new policy instead of retrying a stale value. */
	denied = -1;
	ctx.cfg.hairpin = false;
	values[BR] = values[DEV] = "0\n";
	step(false, data);
	ctx.onus[0] = (struct fttr_onu){
		.present = true, .online = true, .auth_state = FTTR_AUTH_OK, .onu_id = 3,
	};
	values[MASK] = "0x00000008\n";
	step(false, data);
	ctx.cfg.hw_upstream = false;
	values[UP] = "0\n";
	step(true, data | (1U << UP));
	fake_now += 59;
	step(false, 0);

	/* An inactive hardware path is still rechecked after a failed enable. */
	ctx.cfg.hw_upstream = true;
	values[UP] = "1\n";
	denied = UP;
	fake_now++;
	step(false, (1U << ACTIVE) | (1U << UP));
	denied = -1;
	active = '0';
	fake_now += 59;
	step(false, 0);
	fake_now++;
	step(false, (1U << ACTIVE) | (1U << UP));
	step(false, 0);
	can_enable = false;
	values[UP] = "0\n";
	step(true, all);
	assert(!ctx.last_hw_upstream);
	can_enable = true;
	values[UP] = "1\n";
	fake_now += 60;
	step(false, (1U << ACTIVE) | (1U << UP));
	assert(ctx.last_hw_upstream);

	/* Undo our own successful multicast write even if close reports
	 * an error. Leave an externally enabled flag alone.
	 */
	assert(!mcast_writes);
	strcpy(ctx.onus[0].model, "G1615");
	close_error = MCAST;
	step(false, 0);
	assert(mcast == '1' && mcast_writes == 1 && ctx.mcast_uc_owned);
	close_error = -1;
	ctx.onus[0].model[0] = 0;
	step(false, 0);
	assert(mcast == '0' && mcast_writes == 2 && !ctx.mcast_uc_owned);
	mcast = '1';
	strcpy(ctx.onus[0].model, "G2715");
	step(false, 0);
	ctx.onus[0].model[0] = 0;
	step(false, 0);
	assert(mcast == '1' && mcast_writes == 2 && !ctx.mcast_uc_owned);
	puts("PASS FTTR datapath retry, force, config, upstream timer and multicast ownership");
	return 0;
}
'''

with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp) / 'test_datapath_sysfs'
    subprocess.run([os.environ.get('CC', 'cc'), '-std=gnu11', '-Wall', '-Wextra',
                    '-Werror', '-I', str(src), '-x', 'c', '-', '-o', str(exe)],
                   input=harness, text=True, check=True)
    subprocess.run([str(exe)], cwd=tmp, check=True)
