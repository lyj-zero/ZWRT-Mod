# ZWRT 文档目录

**简体中文** | [English](README.en.md) · [返回项目首页](../README.md)

本目录按用途分为四个子目录，收录刷机教程、编译说明、排障手册与新机型开发规范：

| 目录 | 文档入口 | 主要内容 |
| :--- | :--- | :--- |
| **`flashing/`** | [刷机安全须知与机型刷机总表](flashing/README.md) ([English](flashing/README.en.md))<br>各单机型 `ttl-flash-*.md` 与 [`sr7420.md`](flashing/sr7420.md) | 3.3V TTL 串口接线注意事项、5 种分区引导方式对比，以及各机型的具体刷入与救砖步骤 |
| **`build-and-packages/`** | [编译指南](build-and-packages/build-guide.md) ([English](build-and-packages/build-guide.en.md))<br>[内置软件包与插件说明](build-and-packages/packages-matrix.md) ([English](build-and-packages/packages-matrix.en.md)) | Linux 编译环境准备、3 行最小配置编译方法、`SR7420` 外部打包参数、默认驱动与可选 LuCI 插件列表 |
| **`diagnostics/`** | [硬件自检、常见排障与提单指南](diagnostics/selftest-and-troubleshooting.md) ([English](diagnostics/selftest-and-troubleshooting.en.md)) | `zwrt-ppu-selftest` 10 域自检与 `nnp_direct_ft_selftest.sh` 说明、光口/桥接/无线/流控排查方法，以及提单脱敏须知 |
| **`development/`** | [新机型适配与 PR 提交规范](development/new-device-and-pr-guide.md) ([English](development/new-device-and-pr-guide.en.md)) | 适配新光猫前需采集的 10 项原厂硬件参数、`.dts + .mk` 编写模板与内核补丁 `0-offset` 要求 |
| **上海电信 IPTV** | [上海电信 A+B 双平面 IPTV 配置](iptv-shanghai.md) ([English](iptv-shanghai.en.md)) | A+B 混合口桥接拓扑（VLAN 1 未标记 + VLAN 85 标记）、插件预设值与 Option 125 自动注入、验证与排障 |

## 常用入口

- **确认机型支持情况与能否刷入闪存**：见首页 [支持机型与固件](../README.md#支持机型与固件)
- **首次拆机接 TTL 刷入固件**：请先阅读 [`flashing/README.md`](flashing/README.md) 顶部的五条安全红线
- **遇到问题需要提交 GitHub Issue**：请按 [`diagnostics/selftest-and-troubleshooting.md`](diagnostics/selftest-and-troubleshooting.md) 附上 `zwrt-ppu-selftest --all --json` 输出
- **准备适配新机型或提交代码 PR**：请先阅读 [`development/new-device-and-pr-guide.md`](development/new-device-and-pr-guide.md)
- **配置上海电信 A/B 双平面机顶盒**：见 [上海电信 A+B 双平面 IPTV 配置](iptv-shanghai.md)
- [NNP 测试版 eb5bc3eb88 的 ZMesh 同步、IPTV 与四机实测](development/review-2026-12-30/bench-eb5bc3eb88.md)
- [NNP 测试版 1d9b943bf1 的 ZMesh 与有线收发实测](development/review-2026-12-30/bench-1d9b943bf1.md)
- [NNP 测试版 92d6f6c8a7 的四台实测与 FTTR 节点对照](development/review-2026-12-30/bench-92d6f6c8a7.md)
- [NNP 测试版 8a9aa50c85 的四台升级记录](development/review-2026-12-30/bench-8a9aa50c85.md)包含影音限速误分类的验证范围、下载和校验信息、光回程与漫游实测。
- [NNP 测试版 9348e21ce0 的四台升级记录](development/review-2026-12-30/bench-9348e21ce0.md)包含三份镜像的适用布局、双频传输、漫游结果和已知限制。
- [无线、漫游与 PON 复核](development/review-2026-12-30/README.md)收录 236 条历史记录、NNP 主线修复和硬件验证条件。
