/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * test_backhaul_netns.c — zmesh_backhaul_sys.c on real Linux bridges
 *
 * One network namespace: br-lan is the slave, br-c the controller. The fibre
 * (pon - fttr0) and the mesh (mesh0 - meshc) are veth pairs. Needs ip and
 * unprivileged user namespaces, is skipped without them.
 */
#define _GNU_SOURCE
#undef NDEBUG
#include "zmesh_backend_zwrt.h"
#include "zmesh_backhaul.h"

#include <arpa/inet.h>
#include <assert.h>
#include <fcntl.h>
#include <linux/if_packet.h>
#include <net/ethernet.h>
#include <net/if.h>
#include <poll.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

static struct zmesh_bh_sys sys;
static struct zmesh_backhaul bh;
static uint8_t ctrl[6];
static int cs = -1, ls = -1;	/* br-c: sends; br-lan: receives */
static uint64_t ctrl_seen, last_disc;

static bool put(const char *path, const char *s)
{
	int fd = open(path, O_WRONLY);
	bool ok = fd >= 0 && write(fd, s, strlen(s)) == (ssize_t)strlen(s);

	if (fd >= 0)
		(void)close(fd);
	return ok;
}

static unsigned long long get(const char *path)
{
	unsigned long long v = 0;
	FILE *fp = fopen(path, "r");

	if (!fp)
		return ~0ULL;
	assert(fscanf(fp, "%llu", &v) == 1);
	(void)fclose(fp);
	return v;
}

#define NET "/sys/class/net/"

static bool enter_ns(void)
{
	char map[64];
	unsigned int uid = getuid(), gid = getgid();

	if (unshare(CLONE_NEWUSER | CLONE_NEWNET | CLONE_NEWNS) != 0)
		return false;
	(void)put("/proc/self/setgroups", "deny");
	(void)snprintf(map, sizeof(map), "0 %u 1", uid);
	if (!put("/proc/self/uid_map", map))
		return false;
	(void)snprintf(map, sizeof(map), "0 %u 1", gid);
	if (!put("/proc/self/gid_map", map))
		return false;
	return mount("sysfs", "/sys", "sysfs", 0, NULL) == 0;
}

static void sh(const char *cmd)
{
	if (system(cmd) != 0) {
		fprintf(stderr, "failed: %s\n", cmd);
		abort();
	}
}

static int raw(const char *dev, uint16_t proto)
{
	struct sockaddr_ll sll = {
		.sll_family = AF_PACKET, .sll_protocol = htons(proto),
		.sll_ifindex = (int)if_nametoindex(dev),
	};
	int fd = socket(AF_PACKET, SOCK_RAW | SOCK_NONBLOCK, 0);

	assert(fd >= 0 && bind(fd, (struct sockaddr *)&sll, sizeof(sll)) == 0);
	return fd;
}

static void discovery(void)
{
	uint8_t f[60] = { 0x01, 0x80, 0xC2, 0x00, 0x00, 0x13 };

	memcpy(f + 6, ctrl, 6);
	f[12] = 0x89;
	f[13] = 0x3A;
	assert(send(cs, f, sizeof(f), 0) == (ssize_t)sizeof(f));
}

/* The main loop of the agent; the controller is heard once a second */
static void run(unsigned int ms, enum zmesh_bh_state until)
{
	uint64_t end = zmesh_mono_ms() + ms;
	uint8_t buf[256];

	while (zmesh_mono_ms() < end && bh.state != until) {
		struct pollfd p[2] = {
			{ .fd = sys.fd, .events = POLLIN },
			{ .fd = sys.nl_fd, .events = POLLIN },
		};
		struct sockaddr_ll from;
		socklen_t fl = sizeof(from);
		uint64_t now;

		(void)poll(p, 2, 50);
		now = zmesh_mono_ms();
		if (now >= last_disc + 1000U) {
			discovery();
			last_disc = now;
		}
		while (recvfrom(ls, buf, sizeof(buf), 0, (struct sockaddr *)&from, &fl) > 0)
			if (from.sll_pkttype != PACKET_OUTGOING && memcmp(buf + 6, ctrl, 6) == 0)
				ctrl_seen = now;
		zmesh_bh_sys_sockets(&sys, bh.state != ZMESH_BH_OFF, zmesh_bh_need_tap(&bh, now));
		zmesh_bh_sys_rx(&sys, &bh);
		zmesh_bh_tick(&bh, now, ctrl_seen);
	}
}

static unsigned long long frames(unsigned int ms)
{
	unsigned long long a = get(NET "br-c/statistics/rx_packets"), b;

	discovery();
	(void)usleep(ms * 1000U);
	b = get(NET "br-c/statistics/rx_packets");
	return b - a;
}

