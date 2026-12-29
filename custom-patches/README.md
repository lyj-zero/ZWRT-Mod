# Custom patch list

The table below is the build-time manifest. Add every `.patch` file here and set its
state to `启用`; mark removed patches as `已删除` and remove their patch files. A
patch that cannot be applied is recorded as failed, and the build continues with the
remaining patches. The build stops for a malformed manifest, a missing enabled patch,
or an on-disk patch that is not listed.

| 补丁 | 状态 | 说明 |
| :--- | :--- | :--- |
| `iptv/br-lan-vlan-topology.patch` | 启用 | IPTV 纯 VLAN 模式下的 br-lan VLAN 拓扑调整 |
| `001-fwupdate-board-variant.patch` | 已删除 | 旧 fwupdate 机型变体补丁，已由上游实现替代 |
| `002-fwupdate-default-repo.patch` | 已删除 | 旧 fwupdate 默认仓库补丁，已由上游配置替代 |
| `003-zmesh-roomponv4.0protocol.patch` | 已删除 | 旧 RoomPON v4 协议补丁，已由新实现替代 |

构建时会按表中顺序逐项检查并应用启用补丁。单个补丁应用失败不会停止构建，会继续
应用其他补丁，并在 Actions 日志和发布说明中标为“失败”；已删除项保留为 `已删除`，
不会被应用。清单不一致或补丁文件缺失仍会停止构建。
