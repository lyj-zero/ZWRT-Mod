# EPON OAM 轮询队列对照补丁

**仅供同板验证，未进入默认构建。** [上游 #903](https://github.com/fxfall/ZWRT/issues/903) 的报告者 gufeisheng001 在 F7005MV3、ZX279133、EPON 和 Linux 7.3.10 上，同时传入当前 NAPI、绕过普通收包和 OAM 上送两处 GRO，复测 IPTV 时设备保持在线。几项改动同时生效，无法据此区分各自影响。这里保留其中一项可独立比对的改动。

## 改动范围

[上游收包入口](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/package/kernel/nnp/src/nnp_kmod.c#L1039-L1059)把每次轮询的 NAPI 对象交给共同的接收函数。普通帧沿用此对象，[OAM 分配和上送](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/package/kernel/nnp/src/nnp_pon_hw.c#L3676-L3691)原来都取第 0 组。缺少独立中断时，[相应队列会并回第 0 组](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/package/kernel/nnp/src/nnp_kmod.c#L8224-L8248)，所以不把 OAM 固定到某一组。报告者判断由第 1 组轮询，尚缺逐帧记录来独立确认。若一直由第 0 组处理，传入的对象与原来相同。

[候选补丁](epon-oam-poll.patch)沿用报告者传入当前 NAPI 的思路，将同一个对象用于 OAM 缓冲分配和 GRO 上送。先检查参数，再读取帧长度。保留原有的普通收包和 OAM 两处 GRO 调用，未调整流量聚合策略、队列划分、微码或用户态接口。已发布的 Mod `9348e21ce0` 不含此补丁。

## 软件验证

在两套基线上分别核对补丁。归档的 SHA-256 为 `53b3d16749f041fe0a2246ab23b20662981d1cd5d1b800c0d42ad9ad3c84430d`。先在独立源码树执行 `git apply --check`。

| 基线 | 使用方式 | 内核 |
| --- | --- | --- |
| [上游 ae810f2a26](https://github.com/fxfall/ZWRT/commit/ae810f2a26f1219daeb5511364e85dbf41ab6e49) | 完整应用，kmod-nnp r12 升至 r13 | 7.3.10 |
| [Mod 1379b7037a](https://github.com/vhu231/ZWRT-Mod/commit/1379b7037adf14883cc78d12b1a14791d0ae5fb2) | 检查和应用时均加 `--exclude=package/kernel/nnp/Makefile`，另将该包 r21 升至 r22 | 7.3.11 |

两个基线的原调用点均未通过新增的传参检查。应用后以 GCC 和 Clang 分别跑 `test_poll_owner.py`，从实际代码提取 OAM 上送分支，用替身检查第 0、1、2 组各自的正常接收、接口关闭和分配失败。原有的 EPON LLID、OMCI Q0、UGEM 计数和 Wi-Fi 二层端口测试也都通过。这些检查不模拟光线路、内核并发调度或真实流量。

两套内核各重放 66 份 ZTE 补丁和 1 份通用补丁，均无偏移和模糊匹配。用 ZX279133 配置交叉编译 AArch64 内核、G7615AV5 与 G100P-17N3 对应的设备树，对原版和候选分别编译并链接 `nnp.ko` 与 `zte-nnp-wed.ko`，未见警告。Mod 构建使用 `9348e21ce0`，已核对内核目录和这两个包与 `1379b7037a` 相同。

## 两份现场补丁的对比

[G7615TV2 的桥接下载反馈 #904](https://github.com/fxfall/ZWRT/issues/904)来自 10G-EPON 线路，PPPoE 由下级路由器拨号。[启动后的内核记录](https://github.com/fxfall/ZWRT/issues/904#issuecomment-8268165411)中，第 224.160 秒和 224.572 秒各有一次接收列表告警，第 224.985 秒记录到内核 Oops。两次告警的调用栈均经过 NNP、GRO 和接收列表处理，与 #903 有共同路径。两台设备的业务场景不同，现有日志无法确定最早出错的位置。

GentsunCheng 参考了本页的单项对照。将[他实际使用的附件](https://github.com/fxfall/ZWRT/issues/904#issuecomment-8269473843)与 [gufeisheng001 在 #903 中提供的补丁](https://github.com/fxfall/ZWRT/issues/903)分别应用到 `ae810f2a26`，[比对结果](https://github.com/fxfall/ZWRT/issues/904#issuecomment-8269539722)显示，所得源码只差 `nnp_kmod.c` 一行注释。两位报告者都反馈采用组合改动后，各自复测期间未再观察到 Oops。

| 方案 | OAM 分配 | OAM 上送 | 普通接收路径 | 证据 |
| --- | --- | --- | --- | --- |
| 本页归档的单项对照 | 当前轮询的 NAPI | 保留 GRO | 保留 GRO | 软件验证，待同板对照 |
| #903 与 #904 现场方案 | 当前轮询的 NAPI | 绕过 GRO | 绕过 GRO | 两位报告者的实机复测 |

上游 #904 所附补丁的 SHA-256 为 `b45672913dd2c106d786a398cfe38d78c4712f07f55e949054f5dc0952eae335`。在上游 `ae810f2a26`（Linux 7.3.10）和 Mod `9348e21ce0`（Linux 7.3.11）上，分别构建原版和按附件修改三个源文件的组合方案。两套内核各重放 66 份 ZTE 补丁和 1 份通用补丁，均无偏移和模糊匹配。G7615AV5 和 G100P-17N3 的设备树编译通过。两套基线的原版和组合方案均完成 AArch64 编译，`nnp.ko` 和 `zte-nnp-wed.ko` 均链接成功，未见警告。

两个现场结果都不能单独证明调整 OAM 归属已经足够。普通帧绕过 GRO 的 CPU 占用和吞吐影响也没有同条件对照。两个方案均未进入 Mod 的默认构建。

## 待同板验证

单项对照仍需在 F7005MV3 的 EPON 线路或 G7615TV2 的 10G-EPON 线路上，按各自原有业务场景验证。请保留当前能稳定使用的镜像和救援路径，使用核对过的整包，确认启动版本和基础镜像中的模块一致。记录正常业务期间的注册状态、IPTV 播放或桥接下载表现、CPU 占用和内核告警。只分享已脱敏的汇总。

本次仅在 ZX279133 构建环境验证软件。未编译 F7005MV3 或 G7615TV2 整包，也未做这两款设备或对应线路的实机验收。AV5 和 G100P 的光回程记录无法代替这项验证。
