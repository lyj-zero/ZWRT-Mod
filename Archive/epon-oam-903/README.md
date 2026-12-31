# EPON OAM 轮询队列对照补丁

**仅供同板验证，未进入默认构建。** [上游 #903](https://github.com/fxfall/ZWRT/issues/903) 的报告者 gufeisheng001 在 F7005MV3、ZX279133、EPON 和 Linux 7.3.10 上，同时传入当前 NAPI、绕过普通收包和 OAM 上送两处 GRO，复测 IPTV 时设备保持在线。几项改动同时生效，无法据此区分各自影响。这里保留其中一项可独立比对的改动。

## 改动范围

[上游收包入口](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/package/kernel/nnp/src/nnp_kmod.c#L1039-L1059)把每次轮询的 NAPI 对象交给共同的接收函数。普通帧沿用此对象，[OAM 分配和上送](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/package/kernel/nnp/src/nnp_pon_hw.c#L3676-L3691)原来都取第 0 组。缺少独立中断时，[相应队列会并回第 0 组](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/package/kernel/nnp/src/nnp_kmod.c#L8224-L8248)，所以不把 OAM 固定到某一组。尚无该机实际 OAM 轮询组的独立记录。若一直由第 0 组处理，传入的对象与原来相同。

[候选补丁](epon-oam-poll.patch)沿用报告者传入当前 NAPI 的思路，将同一个对象用于 OAM 缓冲分配和 GRO 上送。先检查参数，再读取帧长度。保留原有的普通收包和 OAM 两处 GRO 调用，未调整流量聚合策略、队列划分、微码或用户态接口。已发布的 Mod `9348e21ce0` 不含此补丁。

## 软件验证

在两套基线上分别核对补丁。归档的 SHA-256 为 `53b3d16749f041fe0a2246ab23b20662981d1cd5d1b800c0d42ad9ad3c84430d`。先在独立源码树执行 `git apply --check`。

| 基线 | 使用方式 | 内核 |
| --- | --- | --- |
| [上游 ae810f2a26](https://github.com/fxfall/ZWRT/commit/ae810f2a26f1219daeb5511364e85dbf41ab6e49) | 完整应用，kmod-nnp r12 升至 r13 | 7.3.10 |
| [Mod 1379b7037a](https://github.com/vhu231/ZWRT-Mod/commit/1379b7037adf14883cc78d12b1a14791d0ae5fb2) | 检查和应用时均加 `--exclude=package/kernel/nnp/Makefile`，另将该包 r21 升至 r22 | 7.3.11 |

两个基线的原调用点均未通过新增的传参检查。应用后以 GCC 和 Clang 分别跑 `test_poll_owner.py`，从实际代码提取 OAM 上送分支，用替身检查第 0、1、2 组各自的正常接收、接口关闭和分配失败。原有的 EPON LLID、OMCI Q0、UGEM 计数和 Wi-Fi 二层端口测试也都通过。这些检查不模拟光线路、内核并发调度或真实流量。

两套内核各重放 66 份 ZTE 补丁和 1 份通用补丁，均无偏移和模糊匹配。用 ZX279133 配置交叉编译 AArch64 内核、G7615AV5 与 G100P-17N3 对应的设备树，对原版和候选分别编译并链接 `nnp.ko` 与 `zte-nnp-wed.ko`，未见警告。Mod 构建使用 `9348e21ce0`，已核对内核目录和这两个包与 `1379b7037a` 相同。

## 待同板验证

仍需 F7005MV3 和实际 EPON 线路验证单独改这一项的效果。请保留当前能稳定使用的镜像和救援路径，使用核对过的整包，确认启动版本和基础镜像中的模块一致。记录正常业务期间的注册状态、IPTV 连续播放情况、CPU 占用和内核告警。只分享已脱敏的汇总。

本次仅在 ZX279133 构建环境验证软件。未编译 F7005MV3 整包，未做该机或 EPON 线路验收。AV5 和 G100P 的光回程记录无法代替这项验证。
