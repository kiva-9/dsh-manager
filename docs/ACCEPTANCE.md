# DSH Manager 2.0 本机验收

2026-12-02，Apple Silicon、macOS 27.2.1、Apple Swift 6.2。使用新的私有状态目录及隔离的既有测试资料。真实用户的 DSH 环境、官方 Desktop、原有登录配置及正在运行的旧版 Manager 均独立保留。

## 官方 npm 和用户数据

| 操作 | 实际观察 |
| --- | --- |
| 首装 | Registry 返回 latest/next 对应 0.2.2-rc.5，alpha 对应 0.2.3-alpha.3。从官方源安装选定的精确版本并启动。 |
| 浏览器认证 | 无凭据时 HTTP 401，本次启动入口返回 303 和 Cookie；携带 Cookie 读到官方 HTML（200）。系统默认浏览器接受打开请求。 |
| 重新接管 | 断开 Manager 后重新建立运行时，核对到同一 PID 和启动编号，服务继续运行。 |
| 后台准备 | 准备 alpha 时旧版保持就绪，PID 和启动编号保持一致。 |
| 真实更新 | 0.2.2-rc.5 升至 0.2.3-alpha.3，原路径的 AGENTS.md 和有效的 SKILL.md 逐字节吻合。 |
| 程序回退 | 在 alpha 下改写说明文件，再切回 0.2.2-rc.5。两个 home 仍在原路径，新写入的内容保留。 |
| 单独恢复 | 选择更新前的备份，读回修改前的文件，当前程序仍为所选旧版。 |
| 手动停止 | 停止后在同一次开机中重开 Manager，服务保持停止；显式启动和重启可以重新取得就绪证据。 |

实测通过应用使用的同一个 DSHRuntime、真实 Node、npm、独立 helper 与官方 Web 认证。CLI 验收使用内存钥匙串以隔离每次测试的密钥。代表性数据为两个固定 home 中的指令和技能文件。未使用真实账户的对话或模型付费请求。

## 原生菜单和迁移

原生应用在独立状态目录启动，状态项可打开菜单。通过生产 SwiftUI 和 AppKit 控件完成默认 Alpha 渠道安装。运行中点「停止」时实际弹出保存工作提示。取消后 PID 保持一致，确认后服务停止。原生启动和重启、关闭日志窗口后服务继续运行、重新打开后保留手动停止状态均通过。浅色和深色均从实际 SwiftUI 视图渲染，覆盖 14 个状态与外观组合。设置窗口实测内容尺寸为 470 × 490 pt。详细观察见[原生界面记录](evidence/native-menu.jsonl)。

使用 f109102 中的旧版 InstanceStore 和 GenerationStore 写入新测试目录。单来源自动选择当前数据；两实例要求明确选择。分别逐项核对旧目录 35 和 70 个条目的内容、权限及链接目标。旧版 UUID 大小写与 macOS 临时目录别名均有回归验证。另在既有隔离夹具上只读核验两个真实官方程序的旧清单、安装回执、CLI、文件模式与散列。见[迁移证据](evidence/legacy-migration.jsonl)。

## 构建与自动化

本机运行 ARM64 release 构建，启用 warnings-as-errors。使用真实 helper 的写锁测试涵盖并发启动、重叠路径、别名、后代进程和 Manager 先退出。Manager 自更新测试使用独立、临时签名的两个 app，验证成功替换、SHA-256、签名、错误归档、失败撤销及 DSH 数据保留。

本机安装的是 Command Line Tools。Swift Testing 使用随 CLT 提供的 Testing.framework；XCTest 用 swift-corelibs-xctest 的 swift-6.2-RELEASE（5c7856d）运行。四个测试 target 另经 SwiftPM 用 Swift 6 编译。Core 22、Storage 22、Runtime 41、App/Platform 20，共 105 项，全部通过。GitHub 工作流使用完整 Xcode 的 swift test，候选构建和正式发布分别设有验证步骤。

## 工程对比

| 维度 | 1.x 基线 | 2.0 |
| --- | --- | --- |
| 日常入口 | 六页控制台、在多个实例中选择 | 菜单栏直接控制唯一服务，辅助窗口按需打开 |
| 持久化 | 程序和数据配对，更新复制数据世代 | 固定两个 home，切换程序；覆盖数据须独立恢复 |
| 历史和恢复 | 激活、世代、事务控制台 | 历史程序、加密备份和必要的恢复提示 |
| 运行基础 | helper、Node、Registry、npm、浏览器、自更新 | 保留并复核身份、写锁、认证、默认浏览器及独立自更新 |

按 1.x 工程审计的同一口径，统计非空、非整行注释的物理行；符号链接不重复计入。生产范围包括 App、Core、Runtime、Storage、Platform、UI、helper 和 CArchive。

| 范围 | 1.x 文件 | 1.x 有效行 | 2.0 文件 | 2.0 有效行 |
| --- | ---: | ---: | ---: | ---: |
| 生产源码 | 170 | 28,876 | 84 | 11,678 |
| 测试与夹具 | 108 | 11,051 | 40 | 3,406 |
| dsh-smoke | 12 | 3,221 | 3 | 474 |
| 其他工具、脚本、工作流及 Package.swift | 28 | 1,479 | 21 | 771 |

## 故障与日志验证

