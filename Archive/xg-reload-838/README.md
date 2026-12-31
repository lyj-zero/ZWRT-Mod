# XG(S)-PON 同值重载（待同板验证）

[上游 #838](https://github.com/fxfall/ZWRT/issues/838) 的 HX5-FM1Pro（ZX279132，XG-PON）有两组记录。第一组两次出现 `pon: init mode=xgpon`，完整初始化的触发源待查。反馈者[更正了墙钟偏差](https://github.com/fxfall/ZWRT/issues/838#issuecomment-8252090560)。另一次未见 `Reloaded config`，首次 O5 到 `service_ready=1` 约 10 分 45 秒，第二次进入 O5 到就绪约 35 秒。前 8 条 Reset 完成日志仅有 6 个不同 TCI，不能据此判断对端是否收到响应。本候选不解释这次等待，也不按 MIB 总数触发重注册。

[候选补丁](unchanged-xg-reload.patch)基于 `561c8e6f99`，未进入默认构建。同模式重载可跳过完整初始化，但[写入凭据](../../package/kernel/nnp/src/nnp_pon_hw.c)仍会写回 O1。补丁只在 XG-PON 或 XGS-PON 已配置、已初始化且正常启用时，对同时提交相同模式和等价凭据的普通 `apply` 跳过重复写入，保留调优和状态通知。首次配置、凭据变更、单独设置凭据、强制重置、显式重注册、紧停及 GPON、EPON 不走此分支。

## 已验证的范围

从驱动提取实际配置处理函数，用 GCC、Clang 分别回放配置、凭据变更、失败重试和显式控制请求，含 ASan、UBSan。原逻辑可重现同值重载仍调用凭据下发，补丁后的检查通过。另在上游 `c30d78536d` 上应用这份补丁，以 Linux 7.3.10 的 ZX279132、ZX279133 两套配置编译内核和 NNP 模块，未见警告。测试用替身记录硬件调用，尚未做 XG(S)-PON 实机或线路验收。

## 同板对照

1. 同一测试线路对照原版和仅加此补丁的版本。冷启动后先不操作，记录首次 O5、T-CONT、GEM、VLAN、`service_ready=1` 和拨号成功的相对时间。
2. 业务稳定后保持配置不变，分开测试 `zte-ponctl apply` 和 `/etc/init.d/zte-pond reload`。若离开 O5、重置 MIB 或中断业务，不通过。出现完整初始化时另查调用来源。显式重注册应仍可执行并恢复业务。
3. 仅分享事件前后各约 10 秒的相对时间、进程名、事件名和状态变化。移除设备标识、地址、认证信息与密钥。XGS-PON 需独立实测。
