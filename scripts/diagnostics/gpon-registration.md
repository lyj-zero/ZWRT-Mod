# 观察 GPON 从机反复注册

[AV5 #47](https://github.com/vhu231/ZWRT-G7615AV5/issues/47) 的从机短暂进入 O5 后反复重新注册，数小时后才有业务。这个脚本在 **GPON 从机** 上记录注册状态、去激活计数和第一批业务流出现的先后顺序。

把 [gpon-registration.uc](gpon-registration.uc) 放到从机的 `/tmp`，在下次自然出现问题时运行。无需为了采样重启、重新注册或改认证参数。网络已恢复时请保留现状。

```sh
ucode /tmp/gpon-registration.uc 21600
```

默认观察 6 小时，接受 1 到 43200 秒的整数。每 10 秒尝试一次，按 Ctrl+C 提前结束。每次只调用 `zte-ponctl status-json`，单次命令超时为 4 秒，最后一次读取可能稍晚结束。脚本不修改配置、不操作激光器、不重启服务，也不落盘。需要固件已有的 `ucode`、`fs`、BusyBox `timeout` 和 `zte-ponctl`。

## 应该分享什么

只分享检查过的最后一行 `summary` 和从机固件版本。原始 `status-json` 含设备和认证信息，不要上传。脚本只取 `driver` 的数值字段，按已加载的内核模块标注 `npu_pon`（旧版）或 `nnp`。模块无法唯一确认时记录错误。两种驱动的恢复策略各异，宜在同次运行内对比。

- 时间 `ms` 是采样开始后的毫秒数。最多输出 32 条事件和 1 份摘要。即使事件被省略，摘要的 `stats.first_configured` 仍保留第一次配置完成的快照，`latest_transition` 保留最近一次配置完成或丢失时的相邻快照。
- `state=5` 表示 O5。`configured` 要求同时有 O5、`ready=1` 和 `flows>0`。它只能说明驱动报告已配置业务流，实际联网与主从纳管还需另行验证。开始观察时已经就绪或前次读取中断，`previous` 为 `null`，无法计算等待了多久。采样间短暂的状态变化可能漏掉。
- 对比同一对快照里的 `deact` 和 `dis_sn`，看去激活与禁用序列号消息的计数是否增长。去激活消息可包含广播和重复消息，不能把累计数当作失败次数。`fifo_recov`、`o5_recov` 是驱动报告的恢复计数。`omci_rx`、`omci_tx` 是本端收发计数。`los` 仅反映采样时的失光状态。
- `stats.errors` 记录读取或字段错误，`last_error` 记录最近一次原因。缺值按读取缺口处理，不补零。连续 3 次失败会提前停止，结束时仍未读到有效样本则 `failed=true`，退出码为 1。计数下降或模块变化记入 `breaks`，与读取缺口一样会中断相邻快照的比较。

## 离线回归

在仓库根目录运行下列命令。用例模拟时间、模块和命令输出，不读取设备。

```sh
ucode scripts/diagnostics/tests/test_gpon_registration.uc
```