int main(void)
{
	static const uint8_t id[6] = { 0x02, 0, 0, 0, 0, 0x22 };
	struct zmesh_bh_cfg c = { .mode = ZMESH_BH_MODE_AUTO, .channel = 36 };
	char dir[] = "/tmp/zmesh-bh-ns-XXXXXX", cmd[160];
	FILE *fp;

	if (!enter_ns() || system("ip link add br-c type bridge 2>/dev/null") != 0) {
		printf("test_backhaul_netns: SKIPPED (no namespace or ip)\n");
		return 0;
	}
	assert(mkdtemp(dir));
	sh("ip link set br-c up; ip link add br-lan type bridge && ip link set br-lan up;"
	   "ip link add pon type veth peer name fttr0 && ip link add lan1 type veth peer name pc1;"
	   "ip link set fttr0 master br-c; ip link set pon master br-lan; ip link set lan1 master br-lan;"
	   "for i in fttr0 pon lan1 pc1; do ip link set $i up; done");

	/* A port of a dormant device is disabled until the device is up */
	sh("ip link add t0 type veth peer name t1 && ip link set t0 up && ip link set t1 up &&"
	   "ip link set t0 state dormant && ip link set t0 master br-lan");
	assert(get(NET "t0/brport/state") == 0ULL);
	sh("ip link set t0 state up");
	assert(get(NET "t0/brport/state") == 3ULL);
	sh("ip link del t0");

	zmesh_bh_sys_init(&sys, "br-lan", dir);
	(void)snprintf(sys.helper, sizeof(sys.helper), "%s/helper", dir);
	sys.detect = zmesh_agent_backend_zwrt_ops()->detect_backhaul;
	fp = fopen(sys.helper, "w");
	assert(fp);
	fputs("#!/bin/sh\n"
	      "[ \"$1\" = down ] && { ip link del mesh0; exit 0; } 2>/dev/null\n"
	      "[ -e /sys/class/net/mesh0 ] && exit 0\n"
	      "ip link add mesh0 type veth peer name meshc\n"
	      "ip link set meshc master br-c; ip link set meshc up; ip link set mesh0 up\n", fp);
	(void)fclose(fp);
	assert(chmod(sys.helper, 0700) == 0);
	{
		uint8_t frame[6];
		char mac[18] = "";

		fp = fopen(NET "br-c/address", "r");
		assert(fp && fscanf(fp, "%17s", mac) == 1 && zmesh_parse_mac(mac, frame));
		(void)fclose(fp);
		/* A fixed MAC: it must not follow the ports */
		(void)snprintf(cmd, sizeof(cmd), "ip link set br-c address %s", mac);
		sh(cmd);
		memcpy(ctrl, frame, 6);
	}
	cs = raw("br-c", 0);
	ls = raw("br-lan", ZMESH_ETH_P_1905);

	memcpy(c.ctrl, ctrl, 6);
	strcpy(c.mesh_id, "m");
	strcpy(c.key, "0123456789");
	zmesh_bh_init(&bh, &zmesh_bh_sys_ops, &sys, id, 7U);
	bh.verbose = true;
	zmesh_bh_set_cfg(&bh, &c, zmesh_mono_ms());
	run(3000, ZMESH_BH_LISTEN);
	assert(bh.state == ZMESH_BH_WIRED && if_nametoindex("mesh0") == 0U);

	for (int i = 0; i < 2; i++) {
		sh("ip link set fttr0 down");
		run(20000, ZMESH_BH_ACTIVE);
		assert(bh.state == ZMESH_BH_ACTIVE);
		assert(get(NET "mesh0/brport/isolated") == 1ULL);
		assert(get(NET "mesh0/brport/state") == 3ULL);
		assert(get(NET "pon/brport/isolated") == 1ULL);
		assert(get(NET "lan1/brport/isolated") == 0ULL);
		run(3000, ZMESH_BH_OFF);
		assert(bh.state == ZMESH_BH_ACTIVE && zmesh_mono_ms() < ctrl_seen + 2000U);

		/* The fibre is back and the agent does nothing: still no loop */
		sh("ip link set fttr0 up");
		assert(frames(500) < 100ULL);
		run(3000, ZMESH_BH_WIRED);
		assert(bh.state == ZMESH_BH_WIRED);
		assert(access(NET "mesh0/brport", F_OK) != 0);
		assert(get(NET "pon/brport/isolated") == 0ULL);
		run(1500, ZMESH_BH_OFF);
		assert(if_nametoindex("mesh0") == 0U && access(sys.marker, F_OK) != 0);
	}

	/* A crash leaves mesh0 and closed ports: the next start removes them */
	sh("ip link set fttr0 down");
	run(20000, ZMESH_BH_ACTIVE);
	assert(bh.state == ZMESH_BH_ACTIVE);
	{
		struct zmesh_bh_sys again;

		zmesh_bh_sys_init(&again, "br-lan", dir);
		(void)snprintf(again.helper, sizeof(again.helper), "%s", sys.helper);
		zmesh_bh_sys_recover(&again);
		assert(access(NET "mesh0/brport", F_OK) != 0);
		assert(get(NET "pon/brport/isolated") == 0ULL);
		zmesh_bh_sys_exit(&again);
		assert(if_nametoindex("mesh0") == 0U);
	}

	/* What this is about: without the flags one frame goes round for ever */
	sh("ip link set fttr0 up; ip link add mesh0 type veth peer name meshc;"
	   "ip link set meshc master br-c; ip link set mesh0 master br-lan;"
	   "ip link set meshc up; ip link set mesh0 up");
	assert(frames(300) > 1000ULL);
	sh("ip link set mesh0 down");

	zmesh_bh_stop(&bh, zmesh_mono_ms());
	zmesh_bh_sys_exit(&sys);
	(void)unlink(sys.helper);
	(void)rmdir(dir);
	printf("test_backhaul_netns: OK\n");
	return 0;
}
