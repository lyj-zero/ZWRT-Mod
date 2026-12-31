# NNP 双向状态短采样

用于检查一条受控 TCP 连接在两次读取时的方向状态。本脚本读取的两个接口不提供可归属该五元组的独享包数或唯一连接代号，无法借此证明某条连接的硬件转发量。

## 操作

1. 选用自己控制的 LAN 客户端和经该路由器 WAN 转发的外部服务器，确认地址、路由和实际流量。先建立一条持续传输的 TCP 连接，让它覆盖整个采样窗口。避免同一服务器端口的并发连接，包括测速工具额外建立的控制连接。路由器本机收发、代理终止的连接和 LAN 内互测不适用。
2. 把 `nnp-flow-window.uc` 放到路由器的 `/tmp` 后执行下列命令。将 `46171` 替换为服务器 TCP 端口。等待时间可选 3 至 10 秒，默认 5 秒。
3. 启动后从标准输入键入一行 `客户端IP 服务器IP`，用空格分隔两个不同的同族 IPv4 或 IPv6 地址，按回车。终端可能回显输入。反馈时仅复制输出的 JSON，勿发终端截图、地址或原始表。

```sh
ucode /tmp/nnp-flow-window.uc 46171 5
```

依赖 `ucode` 和 `fs`。脚本只读取标准输入、`/proc/net/nf_flowtable_hw` v1 和已有的 `/sys/kernel/debug/nnp/ft_stats`，不挂载 debugfs、不改配置、不主动发包、不写文件。两轮读取之间等待指定时间，文件读取并非原子操作。

## 解读结果

- `same_tuple` 表示两轮均有唯一的相邻 original 和 reply 行，正向目的端口与反向源端口都匹配，地址和端口互逆。还核对两方向的接口、优先级与尝试次数。两次读取之间仍可能复用完全相同的五元组，脚本也无法自行验证 LAN/WAN 位置及传输是否持续。
- `first`、`last` 各列两方向的 `state`、`errno`、`stats_errno` 和共用的 `hw_mask`。掩码 `0x1`（bit 0）对应正向，`0x2`（bit 1）对应回向。比较两次掩码看 `hw_changed`。即使掩码都是 3，也只能说明两个采样点上的标记。
- `nat_or_asymmetric` 表示回向目的地址或端口不对称，可能经过 SNAT。`pending` 表示处理尚未结束。这两类只列两个时点的方向状态，`activity` 为 `not_compared`。
- 任一方向出现 `removed` 或 `quarantined` 时，也保留方向状态并标记 `not_compared`。单向移除可能发生在另一方向仍安装时，也可能出现在拓扑变化后，无法据此判定原因。`dying`、`closing`、`teardown` 任一置位则标记 `inactive`。关闭、缺方向、重复、会话变化、未找到或格式异常时，不给出方向配对结果。
- `global_delta` 只包含**全机**的 `stat_pkts`、`stat_bytes`、`stat_err`、`smmu_err` 增量。`global_activity` 可能来自其他连接。`no_traffic_delta` 表示没观察到全机包或字节增长，不能据此判断单流成败。计数回退、`gen4` 或 `epoch` 字段变化、`ft_stats` 报告硬件卸载未启用或统计不可读时，增量为 `null`。这两个字段来自 ZCAM，接口没有提供硬件统计重置代号，无法识别全部重置。

## 离线回归

在仓库根目录执行 `ucode scripts/diagnostics/tests/test_nnp_flow_window.uc`。测试使用合成数据替换设备文件、标准输入和等待函数。
