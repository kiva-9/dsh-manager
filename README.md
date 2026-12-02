# DSH Manager

[English](README.en.md) · [本机验收记录](docs/ACCEPTANCE.md) · [工程审计](docs/ENGINEERING-AUDIT.md)

在 Apple Silicon Mac 上，从菜单栏安装、启动和管理多个 DeepSeek Harness Web 实例。每个实例有独立的数据目录和端口。点击「打开 Web」，会在系统默认浏览器中进入刚启动的 DSH。这个项目由社区独立维护，使用官方 npm 包 `@deepseek-ai/dsh`。Manager 源码采用 MIT 许可。

![实例管理窗口，左侧选择实例，右侧查看进程、健康检查与诊断](docs/images/instances.png)

*实例页示意。图中为测试实例；实际运行时可在这里查看自己的进程和认证探测结果。*

## 环境要求

- macOS 14 及以上，Apple Silicon
- Swift 6.2 / Command Line Tools 或完整 Xcode
- 首次安装需要访问 npm Registry 与 nodejs.org

构建应用 **不需要完整 Xcode**。本机 CLT 门禁使用 `swift build` 与 `dsh-smoke selftest`；XCTest 在 CI 或安装完整 Xcode 的机器上运行。

## 从源码构建并打开

```sh
git clone https://github.com/kiva-9/dsh-manager.git
cd dsh-manager
sh Scripts/assemble-app.sh
open build/DSHManager.app

# 生成安装镜像和压缩包，并验证校验和
sh Scripts/package-release.sh
sh Scripts/verify-candidate.sh build/dist
```

产物：

- `build/DSHManager.app`
- `build/dist/DSHManager-1.0.0-arm64.dmg`
- `build/dist/DSHManager-1.0.0-arm64.zip`
- `build/dist/SHA256SUMS`
- `build/dist/sbom.cdx.json`
- `build/dist/provenance.json`

本机构建默认使用 ad-hoc 签名。公开源码可按上述步骤自行构建。面向其他 Mac 的正式安装包还需要 Developer ID 签名及 Apple 公证。

## 使用

1. 打开 **DSH Manager**。
2. 新建隔离实例。Manager 创建独立 `DSH_HOME` 与 `DSH_AGENTS_HOME`，不会使用官方保留的 `desktop` Profile。
3. 选择 Registry 渠道。Manager 在运行时解析为精确版本，并显示 Node 要求、SRI 和预发布状态。
4. 阅读并同意披露的 npm lifecycle script 集合。这些脚本、插件和原生扩展以当前 macOS 用户权限运行，批准前请核对包名、命令及摘要。
5. 在菜单栏点击 Manager 图标，选择实例并启动。“就绪”要求当前批次就绪日志和 `303 + Set-Cookie` 认证探测同时通过。
6. 点击 **打开 Web**。Manager 用系统默认浏览器打开 DSH 官方就绪入口，认证由 DSH 与浏览器处理。

## 核心能力

- 动态 npm Registry 渠道：Alpha、Next、Latest 与历史精确版本
- 隔离 Node.js 运行时，不依赖系统 Node 或全局 npm
- 多版本、多实例共存，独立 home、Profile、端口与启动策略
- 精确进程组控制、身份复核、优雅停止、detach/adopt、健康检查、运行时长、CPU 与内存
- 事务化更新：旁路安装、备份、新数据世代、smoke、原子切换、健康观察与回滚
- 加密备份、世代历史、安全清理与显式恢复
- 脱敏实时日志、搜索、过滤、诊断导出与秘密扫描
- 菜单栏快捷操作 + 完整原生管理窗口
- Manager 自更新支持 GitHub Releases 或 JSON feed，与 DSH 运行时更新完全分离

## Manager 自更新

默认从本项目的 GitHub Releases 查询 Manager 更新。仅有源码提交时不会出现可安装的更新。维护自己的分支时可在构建阶段指定其他来源。

```sh
DSH_MANAGER_GITHUB_REPOSITORY=owner/repo sh Scripts/assemble-app.sh
# 或
DSH_MANAGER_UPDATE_FEED_URL=https://example.com/dsh-manager-feed.json DSH_MANAGER_GITHUB_REPOSITORY= sh Scripts/assemble-app.sh
```

GitHub 来源需要 ZIP 资产和 SHA-256 校验资产或 GitHub asset digest。JSON feed 格式：

```json
{
  "version": "1.1.0",
  "build": "2",
  "url": "https://example.com/DSHManager-1.1.0-arm64.zip",
  "sha256": "<64 位十六进制>",
  "sizeBytes": 12345678,
  "notes": "发布说明",
  "publishedAt": "2026-01-01T00:00:00Z"
}
```

更新会校验大小与 SHA-256、验证应用身份、备份当前 app 并替换。新版本需要重新启动后生效。更新不会修改 DSH runtime、实例数据、Profile 或凭据。未配置更新源时界面会明确显示“未配置”。

