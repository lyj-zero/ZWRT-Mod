# 用 GitHub Actions 编译 G7606V6 / G7615AV5 固件

工作流：`Build firmware packages`（[`firmware-build.yml`](../../.github/workflows/firmware-build.yml)）。每天北京时间凌晨 2 点自动运行；也可手动选择机型、是否同步上游和是否发布。

默认编译 G7606V6 与 G7615AV5 的 Full、Lite、Transit 六个包，并统一发布到一个正式 Release（标记为非 Latest）。这点很重要：`fwupdate` 会跳过 Pre-release，只检索正式 Release。**编出来的包都没有在设备上验证过。** 工作流不会改动 Latest，也不会改动机型仓库的 `firmware/`。旧的 `auto-build-release.yml` 已由这两条工作流取代，避免存在另一套硬编码构建和发布逻辑。

## 触发

网页：仓库的 Actions → `Build firmware packages` → `Run workflow`，通常分支选 `next`。

命令行：

```bash
gh workflow run firmware-build.yml -R lyj-zero/ZWRT-Mod --ref next \
  -f ref=next -f devices=both -f sync_upstream=true -f publish=true
```

| 输入 | 默认 | 说明 |
| :--- | :--- | :--- |
| `ref` | `next` | 要编译/同步的分支。关闭上游同步后也可填标签或完整提交 SHA |
| `devices` | `both` | `both`、`g7606v6` 或 `g7615av5` |
| `sync_upstream` | 开 | 同步 `vhu231/ZWRT-Mod` 并推回当前仓库；G7615AV5 配方在云端临时合并上游，不推送配方仓库 |
| `config_only` | 关 | 只展开并上传所选机型的 `.config`，不编译、不发布 |
| `publish` | 开 | 编译结束后将成功产物统一发布为一个正式 Release（非 Latest） |

打开 `sync_upstream` 时，`ref` 必须是分支名；同步冲突会明确失败，不会自动覆盖冲突内容。工作流用 `GITHUB_TOKEN` 将 ZWRT-Mod 合并上游后的提交推回当前仓库。G7615AV5 配方在云端临时合并个人仓库 `main` 与 `vhu231/ZWRT-G7615AV5` 的 `main`，只把合并结果用于本轮构建，不推送回个人仓库，也不需要额外密钥；合并冲突会停止本轮，关闭同步时则只用个人仓库配方。

## 选择包

| `packages` 的写法 | 选中 |
| :--- | :--- |
| `all` | 全部 |
| `own` | 三个自有机型的 9 个包（同时会打包 G100P 的 zttl 套件） |
| `default` | 其余机型，用仓库默认配置 |
| `g7615av5`、`g100p`、`f7005mv3` | 该机型的所有包 |
| `g100p-lite`、`zte_f7615uv3b`、`skyworth_*` | 按包名、设备名或通配符选 |

写错名字会直接报错，不会悄悄少编。

| 自有机型 | 包 |
| :--- | :--- |
| G7606V6 | `g7606v6-full`、`g7606v6-lite`、`g7606v6-transit` |
| G7615AV5 | `g7615av5-full`、`g7615av5-lite`、`g7615av5-transit` |
| G100P-17N3 | `g100p-full`、`g100p-lite`、`g100p-migrate`；Full 和 migrate 都成功时另有 `g100p-zttl` |
| F7005MV3 | `f7005mv3-full`、`f7005mv3-lite`、`f7005mv3-transit` |

F7005MV3 Lite 面向需要自行配置光桥的用户。它保留 PON 管理、硬件转发、LuCI、防火墙、SSH 和在线更新，不自动修改光口注册、VLAN 或桥接设置。只读镜像中的 `/etc/zwrt-edition` 标记让更新程序只推荐 Lite 包。过渡镜像由 Full 和 Lite 共用，不能用作日常升级包。

选择单个机型时只生成该机型的三个包。G7606V6 使用个人仓库 `main` 的配方；G7615AV5 根据同步开关使用个人配方或本轮临时合并后的配方。编译旧版本源码时，当前 overlay 不一定匹配。

构建镜像、manifest 和 `.config` 文件名末尾都会附加 `REVERSION`（例如 `-r123+4-0123456789`），供 `fwupdate` 按版本识别；同一轮所有机型使用同一个源码版本后缀。

自定义补丁清单是 [`custom-patches/README.md`](../../custom-patches/README.md)。每个构建 job 会按清单逐项检查并尝试应用。补丁本身应用失败不会中止构建；失败补丁会记录原因，继续尝试其他补丁，并在 release 的本地补丁状态表中标为“失败”。清单重复、缺失或未登记补丁仍会报错，避免状态表与实际文件不一致。

## 下载

