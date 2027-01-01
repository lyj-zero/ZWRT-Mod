# EPON OAM 轮询队列对照补丁

## 主线采用的方案

[上游 feba937625](https://github.com/fxfall/ZWRT/commit/feba937625febdd782a4bde035e3b1a1fde08bbd) 已提供第三种处理。OAM 分配使用当前轮询的 NAPI，缺失时回退到网卡分配。OAM 通过 `netif_receive_skb()` 单独上送，普通数据帧保留原来的 GRO。[Mod 92d6f6c8a7](https://github.com/vhu231/ZWRT-Mod/commit/92d6f6c8a7e1253d8c6f5ad3797c5b5c0c713de9) 已同步这一实现。下面的早期对照补丁保留作历史资料，不要叠加到新主线。

[轮询回归](test_poll_owner.py) 提取声明、实际调用及 OAM 上送分支，使用模拟设备和分配器。上游 `0022c58fc1` 在传参检查中失败。上游 `64c064e522` 和 Mod `92d6f6c8a7` 均用 GCC 与 Clang 通过 3 组轮询及无 NAPI 时的正常接收、接口关闭和分配失败。没有模拟多核并发或实际光线路。[#917 的维护者回复](https://github.com/fxfall/ZWRT/issues/917#issuecomment-8277777107) 另列出了 Prism 直连问题，两项需要分开复测。

## 早期对照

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

## 2027-01-01 更新

[F7015TV3 的后续反馈 #917](https://github.com/fxfall/ZWRT/issues/917#issuecomment-8274799213)补充了断网前后的情况。报告者使用 `r39306-dda6f91`，当时未启用 Prism。启动约 134.5 秒和 273.8 秒时均有接收列表告警，后来整机失联，靠手动断电恢复。此前启动 584 秒时的无告警快照属于另一次开机，不能证明该版本稳定。这次复现说明开启 Prism 并非必要条件，但两处告警是否直接导致失联尚未确认。现有信息还不足以把 #903、#904 和 #917 归为同一故障。

[报告者随后做了同机对照](https://github.com/fxfall/ZWRT/issues/917#issuecomment-8275287221)。干净刷入 `r39273-0202a35` 后，每 30 秒采样，连续 14 分钟以上未见上述告警。这个观察窗口内三个版本的表现有区别，无法由此推定旧版长期稳定。

三个提交的源码都标注 Linux 7.3.10，默认包和提交历史有两点不同。

- [0202a35](https://github.com/fxfall/ZWRT/blob/0202a35d5051ee2ded629551ddfcebefeb9e7df8/target/linux/zte/zx279133/target.mk#L19-L22) 选用 `kmod-zte-npu`、`kmod-npu-tun`，没有后两版的 `package/kernel/nnp`。[dda6f91](https://github.com/fxfall/ZWRT/blob/dda6f91730f4479abc6a200732aeb016832c5c82/target/linux/zte/Makefile#L31-L33) 与 [ae810f2](https://github.com/fxfall/ZWRT/blob/ae810f2a26f1219daeb5511364e85dbf41ab6e49/target/linux/zte/Makefile#L31-L33) 均选用 `kmod-nnp`、`kmod-tun`。表中两个现场补丁的比对不包含 `0202a35`。
- [0202a35 与 dda6f91 的历史已分开](https://github.com/fxfall/ZWRT/compare/0202a35...dda6f91)。`git rev-list --left-right --count 0202a35...dda6f91` 得到 905 和 938。版本计数相差 33，无法按连续 33 个提交二分。[dda6f91 到 ae810f2](https://github.com/fxfall/ZWRT/compare/dda6f91...ae810f2) 则有明确的祖先关系，后者多 71 个提交，两者都有告警反馈。

### 补丁兼容性

取 [#903 正文](https://github.com/fxfall/ZWRT/issues/903) 的 diff 代码块，保留结尾换行并统一为 LF，得到 2856 字节，SHA-256 为 `45d76977206a4e1d506a28a72917bdfada1d0d171b54459f83523f618ae1da95`。该补丁在下表四个基线上都能直接应用。另从 #904 方案取三个源文件的改动，新版 `nnp_kmod.c` 有一处注释缩进变化，需随之调整补丁上下文。每个基线上分别比对两种结果，均只差一行注释。

| 基线 | 核对结果 |
| --- | --- |
| [上游 dda6f91730](https://github.com/fxfall/ZWRT/commit/dda6f91730f4479abc6a200732aeb016832c5c82)（#917 所报版本） | 比较补丁应用后的源码 |
| [上游 ae810f2a26](https://github.com/fxfall/ZWRT/commit/ae810f2a26f1219daeb5511364e85dbf41ab6e49) | 比较补丁应用后的源码 |
| [上游 a8576afb38](https://github.com/fxfall/ZWRT/commit/a8576afb38b3ca87084fe4074141dd9524a3404b)，Linux 7.3.10 | 比较源码，编译并链接三组模块 |
| [Mod 24c35085be](https://github.com/vhu231/ZWRT-Mod/commit/24c35085bef39e4fcf433371fd2e9e8f59c3be22)，Linux 7.3.11 | 比较源码，编译并链接三组模块 |

在两个新基线上分别验证原版、本页单项对照和现场组合方案。单项对照应用时排除旧的包修订号改动，即 `--exclude=package/kernel/nnp/Makefile`。两套内核各重放 66 份 ZTE 补丁和 1 份通用补丁，均无偏移或模糊匹配。两款设备树编译通过，六组 AArch64 的 `nnp.ko` 和 `zte-nnp-wed.ko` 均链接成功，未见编译警告。Mod `39b9e73554` 与 `24c35085be` 的内核目录及这两个包完全相同。

这些结果只说明源码和构建兼容。没有 F7015TV3 的同板同线路复测，组合改动也没有进入本轮固件。

## 待同板验证

单项对照仍需在 F7005MV3 的 EPON 线路或 G7615TV2 的 10G-EPON 线路上，按各自原有业务场景验证。请保留当前能稳定使用的镜像和救援路径，使用核对过的整包，确认启动版本和基础镜像中的模块一致。记录正常业务期间的注册状态、IPTV 播放或桥接下载表现、CPU 占用和内核告警。只分享已脱敏的汇总。

本次仅在 ZX279133 构建环境验证软件。未编译 F7005MV3 或 G7615TV2 整包，也未做这两款设备或对应线路的实机验收。AV5 和 G100P 的光回程记录无法代替这项验证。
