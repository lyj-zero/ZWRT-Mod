# 待同板验证的硬件差异

这里记录三个尚未放入默认构建的候选。对应[复核索引](../docs/development/review-2026-12-30/README.md)的 S70 与 S73。旧驱动的补丁不适用于当前 NNP 实现。

| 目标 | 现有依据与限制 | 采用前需要的证据 |
| --- | --- | --- |
| ZX279132 的 WOE 调度初始化 | ZX279133 的兼容分支提示两款芯片行为可能不同。当前 [nnp_hw.c](../package/kernel/nnp/src/nnp_hw.c) 写入 `NNP_WOE_SCH_CFG` 和 `NNP_WOE_SCH_FILL_TIME`。仅凭另一芯片的分支无法判断是否应跳过写入。 | 在同版 ZX279132 比较冷启动、业务重连与恢复后的队列推进、吞吐、丢包和错误计数。 |
| ZX279132 的 SSCH 逐队列整形 | 同一文件的初始化、时钟换算、队列启用和后续更新都会影响结果。只跳过初始化仍可能被后续设置覆盖。 | 区分端口和队列两级，分别测试默认配置、逐队列限速、SQM 重启与非 PON 上行。确保端口限速和恢复路径仍然有效。 |
| SG651H 的 LAN1 多速率协商 | [SG651H 设备树](../target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-star-sg651h.dts)继承 [2500BASE-X](../target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-xgpon-onu.dtsi)。[当前 XMAC](../package/kernel/nnp/src/nnp_xmac.c) 已声明 PAUSE 能力，支持 SGMII 和 2500BASE-X，并对 YT8821 的带内协商单独处理。旧版关于 PAUSE 能力的推断已经过时。 | 先核实 C45 的实际 PHY 绑定，再按 10、100、1000、2500 Mbit/s 分档验证协商、双向流量、暂停帧、重连和冷启动。 |

## 已核对的两处旧记录

- [G1615 设备树](../target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-g1615-cmcc.dts)记录两个引导版本都验证了 gpio1.0 低有效的 PHY 复位。它无法证明 F7615UV3b 的接线，后者仍需同板验证。
- ZX279133 的 [NNP 队列初始化](../package/kernel/nnp/src/nnp_hw.c)对 Q391 至 Q396 设置 `out_max = 0x1000`。把放宽范围写成仅 Q393 会误导排查。这里没有更改任何队列阈值。

## 其他待验项目

- [XG(S)-PON 同值重载](xg-reload-838/README.md)保留触发条件、候选补丁与对照步骤。与上游 #838 的关系仍待验证，不在固件中。
- [EPON OAM 的 NAPI 归属](epon-oam-903/README.md)记录了上游采用的 OAM 单独上送方案、轮询回归及早期对照。新固件已跟进上游，尚待对应的 10G-EPON 线路复测。
- [多业务无标签 GEM 对照](gem-935/README.md)复查下发次序和标签语义。无标签推断及卸载入口实验仅供离线复核。
- [F7015TV3 电源灯](f7015tv3-power-910/README.md)记录上游 #910 的低电平点亮线索。候选补丁包含状态别名，灯色、关灯后重新点亮和带配置重启仍需同板验证。