## 状态与数据

默认 Manager 状态根：

```text
~/Library/Application Support/com.dshmanager.app/State
```

开发时可覆盖：

```sh
DSHMANAGER_STATE_ROOT="$PWD/.local-state" build/DSHManager.app/Contents/MacOS/DSHManager
```

实例数据位于 Manager 的版本化 data-generation 根目录。Manager 不写入官方 Desktop 的 `userData` 或保留的 `desktop` Profile。

## 测试与验收

```sh
sh Scripts/run-tests.sh
.build/release/dsh-smoke selftest
.build/release/dsh-smoke self-update
.build/release/dsh-smoke registry --list
.build/release/dsh-smoke install --channel alpha --approve-scripts
.build/release/dsh-smoke live --root "$PWD/artifacts/acceptance/live-root" --keep-root --open-browser
sh Scripts/render-ui-snapshots.sh
```

`dsh-smoke` 输出 JSONL，不打印已注册秘密。真实安装命令会在隔离临时根中下载 Node 和官方 npm 包、执行披露脚本、验证原生产物并运行真实 Web smoke。

### 如何判断一次更新成功

后台安装完成后会停在 `READY`。确认激活前先保存工作，Manager 无法查询官方 DSH 内部的任务。激活会停止受管实例、备份数据，并在独立数据世代上启动新版本。遇到 `RECOVERY_REQUIRED` 时保留实例目录、备份及诊断记录。历史回滚选择的是一对已保存的运行时与数据，切回后，新版本产生的数据仍保留在自己的世代中。

维护页还原备份前会保存当前数据，并把还原意图写入事务日志。若 Manager 在切换数据后意外退出，重开会核对当前指针与进程身份。新实例已健康则确认还原，尚未启动则恢复原停机状态；身份冲突时保留记录供重查。

真实验收会下载依赖、执行官方安装脚本，并在独立根目录写入测试实例。建议为安装树和更新备份预留数十 GB 空间。`--open-browser` 会在本机默认浏览器打开一次实例页面；保留测试根目录可复查事务和进程回执。

## 正式签名与公证

```sh
SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" sh Scripts/sign-app.sh
APPLE_ID=you@example.com \
APPLE_APP_SPECIFIC_PASSWORD=... \
APPLE_TEAM_ID=TEAMID \
sh Scripts/notarize-app.sh
```

不要提交证书、Apple 密码、npm token、DSH token 或凭据。

## GitHub Actions

- `.github/workflows/pr.yml`：托管 ARM64 构建、CLT 门禁、app bundle 与测试 DMG
- `.github/workflows/candidate.yml`：推送 main 后构建候选包，执行测试并生成 SBOM 与 provenance
- `.github/workflows/publish.yml`：手动触发正式发布，使用 production 环境、校验候选来源、签名并公证。维护者可在 GitHub 设置环境审批人

工作流使用 ARM64 macOS runner，并在构建前断言架构。

## 当前边界

- 官方 DSH 没有第三方任务查询或准入 API，因此 Manager 将任务状态视为 **unknown**，不会静默更新运行中的实例。
- 自动 DSH 安装只推进到 `READY`；激活必须显式停止并确认。
- 浏览器认证和会话由 DSH 与默认浏览器负责。Manager 不内嵌 WebKit，不管理浏览器 Cookie。
- 本机 ad-hoc 包未经公证；正式发布需要 Developer ID 凭据和受保护 CI 环境。

## 常见情况

| 现象 | 如何处理 |
|---|---|
| 已显示 `READY`，运行中的 DSH 仍是旧版 | 在 DSH 中保存工作，回到 Manager 确认停机并激活。切换完成后再从「打开 Web」进入该实例。 |
| 重开 Manager 后报告进程身份不符 | 保留实例目录与当前进程，从诊断页导出脱敏记录。不要仅凭端口或旧 PID 手动终止进程。 |
| 需要从备份找回数据 | 先停止对应实例，在维护页选定来源备份并确认。恢复前会另存当前数据，完成后可核对新旧数据世代。 |
| 切换到 `latest` 后版本号比 Alpha 低 | 渠道由上游发布者指定。确认界面显示的精确版本，并按该版本的数据兼容要求决定是否激活。 |

## 文档

- 产品基线：[PRODUCT.md](PRODUCT.md)
- 设计系统：[DESIGN.md](DESIGN.md)
- 官方行为审计：[docs/DSH-AUDIT.md](docs/DSH-AUDIT.md)
- 架构：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- 可靠性：[docs/RELIABILITY.md](docs/RELIABILITY.md)
- 构建发行：[docs/BUILD-RELEASE.md](docs/BUILD-RELEASE.md)
- 测试策略：[docs/TEST-STRATEGY.md](docs/TEST-STRATEGY.md)