运行页面底部的 Artifacts，每个包一个，名为 `firmware-<包名>`，保留 14 天：

- 固件（`.bin` 或 `.itb`）
- `.manifest`：软件包清单
- `.config`：完整编译配置
- `.build-info.txt`：版本号，以及源码、机型仓库、各 feed 的提交
- `SHA256SUMS`

也可以用命令下载：

```bash
gh run download <运行编号> -R vhu231/ZWRT-Mod -p 'firmware-g7615av5-*'
```

运行页面的 Summary 列出每个包的结果。一个包失败不影响其他包；失败的包会上传 `logs-<包名>`。只想重试失败的包，点 `Re-run failed jobs`。重试使用这轮开始时锁定的提交；源码或机型仓库的脚本改过之后，要重新触发一轮。

## 自动发布

编译结束后，[`firmware-publish.yml`](../../.github/workflows/firmware-publish.yml) 自动运行，把这一轮的包发布为一个非 Latest 的正式 Release，标签是 `v日期-时分-提交-ci运行编号`，日期和时分是提交的北京时间：

- 发布页按机型列出镜像下载链接，随后列出本地补丁应用状态、两次发布间新增的 `changelog/` 版本变化（每项链接到源码中的 changelog），以及相对上次发布的其他提交。清单、编译配置和来源合并在 `build-details.tar.gz`。
- 有包编译失败时，照常发布其余的包，并写明哪些没有收录。`Re-run failed jobs` 成功后，缺的文件会补进同一个 Release。
- 标签在编译开始时就建好，编译期间改动 `next` 上的工作流不影响发布。取消运行时，没有对应 Release 的标签会自动删除。
- 用 `ref` 编旧提交时，如果它的 `.github/workflows/` 和 `next` 上的不一样，GitHub 不允许工作流建标签。编译照常进行，但 `Tag the source for the release` 会给出警告和一条命令，在编译结束前运行它就能照常自动发布。错过了就先运行这条命令，再用下面的命令手动发布。
- 不发布的情况：运行被取消、触发时关闭了 `publish`、打开了 `config_only`，或者一个包都没有编成。

也可以手动发布一轮已经结束的编译。`dry_run` 只列出文件和发布说明，不发布：

```bash
gh workflow run firmware-publish.yml -R vhu231/ZWRT-Mod --ref next -f run_id=<运行编号> -f dry_run=true
```

## 缓存

只有 `Prepare the shared caches` 这个 job 写缓存，各个包只读取。并发构建上限为 4，避免多个大镜像同时解压/编译导致 runner 磁盘耗尽。

| 缓存 | 何时重建 |
| :--- | :--- |
| `fw-host-v2-*`：host 工具 | host 工具输入变化时；可回退到同 runner 的历史缓存并增量更新 |
| `fw-toolchain-v2-*`：交叉工具链 | 工具链输入变化时；同目标/编译器兼容组可恢复历史缓存并增量更新 |
| `fw-dl-v2-*`：源码下载 | 下载文件内容变化时；本地下载目录达到 2.5 GB 时重建 |
| `fw-ccache-v2-*`：编译缓存 | 按兼容编译器前缀复用历史缓存；工具链准备或预热后保存更新 |

host 工具和交叉工具链分开缓存。精确命中时直接复用；输入变化但兼容前缀相同时，会恢复最近的同组缓存，让 `make prepare` 更新需要变化的部分。精确命中部分的构建标记会保留，回退缓存对应部分不更新时间戳，避免旧产物被误认为最新。交叉工具链兼容组会在目标、GCC、binutils 或 musl 版本/配置改变时变更；单独的 musl 补丁更新不改变兼容组，但会触发工具链缓存更新。ccache 依据编译器兼容组回退，具体对象仍由 ccache 根据源码和编译参数校验。

GitHub Actions 缓存条目不可原位覆盖。新版缓存成功保存后，流程会删除本分支上被替代的旧条目，避免每次内容更新都长期累积一份；删除仅作用于当前分支，不会清理默认分支缓存。下载缓存按文件内容生成版本键，变化后同样保存新条目再删除旧条目。ccache 上限 3 GB，下载目录达到 2.5 GB 时重建；GitHub 也会按仓库额度自动淘汰较旧或长期未用的缓存。

准备阶段的源码下载会检查 `make download` 输出；发现缺源错误时最多重试三次，仍失败则提前终止准备，避免后续每个设备构建都延迟失败。

准备阶段只启用 `devices` 所选的 G7606V6/G7615AV5 配置，不再启用 ZX279133 下所有设备的 profile。安全扫描会扫描这些所选 profile 的模块包；扫描结果以 warning 方式继续构建，并写入运行摘要和 `security-report-prepare-*` artifact，不会因未解决的 CVE 中断编译。
