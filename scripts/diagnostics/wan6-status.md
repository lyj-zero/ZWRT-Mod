# 在 WAN6 状态变化前后留取脱敏快照

遇到 [上游 #907](https://github.com/fxfall/ZWRT/issues/907) 这类短时间内先后出现接口断开和恢复提示的情况，先确认实际业务是否中断。将 [wan6-status.uc](wan6-status.uc) 放到主机临时目录，在正常时、出现提示时和恢复后各运行一次，记下每次相对时间。需要 ucode 和 ubus 模块。

```sh
ucode /tmp/wan6-status.uc
```

脚本只读取本机状态，每次输出一行 JSON。它不发起续租、不重启接口、不更改 DNS 或网络设置。反馈时可附上三次输出、机型、固件版本，以及有线和无线终端当时的 IPv4、IPv6 业务表现。请勿上传配置、地址、账号、原始日志或完整 ubus 回包。

## 怎样读结果

一次 `network.interface dump` 同时取出 `wan6` 与 `wan_6`，不存在的接口为 `null`。两个名字分开看，其他自定义接口不输出。字段为 `null` 表示该项未知或不适用，数值 0 是实际读数。

| 读数 | 对照方法 |
| --- | --- |
| `up`、`pending`、`available`、`uptime`、`errors` | 依次看接口是否已起、是否正建立、设备是否可用、接口已运行秒数和本次错误条数。两次快照间运行时间变小，可能经历过重新建立。 |
| `ipv6_addresses`、`ipv6_prefixes` | 地址只统计条数。逐条保留前缀的首选期和有效期（秒），包括 0。首选期为 0 时前缀可能仍有效。没有保存前缀本身，不能按数组位置判断前缀是否相同。 |
| `default_routes`、`default_routes_without_table` | 统计接口当前路由里目标为 `::/0` 的条数，后者只数没有 `table` 字段的条目。显式指定表号的路由也计入总数。未检查内核选路或外网可达性。 |
| `dhcpv6`、`odhcp6c.state` | 接口协议是否为 DHCPv6，以及可识别的客户端状态。客户端数据在接口快照之后单独读取，切换时可能跨越两个状态。 |
| `odhcp6c.dhcp_renew`、`dhcp_rebind`、`dhcp_reply`、`dhcp_transmit_failures` | 比较同一客户端运行期间的累计计数。重启会使计数重置。收到回复不代表续租或前缀委派成功，还要看前缀有效期、路由和终端业务。 |

`odhcp6c.status` 为 `ok`、`partial`、`unavailable` 时分别表示四项计数齐全、部分可用、未取得。客户端状态单独判断。接口并非 DHCPv6、找不到可用设备名或同一设备对应多个可能的客户端时，分别标为 `not_dhcpv6`、`no_device`、`ambiguous`，跳过该客户端查询。

退出 0 表示至少找到了一个标准接口，仍可能有缺项。退出 1 时，`error` 会标明多余参数（`arguments`）、无法访问接口状态（`ubus_unavailable`）、接口列表格式异常（`invalid_dump`）或两个标准接口都不存在（`no_standard_wan6`）。最后一种情况也可能是桥接、未配置 IPv6 或使用了自定义名称，无法据此判断线路故障。
