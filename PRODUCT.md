# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

> 当前唯一交付目标是 macOS Apple Silicon 原生应用。`adaptive` 仅因产品记录 schema 没有 `macos` 枚举值，不表示计划支持其他平台。

## Stack

delegated: Swift 6 + SwiftUI/AppKit，Swift Package Manager 构建；不引入 Electron，不 Fork 或修改 DSH。用户明确授权技术架构、实现细节与界面布局由开发方自主决定。

## Users

主要用户是使用 DeepSeek Harness 的 macOS 开发者与 AI 工作流用户。他们熟悉 Agent、会话、模型和开发工具，但不希望为了安装、启动、停止、更新或排错而操作终端。

次要用户是需要同时维护多个隔离环境、关注任务安全与数据兼容性的高级用户。

## Product Purpose

DSH Manager 是一个本地 Web 运行环境控制台，让用户完全不需要终端即可完成 DSH 的安装、启动、停止、重启、更新、多实例管理、日志诊断与回滚。

成功标准是：用户能快速看清每个实例的真实状态，安全地执行高频操作，在更新或故障时知道发生了什么、影响是什么以及下一步该做什么。

## Positioning

DSH Manager 不复刻 DSH 聊天客户端，也不替代官方 Desktop。它通过原生 macOS 体验管理隔离的 Node/DSH 运行时、实例生命周期与更新事务，并把官方 npm 包作为唯一 DSH 安装来源。

与简单 Shell 命令执行器相比，它的差异点是：动态 Registry 渠道解析、精确版本身份、多版本共存、独立 DSH_HOME/DSH_AGENTS_HOME、任务保护、备份与可验证回滚。

## Operating Context

- 用户在菜单栏进行启动、停止、打开 Web UI、查看状态等高频操作。
- 用户在完整管理窗口中处理实例、版本、日志、维护和偏好设置等复杂任务。
- DSH Web 默认只监听 loopback，认证依赖进程启动 token 换取签名 Cookie。
- 官方 Desktop 使用保留的 `desktop` Profile 与独立 userData；Manager 必须与其隔离。
- 运行环境可能同时存在多个 DSH 版本、多个实例和多个 Node 运行时。
- 更新可能涉及 Session、Schedule、Workspace、附件、凭据或 Profile 的数据兼容性变化。

## Capabilities and Constraints

- 使用 Swift + SwiftUI，提供菜单栏界面和完整管理窗口。
- 自动检测、下载并管理隔离 Node.js，不污染系统全局 npm 环境。
- 运行时查询 npm Registry，动态解析 Alpha、Next、Latest 与历史精确版本；不得硬编码当前版本或渠道映射。
- 官方 npm 包 `@deepseek-ai/dsh` 是唯一 DSH 安装来源；不 Fork、不修改业务源码、不自行编译 DSH、不依赖额外服务器。
- 支持多版本共存、后台预安装、版本切换、历史清理与显式回滚。
- 每个实例拥有独立 DSH_HOME、DSH_AGENTS_HOME、Profile、端口、运行版本和启动参数。
- 可靠管理后台进程组、开机自启、异常恢复、健康检查、运行时长、CPU 与内存。
- 自动检查更新、后台下载和安装；不得擅自中断运行中的 Agent 任务。
- 提供接近独立桌面应用的 Web UI 窗口体验，并正确处理认证入口。
- 提供实时日志、安装进度、错误诊断、搜索与导出。
- Manager 自更新与 DSH 运行时更新必须分离。
- 必须在本机真实安装并运行 DSH，验证多实例、进程管理、版本切换、更新、异常恢复与回滚。
- 交付完整源码、测试、中英文 README、ARM64 `.app`、DMG 与 GitHub Actions 自动构建发行流程。

## Brand Commitments

- 产品名：DSH Manager。
- 遵循 macOS 原生设计语言，支持深色与浅色模式。
- 菜单栏负责高频快捷操作，管理窗口负责复杂操作。
- 精致、轻量、信息层级清晰；不做简陋的终端命令执行器。
- 不暗示 DeepSeek 官方背书，不未经授权使用完整官方 Logo 作为产品标识。

## Evidence on Hand

- 官方仓库：<https://github.com/deepseek-ai/deepseek-harness>
- 官方 npm 包：`@deepseek-ai/dsh`
- 已完成源码、npm 发布机制、CLI、Node、认证、Profile/DSH_HOME 审计：`docs/DSH-AUDIT.md`
- 当前没有既有 Manager 设计系统、截图、用户研究或品牌资产；不得虚构。
- 本机为 Apple M4、macOS 27.2.1、Swift 6.2，仅有 Command Line Tools/SDK，没有完整 Xcode。

## Product Principles

1. 安全优先：不误杀进程、不覆盖用户数据、不泄露凭据、不擅自中断任务。
2. 真实状态：健康、进度、版本与错误必须来自可验证证据，不伪造指标或成功状态。
3. 原生克制：使用平台熟悉控件与语义色，把动效预算用于状态反馈。
4. 可恢复：安装、更新、切换与恢复都有明确状态机和可保留的诊断。
5. 终端无关：所有主要任务都能在图形界面完成，技术细节按需展开。

## Accessibility & Inclusion

- 主要流程支持键盘操作与 VoiceOver。
- 状态不能只依靠颜色表达。
- 支持 Reduced Motion。
- 正文与关键控件满足 macOS 可读性和足够触达区域。
- 错误文案说明问题、影响与恢复动作。
