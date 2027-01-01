# 回归方法与结果

[返回复核表](README.md)

以 `aa819296f2` 为修复前的基线。以下是 Linux 隔离环境中的补丁重放、主机测试与模拟数据结果。主机夹具不驱动真实射频、光模块或硬件复位。

## mt76

从包 Makefile 指定的 `d51a5f8f` 源码准备两份独立目录。`MT_BEFORE` 应用到 437 之前，`MT_AFTER` 应用所有补丁。以下命令从仓库根目录运行。

```sh
mt=package/kernel/mt76
python3 "$mt/tests/verify_vow_atf.py" "$MT_BEFORE" "$mt"/patches/437-*.patch
python3 "$mt/tests/test_twt.py" "$MT_BEFORE" "$MT_AFTER"
python3 "$mt/tests/test_tx_tokens.py" "$MT_AFTER"
```

重放 30 份补丁，新增 437 至 439 无偏移。MT7915 的 27 个 VOW 用例中，误报成功从 6 个降为 0，另有 21 个 MT7996 对照用例。两条 TWT 路径都覆盖连续失败、成功重试、16 个名额复用与并发操作。令牌测试检查 262,144 次锁内快照。

## hostapd

`HAPD_AFTER` 指向已合入包内覆盖文件和全部补丁的 `ca266cc2` 源码目录。需要时把 `UCODE_INCLUDE` 设为包含 `ucode/lib.h` 的头文件目录。

```sh
ha=package/network/services/hostapd
for cc in gcc clang
do
    HOSTCC="$cc" "$ha/tests/test-acs.sh" "$HAPD_AFTER"
    HOSTCC="$cc" python3 "$ha/tests/test_cac.py" "$ha/src/src/ap/ubus.c"
done
```

181 份补丁在禁止模糊匹配时重放成功。已有补丁出现 12 处行号偏移，471 无偏移。相同的 45 个场景在基线上通过 10 个，修正后 GCC 与 Clang 各通过 45 个。覆盖缺测、发送时间、BSS 回退、允许列表、自动模式、HT40 正负偏移及 EHT 打孔。CAC 分别通过 864 组检查。60 秒的 CAC 在第 61 秒仍标记为活动时，剩余时间由 4,294,967,295 秒变成 0 秒。

## ZMesh 和 PON

- [ZMesh 的独立测试配方](../../../package/fxfall/zmesh/zmesh/Makefile.standalone)中运行 `test_zmesh_roam_m2`、`test_zmesh_roam_matrix` 和 `test_ac_vlan_uplink_wids`。设置 `ZMESH_UCODE` 指向可执行的主机 ucode。GCC 和 Clang 都启用地址及未定义行为检查。两种本地重复 BSSID 顺序、远端状态缺失、手动指定信道、邻居表更新和负载均衡均有覆盖。
- Linux 需要 libubus、libubox、json-c 和可执行的 ucode。分别执行 `sh package/zte/zte-pon-tools/tests/run_tests.sh gcc` 与 `sh package/zte/zte-pon-tools/tests/run_tests.sh clang`。两轮均通过。另用地址及未定义行为检查运行 `test_flow_limit.c`。覆盖单播和组播共用容量、满表后的重复项合并、恢复后再告警、MIB 重置后直接再次超限。

## 上机时的验收条件

[1 月 2 日 03:59 的 ZMesh 与 NNP 实测](bench-eb5bc3eb88.md) · `eb5bc3eb88`。配置重试、角色切换、端口恢复、光回程和无线实测，附未验证的接入场景。

[1 月 1 日 22:11 的 ZMesh 与 NNP 实测](bench-1d9b943bf1.md) · `1d9b943bf1`。四台升级、空闲千兆口启动状态、双频传输和漫游、接收索引及有线复测。

[1 月 1 日 17:50 的 FTTR 节点与网络实测](bench-92d6f6c8a7.md) · `92d6f6c8a7`。四台已刷入，8 个接入点均完成传输，另列漫游未成功的方向和有线收包波动。

[1 月 1 日 11:23 的应用限速与双频实测](bench-8a9aa50c85.md) · `8a9aa50c85`。四台定向规则增删通过，未开启全网限速。共记录 12 轮指定的切换建议，8 次到达目标并保持至采样结束。这组探测共收到 1,452/1,452 个探测包。

[1 月 1 日 02:31 的光回程和双频实测](bench-9348e21ce0.md) · `9348e21ce0`。向同一部手机发出 22 次切换建议，9 次到达目标并保持到采样结束。G100P 组 5 GHz 从机回主机 6 次均被手机拒绝（状态 7）。

[1 月 1 日 00:32 的四台升级和手机复测](bench-451199273f.md) · `451199273f`。向同一部手机发出 16 次切换建议，9 次切换并保持在指定目标。6 次返回状态 7，另有 1 次短暂关联后回到原有网络。5 GHz 从机回主机并保持连接的次数，G100P 组为 0/6，AV5 组为 1/1。

[12 月 31 日 22:48 的四台升级和手机复测](bench-604aecc728.md) · `604aecc728`。19 次建议中 11 次切换，G100P 组 5 GHz 从机回主机仅 1/6。

[ZMesh、APK 归档回归和四台升级验收](bench-40b7623a83.md)区分了第三方从机的模拟结果和现有台架的实测。

[双频、实际切换和转发记录](bench-561c8e6f99.md)包含此次已测项目。真实雷达、故障注入、运营商侧冷启动和超限业务仍需对应条件才能复核。

先核对准确机型、闪存规格、版本和恢复路径。镜像的校验和与升级工具预检只能确认文件及兼容性检查结果。实际业务需要进一步观察以下行为。

1. 在 5 GHz 选频和 CAC 期间，同时检查状态、倒计时、主从邻居表以及下发给终端的帧。恢复后核对目标重新进入候选池。
2. 在 G100P 的同一负载下分别采集主机令牌、硬件计数和吞吐。出现实际恢复事件时，确认会话和令牌按预期回收。
3. 在隔离测试光路核对 32 条以内和超限配置的真实转发、告警次数与重注册后的结果。使用独立的收发计数确认额外流的影响。