在独立测试根中让目标版本启动后改写两个 home 并异常退出。Manager 恢复了更新前备份，旧程序重新通过认证。随后验证了受管子进程意外退出后的重新启动，及把历史数量调至 0 时仅清理非当前程序。日志测试在屏幕可见的最近记录和磁盘 JSONL 中同时查找 7 个真实启动令牌及一个会话 Cookie，均未发现泄露，子进程输出仍可见。

首次冷安装从官方源下载 Node 和 npm 包。修复子进程日志后，最终验收在全新的用户数据根中重跑，复用了隔离冷安装留下的受管 Node 和 npm 下载缓存。程序由 npm 重新安装。完整摘要见[真实版本切换记录](evidence/official-versions.txt)。

## 分发与系统边界

ARM64 app、DMG 和 ZIP 在本机生成，采用 ad-hoc 签名。首轮本机交付时，GitHub Actions 配置保留了 PR、候选和带签名公证的发布流程；远端工作流运行、Developer ID 签名、Apple 公证和另一台干净 Mac 的 Gatekeeper 验收属于独立步骤。可在 GitHub 对该提交运行 Candidate 验证远端构建；生产环境取得签名与公证凭据后可按构建说明运行 Publish。

已在安装目录使用独立 bundle 身份，从实际设置开关完成 macOS 登录项「未启用 → 已启用 → 未启用」，验证后清理临时 app 和对应状态。整机重登及重启后的图形会话启动需要单独的 macOS 登录会话复验。这里没有注销当前用户。

## 首轮本机安装包

从干净源码提交 `f28fc90fc3b3bb663e91c3f0f8645f087f164005` 构建 2.0.0（build 5）。本机安装包位于 `build/2.0.0/`。已验证 app 和 helper 均为 ARM64，严格签名校验通过。DMG 校验后只读挂载，核对镜像内的 app、helper、Info.plist 与交付目录一致，再通过 LaunchServices 启动交付的 app，确认它在独立根创建了固定环境。

工作流通过 actionlint 1.7.7 静态验证。候选脚本、release 构建和包校验在本地执行。

- `DSHManager-2.0.0-arm64.dmg` 的 SHA-256 为 `f12377ba227a5ab1f633755d4ddee39a1e03c83f91ff9cdddfdc38955638e3bb`。
- `DSHManager-2.0.0-arm64.zip` 的 SHA-256 为 `256b8f2d471f830e7d548ebe94b50b6411ebf983f097e2bd2bf2d58689c6c2b6`。

## 合并前专项验收

本轮在 [PR #1](https://github.com/kiva-9/dsh-manager/pull/1) 上验收。PR 工作流在 Apple Silicon runner 上通过完整 Xcode 执行 `swift test`，组装 ARM64 app，生成 DMG 并执行 `hdiutil verify`。随后核对发行清单中的 SHA-256 和构建来源。每次运行产出的 DMG 位于该次 Actions artifact 的 `build/dist/`。工作流详情和结果见 [PR 检查记录](https://github.com/kiva-9/dsh-manager/pull/1/checks)。

**安装脚本。** 首装、后台更新与手动准备共用显式的 `npm install --ignore-scripts`。该策略跳过包和依赖的安装钩子，覆盖 npm 的隐式原生安装步骤。Manager 仍会执行已校验的官方 CLI 进行运行检查。已安装程序和历史回退沿用已有文件，若未来的包确实依赖被禁用的钩子，需要重新审阅兼容性再调整安装政策。[npm 官方配置说明](https://docs.npmjs.com/cli/v11/using-npm/config/#ignore-scripts)

**备份。** 新备份成功写入后，用钥匙串读回的密钥认证清单和每份文件，再允许清理。保留同一环境最近三份完整有效的备份，以及未完成事务仍引用的备份。损坏、钥匙串不可读或属于其他环境的备份会保留，也不会挤占三个有效恢复点。显式恢复先保护当前数据和所选的旧来源，成功后再清理；清理中断会在后续验证成功的备份操作中重试。

用 npm 11.21.3 安装仅含无害标记的测试包作对照：允许脚本时依次生成 preinstall、install 和 postinstall 标记，使用 Manager 的禁用参数后三个标记均未生成。对 `0.2.2-rc.5` 和 `0.2.3-alpha.3` 的独立安装进一步验证了依赖实际可用：使用官方 subprocess-local 通过普通管道和 PTY 运行 `/usr/bin/printf`，用 Koffi 调用系统 getpid，并用 protobufjs 完成字节编解码。两个版本均不需要安装钩子例外。

**更新失败与恢复。** 故障版本写入两个数据目录后快速退出。实测曾出现 helper 晚约 0.36 秒发布退出回执，导致自动恢复过早中止。修正后，在两个全新独立环境中分别完成首装、后台准备、更新、故障恢复、程序回退和显式数据恢复。两次均从检查点恢复了两个目录，重新启动原版本；随后从最旧检查点成功恢复，清理后均剩三份有效备份。专项测试还验证了身份核验失败时没有连接控制套接字，只有同一次启动的退出回执到达、写锁可取得时才继续。

**远端构建记录。** 首轮专项修订在 GitHub 的 Xcode 26.3、Swift 6.2.4 环境通过 87 项 XCTest 和 22 项 Swift Testing；runner 同时通过镜像和候选包清单校验。[首轮 Actions 运行](https://github.com/kiva-9/dsh-manager/actions/runs/46919217774)。最终提交对应的运行、可下载 DMG 和 SHA-256 记录在 [PR 交付说明](https://github.com/kiva-9/dsh-manager/pull/1)。
