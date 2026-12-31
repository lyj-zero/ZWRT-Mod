# FTTR 主猫同口回送只读核对

从光猫下的终端拿不到 IPv4 时，先在主猫上记录已保存的配置和当前开关。将 [fttr-hairpin.uc](fttr-hairpin.uc) 放到主猫临时目录后运行。需要 ucode 的 `fs` 和 `uci` 模块。

```sh
ucode /tmp/fttr-hairpin.uc
```

每次只输出一行 JSON，不发网络报文，不改配置，也不收集抓包。可在复现前后各运行一次，附机型、固件版本和是否需要跨从机互访。请勿上传 UCI 文件、账号、地址或原始日志。

| 字段 | 读数来源和含义 |
| --- | --- |
| `uci_enabled`、`uci_hairpin` | [已保存配置](../../package/zte/zte-fttrd/files/zte_fttr.config)中 FTTR 总开关和互访开关。直接读取 `/etc/config/zte_fttr`，不叠加临时 UCI 改动，也不能据此确认服务已加载该配置。 |
| `hairpin_mode` | `fttr0/brport/hairpin_mode`，Linux 网桥是否允许从同一端口转发出去。 |
| `fttr_hairpin` | `fttr0/device/fttr_hairpin`，[驱动](../../package/kernel/nnp/src/nnp_kmod.c)保存的互访开关。这个值不能证明芯片已按该设置转发。 |
| `fttr_up_hw_active` | `fttr0/device/fttr_up_hw_active`，驱动报告的上行硬件路径活动状态。它不能证明某条 DHCP 报文走了硬件。 |

两个 UCI 字段各有对应的 `_state`。只有 `explicit` 才给出已保存的数字 0 或 1。其余填 `null`。在唯一且名为 `global` 的 `fttr` 段中缺少选项时，按[服务默认值](../../package/zte/zte-fttrd/src/zte_fttrd.c)标记 `default_off`（FTTR）或 `default_on`（互访）。总开关关闭时，其他读数仍可能存在。

配置不可读、找不到 `fttr` 段、存在多个或名称不符的段、值不规范时，状态分别为 `unreadable`、`missing_section`、`ambiguous`、`invalid`。以上情况或任一系统读数未知时，保留其余结果并退出 1。退出 0 只表示读数齐全或缺项有明确默认值。各项依次读取，切换设置时可能跨越两个状态。

## 如何对照 G1615 的反馈

[上游 #885 的三组记录](https://github.com/fxfall/ZWRT/issues/885#issuecomment-8261227198)均来自 G7615AV5 主猫与原厂 G1615 上的有线终端。三组测试时保存的互访配置均为 1。下表只列当时的网桥和设备开关。

| 组别 | `hairpin_mode` | `fttr_hairpin` | G1615 LAN 口观察 |
| --- | ---: | ---: | --- |
| A | 0 | 1 | 一次 Request 收到 ACK。网桥单独关闭的设置会被服务重载覆盖。 |
| B | 0 | 0 | 一次 Request 收到 ACK。 |
| C | 1 | 1 | 6 笔事务均看到请求回送，ACK 或 Offer 到了上行口，未从 LAN 口发出。 |

按[四路抓包](https://github.com/fxfall/ZWRT/issues/885#issuecomment-8261324734)的事务号和时间戳配对，C 组每笔回送都比对应响应早到上行口 1.077～3.151 毫秒。[A、B 两组](https://github.com/fxfall/ZWRT/issues/885#issuecomment-8261324203)分别只观察到一次 Request 和 ACK。三组均未报告 `fttr_up_hw_active`。

若不需要同一光口下不同从机之间的二层互访，可在「FTTR → 业务下发」取消「允许不同从光猫间二层互访」并保存。复测时核对两个运行开关均为 0，对应 B 组。恢复时重新勾选并保存。设置影响整个光口。需要互访时保留原设置，不能从 A 组推断跨从机互通仍正常。

复测应分别覆盖首次获取地址的 Discover → Offer → Request → ACK 和已有租约的续租。跨从机互通应在两台从机各接独立终端，从空邻居缓存检查 ARP 和 IPv6 ND、双向首包及持续通信，核实另一端收到所需广播且源端不收到自身回送。此脚本只记录开关，不能确认回送、转发表学习或 DHCP 成败。

## 离线用例

在仓库根目录运行。测试以合成数据替换 UCI 和系统读数，覆盖三组对照、默认值、异常配置、读数缺失及输出脱敏。

```sh
ucode -S scripts/diagnostics/tests/test_fttr_hairpin.uc
```
