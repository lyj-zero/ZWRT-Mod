/* SPDX-License-Identifier: GPL-2.0-only */
/* A controller learns the local port. VLAN policy concerns the agent's ports. */
#define ZMESHD_NO_MAIN 1
#include "../src/daemon/zmeshd_main.c"

#include <assert.h>

static void check_path(struct zmeshd_state *st, zmesh_backhaul_tier_t tier, const char *port)
{
	static char json[4096];
	char field[64];

	assert(st->nodes[0].backhaul == tier);
	assert(strcmp(st->nodes[0].backhaul_port, "lan4") == 0);
	assert(format_nodes_json(st, json, sizeof(json)) > 0U);
	(void)snprintf(field, sizeof(field), "\"backhaul_port\":\"%s\"", port);
	assert(strstr(json, field));
	(void)snprintf(field, sizeof(field), "\"backhaul_type\":\"%s\"", backhaul_name(tier));
	assert(strstr(json, field));
}

int main(void)
{
	static struct zmesh_node_ir in = {
		.al_mac = { 0x02, 0x00, 0x00, 0x00, 0x00, 0x11 }, .role = ZMESH_ROLE_AGENT,
		.hops = 1U, .backhaul_port = "lan4"
	};
	struct zmesh_port_vlan_cfg vlan = {
		.port_name = "lan1", .mode = ZMESH_PVLAN_MODE_ACCESS, .pvid = 20U
	};
	struct zmeshd_state *st = zmeshd_state_alloc();
	char root[] = "/tmp/zmesh-fdb-XXXXXX", dir[64], path[80];
	struct zmesh_br_fdb_rec fdb = { .port_no = 1U };
	char *ifname;
	FILE *fp;

	assert(st && mkdtemp(root));
	(void)snprintf(dir, sizeof(dir), "%s/br-lan", root);
	(void)snprintf(path, sizeof(path), "%s/brforward", dir);
	assert(mkdir(dir, 0700) == 0);
	(void)snprintf(st->dp.sysfs_root, sizeof(st->dp.sysfs_root), "%s", root);
	zmeshd_net_init(&st->net, "br-lan", 0U);
	st->net.l2_active = true;
	st->net.slave_count = 1U;
	st->net.slave_ifidx[0] = 5;
	st->dp.slave_port_no[0] = 1U;
	ifname = st->net.slave_ifname[0];
	memcpy(fdb.mac_addr, in.al_mac, sizeof(fdb.mac_addr));
	fp = fopen(path, "wb");
	assert(fp && fwrite(&fdb, sizeof(fdb), 1U, fp) == 1U);
	assert(fclose(fp) == 0);

	/* An entry from before discovery no longer receives STA roam events. */
	zmeshd_datapath_record_sta_port(&st->dp, in.al_mac, 4U, "wds0", 1U);
	assert(upsert_node_idx(st, &in, NULL) == 0);
	strcpy(ifname, "lan1");
	fdb_backhaul_tick(st, 2000U);
	check_path(st, ZMESH_LINK_WIRED, "lan1");
	assert(zmesh_ac_validate_node_port_vlans(&st->nodes[0], 1U, &vlan, 1U, NULL, 0U) == ZMESH_OK);
	strcpy(vlan.port_name, "lan4");
	assert(zmesh_ac_validate_node_port_vlans(&st->nodes[0], 1U, &vlan, 1U, NULL, 0U) == ZMESH_ERR_INVAL);

	/* A regular discovery frame keeps a live WDS path. A wired move wins. */
	strcpy(ifname, "phy1-ap0.sta1");
	fdb_backhaul_tick(st, 3000U);
	check_path(st, ZMESH_LINK_WIRED, "lan1");
	fdb_backhaul_tick(st, 4000U);
	assert(upsert_node_idx(st, &in, NULL) == 0);
	check_path(st, ZMESH_LINK_WIFI_4ADDR, "phy1-ap0.sta1");
	strcpy(ifname, "fttr0");
	fdb_backhaul_tick(st, 6000U);
	check_path(st, ZMESH_LINK_WIRED, "fttr0");

	/* Ordinary APs and 802.11s ports invalidate an old FDB observation
	 * without providing new WDS or Ethernet evidence. */
	strcpy(ifname, "wds1");
	fdb_backhaul_tick(st, 8000U);
	check_path(st, ZMESH_LINK_WIFI_4ADDR, "wds1");
	strcpy(ifname, "phy1-ap0");
	fdb_backhaul_tick(st, 10000U);
	check_path(st, ZMESH_LINK_WIRED, "");
	strcpy(ifname, "phy1-mesh0");
	fdb_backhaul_tick(st, 12000U);
	check_path(st, ZMESH_LINK_WIRED, "");

	/* A new session cannot inherit the previous path. */
	strcpy(ifname, "apcli0");
	fdb_backhaul_tick(st, 14000U);
	check_path(st, ZMESH_LINK_WIFI_4ADDR, "apcli0");
	st->nodes[0].online = false;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	check_path(st, ZMESH_LINK_WIRED, "");

	/* Do not infer the remote hop or override telemetry from the node. */
	in.hops = 2U;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	fdb_backhaul_tick(st, 16000U);
	check_path(st, ZMESH_LINK_WIRED, "");
	in.hops = 1U;
	in.link_tier = ZMESH_LINK_80211S + 1U;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	fdb_backhaul_tick(st, 18000U);
	check_path(st, ZMESH_LINK_80211S, "");

	/* Discovery without telemetry keeps this session's explicit report,
	 * but a reconnect may use a completely different path. */
	in.link_tier = 0U;
	in.hops = 0U;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	check_path(st, ZMESH_LINK_80211S, "");
	st->nodes[0].online = false;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	fdb_backhaul_tick(st, 20000U);
	assert(st->nodes[0].link_tier == 0U);
	check_path(st, ZMESH_LINK_WIFI_4ADDR, "apcli0");

	in.hops = 2U;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	in.hops = 0U;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	fdb_backhaul_tick(st, 22000U);
	assert(st->nodes[0].hops == 2U);
	check_path(st, ZMESH_LINK_WIRED, "");
	st->nodes[0].online = false;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	fdb_backhaul_tick(st, 24000U);
	assert(st->nodes[0].hops == 0U);
	check_path(st, ZMESH_LINK_WIFI_4ADDR, "apcli0");

	/* Offline nodes keep their last known path for display. The next
	 * report can precede age_nodes() observing their return. */
	in.link_tier = ZMESH_LINK_80211S + 1U;
	in.hops = 2U;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	st->nodes[0].online = false;
	age_nodes(st, 25000U);
	check_path(st, ZMESH_LINK_80211S, "");
	assert(st->nodes[0].hops == 2U);
	in.link_tier = ZMESH_LINK_WIFI_MTK_IE + 1U;
	in.hops = 1U;
	assert(upsert_node_idx(st, &in, NULL) == 0);
	age_nodes(st, 26000U);
	assert(st->nodes[0].hops == 1U);
	check_path(st, ZMESH_LINK_WIFI_MTK_IE, "");

	/* Some modules mark a node online directly or use the host callback. */
	st->nodes[0].online = false;
	age_nodes(st, 27000U);
	st->nodes[0].online = true;
	age_nodes(st, 28000U);
	fdb_backhaul_tick(st, 28000U);
	check_path(st, ZMESH_LINK_WIFI_4ADDR, "apcli0");
	assert(upsert_node_idx(st, &in, NULL) == 0);
	st->nodes[0].online = false;
	assert(host_find_or_add_node(st, in.al_mac, "zmesh_ext") == &st->nodes[0]);
	fdb_backhaul_tick(st, 30000U);
	check_path(st, ZMESH_LINK_WIFI_4ADDR, "apcli0");

	/* Telemetry can itself be the first packet from a new node. */
	in.al_mac[5]++;
	in.link_tier = ZMESH_LINK_80211S + 1U;
	assert(upsert_node_idx(st, &in, NULL) == 1);
	assert(st->nodes[1].backhaul == ZMESH_LINK_80211S);

	zmeshd_state_free(st);
	assert(unlink(path) == 0 && rmdir(dir) == 0 && rmdir(root) == 0);
	puts("[PASS] Local FDB path, remote VLAN guard, WDS moves and reported backhaul");
	return 0;
}
