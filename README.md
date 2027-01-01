# ZWRT-Mod

ZWRT-Mod 基于上游 [fxfall/ZWRT](https://github.com/fxfall/ZWRT) 做我们常用的配置、功能和修复，重点是 **FTTR 主从组网**（用 ZWRT 做主光猫和从光猫）、**Mesh**、**PON 接入**和 **NPU / Wi-Fi 硬件转发**。通用改动按主题贡献回上游。

- **固件下载**　先看[支持机型与固件](#支持机型与固件)，再到 [Releases](https://github.com/vhu231/ZWRT-Mod/releases) 选对应机型和版本。还在用原厂系统的，请先看[免拆刷机入口](#免拆刷机入口)。
- **上游原说明**　[当前基线的 README](https://github.com/fxfall/ZWRT/blob/88db977a6ad025b1a88648eeb34a0d26406b220f/README.md) · [上游最新版](https://github.com/fxfall/ZWRT) · [上游架构与机型说明（English）](README.en.md)。通用架构、全部适配机型和上游实测数据见原说明。
- **当前上游基线**　Mod 的 `master` 跟随上游 `master`，已合入 [`88db977a6a`](https://github.com/fxfall/ZWRT/commit/88db977a6ad025b1a88648eeb34a0d26406b220f)。主线采用上游的 NNP 架构（Native NPU Programmable Microcode Offload），Mod 使用 [Linux 7.3.11](target/linux/generic/kernel-7.3)。
- **改动和验证**　[在上游基础上做了什么](#在上游基础上做了什么) · [实测状态](#实测状态) · [已知风险](#已知风险) · [问题反馈](#问题反馈) · [向上游提交](#向上游提交)。
- **更新日志**　各版的机型、升级条件、附件和验证结果见对应发布页。旧 `next` 分支的[说明](https://github.com/vhu231/ZWRT-Mod/blob/5adc4086df9de586b1835f9f056aa054e6fc0a3a/README.md)和[逐版日志](https://github.com/vhu231/ZWRT-Mod/tree/5adc4086df9de586b1835f9f056aa054e6fc0a3a/changelog)保留供旧固件用户查阅。

## 支持机型与固件

> **[2027 年 1 月 2 日 03:59 NNP 测试版](https://github.com/vhu231/ZWRT-Mod/releases/tag/nnp-2027.01.02-0359-eb5bc3eb88)** **G100S 勿刷。** 跟进上游的 PON VLAN 桥和光接入修复，解决 ZMesh 角色切换、配置失败后不重试和 IPTV 端口冲突。G100P 组 5 GHz 从机回主机三次引导均被测试手机拒绝。适用于 G7615AV5 移动版传统布局 Full / Lite 和 G100P-17N3 512 MiB 单系统 Full。[四台实测与限制](docs/development/review-2026-12-30/bench-eb5bc3eb88.md)。仅供匹配布局的 NNP 整包升级，勿从原厂或 ZFP 直接 OTA。 [上版 1d9b943bf1](https://github.com/vhu231/ZWRT-Mod/releases/tag/nnp-2027.01.01-2211-1d9b943bf1)。

**`master` 的 NNP 镜像与旧 `next` 固件分开发布。请勿用旧版 OTA 跨架构升级。** 下表最后一列只列旧架构的正式版，查找 NNP 镜像请看[标签与文件](#标签与文件)。机型仓库还提供首次安装工具、备份和恢复教程。

| 机型 | 固件 | 用途 | 机型仓库 | 旧版正式固件 |
| :--- | :--- | :--- | :--- | :--- |
| 中兴 G7615AV5（移动版 `vid=104`，256 MiB 闪存） | Full / Lite | Full 做 FTTR 主光猫和 Mesh 控制器，Lite 做光纤从光猫或有线 Mesh 节点 | [ZWRT-G7615AV5](https://github.com/vhu231/ZWRT-G7615AV5) | [`v2026.12.29-2d7fe85ee1`](https://github.com/vhu231/ZWRT-Mod/releases/tag/v2026.12.29-1144-2d7fe85ee1) |
| 中兴 G100P-17N3（512 MiB 闪存） | Full / Lite | Full 做 FTTR 主光猫和 Mesh 控制器，Lite 用网线接上级，保留下行光口 | [ZWRT-G100P-17N3](https://github.com/vhu231/ZWRT-G100P-17N3) | [`v2026.12.29-2d7fe85ee1-g100p`](https://github.com/vhu231/ZWRT-Mod/releases/tag/v2026.12.29-1144-2d7fe85ee1-g100p) |
| 中兴 F7005MV3（移动版 `vid=5`，无 Wi-Fi，233 MiB UBI） | Full / Lite | Full 用于光猫或路由，Lite 用于精简桥接。两版均无 Mesh 和 FTTR 主光猫功能 | [ZWRT-F7005MV3](https://github.com/vhu231/ZWRT-F7005MV3) | [`v2026.12.22-9b4cc0b9ba-f7005mv3`（仅 Full）](https://github.com/vhu231/ZWRT-Mod/releases/tag/v2026.12.22-1038-9b4cc0b9ba-f7005mv3) |

- **G7615AV5**　[板级配置](target/linux/zte/image/boards/community/zte_g7615av5.mk)使用 `zte_g7615av5`，对应 16 MiB 内核分区、217 MiB UBI 的传统布局。BootWeb 双系统和其他硬件批次请单独核对。
- **G100P-17N3**　[板级配置](target/linux/zte/image/boards/community/zte_g100s-17n3.mk)名为 `zte_g100s-17n3`。NNP 测试镜像仅供已使用 **464 MiB 单系统 UBI、兼容版本 2.0** 的 512 MiB 机型升级，**没有自动回滚槽**。不适用于 256 MiB 版、G100 或原厂迁移。G100S 即使收到更新提示或通过预检也勿刷。若仍使用 Heroicus 两次尝试救援环境，或预检提示无法读取 U-Boot 环境，请停下核对，勿强刷。本固件不会在启动后重置救援计数。
- **F7005MV3**　[板级配置](target/linux/zte/image/pon-onus.mk)使用 `zte_f7005mv3`，对应 256 MiB 闪存。桥接端口、VLAN 和光口参数按运营商线路配置。旧版 Full 在华为 XG-PON OLT 下的结果仅供该版本参考。

### 上游的其他机型

上游还维护 ZX279133、ZX279132、ZX279131 的其他光猫和路由器。见[上游机型表](https://github.com/fxfall/ZWRT/blob/88db977a6ad025b1a88648eeb34a0d26406b220f/README.md#支持机型与适配状态)和[分机型刷机文档](docs/flashing/README.md)。选机型时要区分 RAM 启动、可写入闪存及实机验证三种状态。Mod 的[手动构建清单](.github/firmware/packages.tsv)只含上表三个机型的六个配方。

### 编译前的安全检查

[手动构建工作流](.github/workflows/firmware-build.yml)默认跟随 `master`，核对运行提交后按配方生成测试产物，不自动发版。通用编译步骤见[构建说明](docs/build-and-packages/build-guide.md)，Mod 各版的选包和校验见[构建脚本](.github/firmware/build.sh)。自行构建 G100P 升级镜像时，须选定 512 MiB 单机型并显式启用 [`CONFIG_ZWRT_MOD_G100P_NNP_TEST`](target/linux/zte/image/Config.in)。

构建前，[安全检查脚本](scripts/zwrt-security-check.py)按实际选包对照 Alpine、Debian 的安全数据库，并检查 kernel.org 的内核版本。有未处理项时停止构建。[例外清单](scripts/zwrt-security-exceptions.txt)记录相应版本和判断依据。数据库覆盖有限，报告里的未处理项为零也不能排除其他风险。

### 标签与文件

NNP 使用 `nnp-YYYY.MM.DD-HHMM-<10 位提交哈希>` 标签。文件名里的机型和 Full / Lite 必须都与目标设备匹配。同名镜像在不同版本下的内容会变，请把镜像、校验清单和版本说明一起保存。

| 文件 | 用途 |
| :--- | :--- |
| `zwrt-zte-zx279133-<板级配置>-<full 或 lite>-squashfs-sysupgrade-nnp.bin` | 已使用兼容分区布局的设备升级。例如 AV5 从光猫用 `zwrt-zte-zx279133-zte_g7615av5-lite-squashfs-sysupgrade-nnp.bin` |
| `*.manifest`、`*.config`、`*.build-info.txt` | 核对软件包、构建选项、源码提交和内核版本 |
| `SHA256SUMS` 或 `SHA256SUMS.txt` | 按同一发布页或构建产物中的清单校验下载文件 |
| `LICENSE.nnp-firmware` | 随镜像分发的 NNP 微码许可证 |
| `*initramfs*.itb`、`*zttl*.tar.gz` | 仅在相应机型的安装说明明确提供时使用。前者从内存启动，后者是迁移套件，均不能当作 LuCI 升级包 |

[NNP 在线更新](package/utils/fwupdate/files/fwupdate.uc)从 `vhu231/ZWRT-Mod` 查找已发布、未标记为 Pre-release 的 NNP 附件，核对板名、型号、固件内置的 Full / Lite 标记和完整文件名。机型仓库的 Latest、旧 `v…` 标签和手动构建产物都不能用来判断 NNP 是否有更新。G100P 若保留了旧版的 `device_match` 筛选词，建议清空后重新检查。

### 升级

1. 核对机身标签、`/tmp/sysinfo/board_name`、`/tmp/sysinfo/model` 和 `/proc/mtd`。备份本机配置、PON 认证资料及无线校准分区，确认有对应布局的恢复办法。
2. 从同一发布页下载所需的 Full / Lite 镜像，逐个校验 SHA-256。**先升级全部 Lite 从光猫，逐台确认重新上线，再升级 Full 主光猫。**
3. 切换 Full / Lite 时不保留配置。首次从旧架构迁移时先看目标版本的专门说明，勿直接恢复整份旧配置。校验不通过、分区布局不符或没有可用恢复途径时先停下，勿强刷。
4. 升级后核对运行版本，按机型和角色检查从光猫注册、双频 Wi-Fi、DHCP 和实际业务。主从配置已同步时，也要确认客户端能取得地址并访问网络。

## 免拆刷机入口

以下是各机型从原厂系统安装和恢复的入口。工具包可能内置较早的固件，首次安装前先看它适用的批次和布局。主线的 NNP 测试镜像不包含原厂迁移流程。

| 机型 | 入口 | 说明 |
| :--- | :--- | :--- |
| G7615AV5 | [一键免拆部署](https://github.com/vhu231/ZWRT-G7615AV5#二一键免拆部署教程支持多台批量刷机) · [传统两阶段直刷](https://github.com/vhu231/ZWRT-G7615AV5#方式-a推荐默认模式-3-传统两阶段直刷) | 先完整备份，再按机型教程进入过渡系统。原厂系统不能直接刷 `sysupgrade.bin` |
| G7615AV5 | [BootWeb 恢复台](https://github.com/vhu231/ZWRT-G7615AV5#三zte-bootweb-日常救砖双系统切回原厂与卸载还原实验性) · [FTTR 接线](https://github.com/vhu231/ZWRT-G7615AV5#四fttr-主从组网) | BootWeb 仍属实验性布局。传统布局的升级结果不适用于 BootWeb |
| G100P-17N3 | [安装与分区判断](https://github.com/vhu231/ZWRT-G100P-17N3#五安装) · [免拆套件 zttl](https://github.com/vhu231/ZWRT-G100P-17N3#方式-a本仓库的免拆套件-zttl) | 旧迁移套件与过渡镜像缺少实机验证。迁移期间断电有无法启动的风险，请先准备完整原厂备份和 TTL 救援 |
| F7005MV3 | [一键免拆部署](https://github.com/vhu231/ZWRT-F7005MV3#二一键免拆部署教程支持多台批量连续刷机) · [BootWeb 救砖](https://github.com/vhu231/ZWRT-F7005MV3#三bootweb-网页救砖与常见问题) | 仅按本机分区图操作，不能套用 G7615AV5 的内核偏移 |

## 在上游基础上做了什么

FTTR 主从、ZMesh 和 NNP 都跟随上游实现。这里把 Mod 的机型默认值、附加功能和修复按使用场景放在一起，方便排查同一台设备换版后的差异。

### FTTR 迷你 OLT（主光猫，`zte-fttrd`）

- **主从角色**　G7615AV5 和 G100P 的 Full 配方首次启动时开启下行迷你 OLT，并作为 Mesh 控制器。AV5 Lite 通过上行 GPON 接入主光猫。G100P Lite 走网线上联，保留下行迷你 OLT，不能照搬 AV5 Lite 的光纤接法。
- **带宽分配**　[默认配置](package/zte/zte-fttrd/files/zte_fttr.config)采用 `dba_mode=static` 静态分配。另有硬件 SR-DBA 和自动选择。静态分配时校验写入周期、带宽表切换和控制权释放，失败会记录所在阶段，并保留重试机会。
- **管理通道**　管理 VLAN 默认使用 VID 4000。请避免与业务 VLAN 冲突，为主从设备分别设置管理密码。能进入从光猫管理页面，只能说明管理通道可用。
- **准入**　LOID 认证可按需选择 `legacy`、`accept_any`、`loid` 或 `loid_pw`。严格校验前先确认从光猫能上报匹配的资料。原厂从光猫若上报空值，在严格模式下会被拒绝。
- **OMCI 诊断**　检查 MIB 同步值时，只统计已经提交但没有收到应答的请求。查询属性和性能计数时区分本地发送失败、从光猫未应答和重配导致的计数对象丢失。[诊断回归](package/zte/zte-fttrd/tests/test_rereg.c)覆盖重试、迟到应答和取消。

### FTTR 主光猫的硬件转发

- **多桥范围**　[上游多桥更新](https://github.com/fxfall/ZWRT/commit/719bd462a4cae81a9a154f3528793735c1f4e2b0)支持最多 8 个有线硬件桥。内部伴随通道和 FTTR UNI 56 仍限主桥。符合条件的单层 `pon.<VID>` 可以和有线 LAN 独立组桥，也可在开启 VLAN 过滤的主桥上参与转发。裸 PON、QinQ 和 EPON LLID 0 的纯二层桥仍走软件。见[桥表配置](package/kernel/nnp/src/nnp_kmod.c)。光猫页面可以管理最多 16 个 Linux 软件桥，页面显示的桥数量不能用来判断硬件卸载。原 D-13 状态卡和 `zte-ponctl l2br` 命令已移除。

- 主光猫根据终端 MAC、网桥和 VLAN 选择对应的 FTTR 端口及 GEM。终端从主机漫游到从机后，桥表要能重新学习。旧无线连接稍晚结束时，不能再把刚学到的目的项删掉。见[桥表重学习](package/kernel/nnp/tests/test_fttr_roam_fdb.py)和[无线终端切换](package/kernel/nnp/tests/test_wifi_peer_roam.py)。
- 光纤回程包含二层桥接、路由和无线收发多条路径。无法可靠跟踪 FTTR UNI 56 后端映射的路由出口走软件转发，避免反复尝试装入硬件流表。多从机广播回声按线上补齐后的帧匹配，并保留 VLAN 区分。
- 排查单向慢时，请区分上下行。连接进入硬件流表后，还要检查两个方向的字节计数是否随业务增长。

### 从光猫入网

| 怎么接 | 怎么加入 | 加入后看什么 |
| :--- | :--- | :--- |
| ZWRT 主光猫 → G7615AV5 Lite 光纤上联 | `zte-pond` 确认主端身份、业务就绪后，由 [`zmesh-agent`](package/fxfall/zmesh-agent/zmesh-agent/src/agent/zmesh_fttr_adopt.c) 自动纳管 | 主机能看到从机在线，终端能经从机取得地址并访问网络 |
| 主机 LAN → Lite 网线上联 | 在主机打开配对窗口或允许待配对节点加入 | 从主机的 DHCP 租约查从机新地址。自定义过 LAN 地址的从机还要检查原地址 |
| ZWRT 主光猫 → 原厂中兴从光猫 | 通过 [RoomPON](package/fxfall/zmesh/zmesh/src/modules/zte_roompon) 查询和管理兼容设备 | 分别检查注册、在线状态、无线配置和下挂终端，能用的功能随机型和原厂版本而异 |

- **光纤入网**　自动纳管要求主端标识以 `ZWRT-FTTR` 开头。主端若下发认证结果，还须认证通过。原厂主光猫带 ZWRT Lite 是另一个方向，不能从上表推断兼容。到达 O5 之后还要完成 OMCI 业务下发。
- **网线入网**　[有线接入逻辑](package/fxfall/zmesh-agent/zmesh-agent/files/wired-lan.sh)会核对上级 DHCP 和本机已有的网络设置，再决定是否关闭从机 DHCP、改用自动取址。需要自行管理 LAN 时可设 `zmesh.global.wired_lan_auto=0`。
- **解绑和级联**　明确由 FTTR 纳管的节点可以在 Mesh 总览里解绑或恢复自动接入。解绑后暂停自动接入，重启也会保留。级联默认关闭，需要中间节点继续带下一级时，再核对它的下行光口和级联设置。

### Mesh（上游 ZMesh 与 Mod 的附加改动）

- [ZMesh](package/fxfall/zmesh/README.md) 使用 `zmeshd`、`zmesh-agent` 和 `luci-app-zmesh`。Full 初始角色是控制器，Lite 等待控制器接管。主从可按 2.4 GHz、5 GHz 分别同步无线设置。
- [默认回程策略](package/fxfall/zmesh/zmesh/files/zmesh.config)为 `wired`，走光纤或网线。切换 `auto` 或 `wireless` 前请保留有线管理通道。访客和 IoT 网络不承担无线回程。
- 自动漫游、手工引导、负载均衡和 802.11k 邻居列表都会排除已知未就绪的目标，例如正在选频、等待雷达检测或已下线的 AP。控制器拒绝引导时，页面会提示失败。

### Wi-Fi 硬件转发（WOE）

- G7615AV5 使用 MT7916，G100P 使用 MT7993。Mod 处理多频段初始化时接收回调被提前注销、发送队列晚注册和复位时的状态恢复。两款无线芯片的收发路径有差异，单向测试不能代表双向卸载。
- 遇到手机反复短暂唤醒时，驱动首次采到省电状态就通知 WED 回落，连续三次采到清醒后才恢复卸载。协商了 TWT 的终端仍按实际空闲情况判断。见[省电与唤醒回归](package/kernel/mt76/tests/test_wed_ps.py)。
- 自动选频排除无效样本，保留允许信道与频宽约束。DFS 的 CAC 倒计时到期时显示零，原有雷达检测和等待要求继续生效。

### PON 上联

- OMCI 业务流去重后最多保留 32 条不同规则，超限会告警。重复项仍会合并。EPON 处理端口 VLAN 替换时清理旧候选，并允许查表返回有效的 LLID 索引 0。
- [脱敏导出](package/zte/zte-pon-tools/tests/test_omci_redact.c)隐藏已知的 LOID 密码字段和厂商 ME 65326 的第一属性值，保留诊断所需的消息类型、掩码和结果码。私有属性的具体含义及设备兼容性还要单独验证。

## 实测状态

按固件版本、机型和角色分别看结果。能编出镜像、通过离线回归、完成升级、正常承载业务是不同的验证步骤。

| 范围 | 结果与记录 |
| :--- | :--- |
| NNP `eb5bc3eb88` | [ZMesh 同步、IPTV 端口与 NNP 实测](docs/development/review-2026-12-30/bench-eb5bc3eb88.md)，含两组光回程、双频传输、漫游和未覆盖的运营商场景。 |
| NNP `1d9b943bf1` | [ZMesh 分频、户型图和 NNP 收发实测](docs/development/review-2026-12-30/bench-1d9b943bf1.md)，含两组光回程、手机漫游和有线传输对照。 |
| NNP `92d6f6c8a7` | [FTTR 节点、真实端口与双频实测](docs/development/review-2026-12-30/bench-92d6f6c8a7.md)，含两组光回程、手机漫游和有线传输对照。 |
| NNP `8a9aa50c85` | [有线桥接、应用限速与双频实测](docs/development/review-2026-12-30/bench-8a9aa50c85.md)，含误分类回归、四台运行表增删、三种版本组合的有线对照及手机切换结果 |
| NNP `9348e21ce0` | [光回程、双频传输和漫游实测](docs/development/review-2026-12-30/bench-9348e21ce0.md)，含三组有线对照、手机应答、桥表迁移与自检 |
| NNP `451199273f` | [两组主从的升级与传输记录](docs/development/review-2026-12-30/bench-451199273f.md)，含八个无线接口、5 GHz 漫游拒绝、2.5 GbE 到 FTTR 的对照和自检输出 |
| NNP 主线 | [无线、漫游与 PON 复核](docs/development/review-2026-12-30/README.md)整理了 236 条历史记录。[回归方法与结果](docs/development/review-2026-12-30/verification.md)区分源码、模拟与硬件证据，实机范围以相应 NNP 发布说明为准 |
| G7615AV5 Full + Lite | [旧版 `2d7fe85ee1` 的抽查记录](https://github.com/vhu231/ZWRT-Mod/blob/5adc4086df9de586b1835f9f056aa054e6fc0a3a/changelog/v2026.12.29-2d7fe85ee1.md)覆盖保留配置升级、Lite 和原厂 G1615 重新上线 |
| G100P Full + G7615AV5 Lite | [旧版 `2d7fe85ee1` 的抽查记录](https://github.com/vhu231/ZWRT-Mod/blob/5adc4086df9de586b1835f9f056aa054e6fc0a3a/changelog/v2026.12.29-2d7fe85ee1-g100p.md)覆盖重启后双频切换和从机无线设置下发 |
| F7005MV3 Full | [旧版 `9b4cc0b9ba`](https://github.com/vhu231/ZWRT-F7005MV3/releases/tag/v2026.12.22-9b4cc0b9ba)有运营商线路记录，未覆盖 Lite 或 NNP 镜像 |

### 没有测过或需要单独验证

G100P Lite、G100S、AV5 BootWeb 布局、光纤级联、第三方 Mesh 和不同厂商 OLT 请按同一硬件和组网方向核对。[硬件候选归档](Archive/README.md)记录了还缺同板证据的改动，未进入默认构建。

## 已知风险

- **分区和恢复**　同系列的闪存容量、页大小、UBI 布局及校准数据可能不同。尤其要区分 G100P 的 256 MiB 与 512 MiB 版。救援镜像、配置和校准备份应与本机一一对应。
- **原厂主从互通**　能注册、能下发 Wi-Fi 和能转发业务要分别验证。遇到 O5 反复退回 O1，先记下跳变时间、LOS 告警、去激活次数和 OMCI 收发计数，避免反复重置覆盖现场。
- **无线和漫游**　终端扫描、切换频段或省电时，吞吐和时延可能波动。请记录终端所在节点、频段、信道、频宽及所用回程。仅凭一次测速难以区分无线链路和硬件转发问题。
- **旧版限制**　旧固件的隔离、限速、组播及隧道测试详见[原有记录](https://github.com/vhu231/ZWRT-Mod/blob/5adc4086df9de586b1835f9f056aa054e6fc0a3a/README.md#已知风险)。旧驱动的补丁编号、调试开关和测试速度不能直接套用到 NNP。

## 问题反馈

Mod 固件问题请到 [Issues](https://github.com/vhu231/ZWRT-Mod/issues) 反馈，首次安装、恢复工具和专属硬件批次问题请到上方的机型仓库。请附机型和批次、完整版本号、Full / Lite、是否保留配置、接线方式、复现步骤和预期结果。

NNP 设备可先运行只读的 `zwrt-ppu-selftest --quick`。完整自检 `--all` 会尝试 ping 网关，启用 SQM 时还会重载限速策略，请避开业务高峰。一般反馈选文本或 JSON 一种即可，提交上游 PR 时按[贡献指南](docs/development/new-device-and-pr-guide.md)准备对应的验证材料。详见[自检与故障排查](docs/diagnostics/selftest-and-troubleshooting.md)。

FTTR 从机下的终端拿不到 IPv4 时，可在主机上[核对同口回送开关](scripts/diagnostics/fttr-hairpin.md)。如果有多台从机需要互访，先保留现有设置。关闭互访会影响整个光口。

```sh
cat /etc/os-release
cat /proc/mtd
zwrt-ppu-selftest --all
# 如需 JSON，将上一行换成 zwrt-ppu-selftest --all --json
```

**公开前请逐项脱敏。** 删除序列号、MAC、设备地址、LOID、账号、密钥和原始私有报文。请勿直接上传整份备份或诊断包。使用 `--redact` 后仍要检查剩余字段。

## 向上游提交

Mod 跟随 [fxfall/ZWRT](https://github.com/fxfall/ZWRT) 当前主线。上游已采用或重写的功能沿用上游实现，仍有需要的偏好和修复再适配到新版本。通用改动按[贡献指南](docs/development/new-device-and-pr-guide.md)拆成独立 PR，附上复现方法、修改范围和验证结果。

[我们提交的 PR](https://github.com/fxfall/ZWRT/pulls?q=is%3Apr+author%3Avhu231) · [等待评审的改动](https://github.com/fxfall/ZWRT/pulls?q=is%3Apr+is%3Aopen+author%3Avhu231) · [上游提交记录](https://github.com/fxfall/ZWRT/commits/master/)

维护者有时整理后另行提交再关闭 PR。判断是否已经采用，请对照合入的代码和对应提交。

## 许可证

感谢 [fxfall/ZWRT](https://github.com/fxfall/ZWRT)、[ImmortalWrt](https://github.com/immortalwrt/immortalwrt)、[OpenWrt](https://openwrt.org/) 以及参与驱动、机型适配、工具和实机验证的[社区贡献者](https://github.com/fxfall/ZWRT/blob/88db977a6ad025b1a88648eeb34a0d26406b220f/README.md#致谢与开源许可)。ZWRT-Mod 是社区维护的第三方项目，与设备厂商和运营商没有隶属关系。

- 开源主体沿用上游 **GPL-2.0-only**，见 [COPYING](COPYING) 和 [LICENSES](LICENSES)。其他软件包按各自许可证分发。
- 预编译的 `nnp.bin`、`nnp-eth.bin` 及校验清单适用[独立的 NNP 微码许可证](package/firmware/zte/LICENSE.nnp-firmware)。免费非商业再分发须保留许可和版权声明、保持微码原样。微码构建工具链未开源。
- 在 NNP 设备上运行 `(cd /lib/firmware/nnp && sha256sum -c SHA256SUMS)` 可核对 ZX279133 和 ZX279132 两个目录中的[四个运行文件](package/firmware/zte/files/nnp/SHA256SUMS)。
