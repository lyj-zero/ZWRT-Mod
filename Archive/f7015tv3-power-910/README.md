# F7015TV3 电源灯候选映射

**仅供同板验证，未进入默认构建。** [上游 #910](https://github.com/fxfall/ZWRT/issues/910) 报告的 F7015TV3（`vid=1`，`r39273-0202a35`）电源灯起初亮，`gpio2.6` 由低变高后熄灭，释放后仍灭。报告者未验证回亮或重启。报告给出的示例指定了蓝色，未明确说目视确认过灯色。

[候选补丁](f7015tv3-power.patch) 基于 [上游设备树](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-f7015tv3.dts#L33-L70)，仅在该板增加低电平点亮的电源灯和四个状态别名，灯色暂按示例。LOS、Internet、POTS 保持原状。尚未编译或刷机。

[开灯脚本](../../package/base-files/files/etc/init.d/led#L179-L190) 会先关闭所有灯，再调用 `set_state done`。[状态脚本](../../package/base-files/files/etc/diag.sh#L38-L45) 用 `led-running` 找到应恢复常亮的灯。仅设置 `default-state = "on"` 无法保证关灯后能重新点亮。

## 同板验收

1. 核对硬件版本和实际灯色，确认系统出现与灯色相符的电源灯节点。候选名为 `blue:power`。
2. 通过系统灯光开关执行开、关、再开，观察电源灯能否熄灭并恢复常亮，核对 PON 和 LAN 指示是否正常。
3. 分别保留关灯和开灯设置重启，待系统启动完成后确认状态与设置一致。启动时的状态闪烁单独记录。
