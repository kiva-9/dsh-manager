# DSH Manager 技术架构

- 文档日期：2026-12-02
- 产品基线：`PRODUCT.md`
- 官方行为基线：`docs/DSH-AUDIT.md`，其固定源码提交为 `841f76d3c51966375ebed9b25512ebce4ac02079`
- 状态：可实施架构基线；不代表实现、签名或真实运行验收已经完成
- 交付平台：macOS Apple Silicon（arm64），Swift 6.2、SwiftUI/AppKit、Swift Package Manager
- 构建环境：Command Line Tools + macOS SDK，不要求完整 Xcode 工程

## 1. 架构目标与边界

DSH Manager 是本地运行时控制平面，不是 DSH 聊天客户端，也不是官方 Desktop 的替代品。它负责解析官方 Registry、安装隔离 Node/DSH、管理实例与进程、保护任务、备份、更新、诊断和回滚；DSH 业务源码保持官方 npm 发布物原样。

### 1.1 必须成立的约束

1. **唯一安装来源**：DSH 只能来自官方 npm 包 `@deepseek-ai/dsh` 及其完整依赖树；不 Fork、不修改业务源码、不自行编译 DSH。
2. **动态事实**：npm dist-tag 映射、精确版本元数据、`engines`、依赖、平台可选依赖、tarball URL、SRI、升级指南和 Node 版本必须在运行时解析或从目标发布物读取。二进制、文档和测试夹具不得固化当前映射。
3. **精确身份**：已安装实例保存 `ResolvedRelease`，不保存可变 tag 作为安装身份。渠道指针变化只产生“有更新”，不改变当前实例。
4. **完整隔离**：每个实例拥有独立 `DSH_HOME`、`DSH_AGENTS_HOME`、Profile、端口策略和 generation；禁止使用保留的 `desktop` Profile。
5. **单写者**：同一实例的数据根、Profile 和 generation 切换由内核文件锁串行化；PID 文件只作诊断。
6. **可恢复**：安装、更新、切换和恢复均有持久化状态机、journal、备份和明确的 `RECOVERY_REQUIRED` 出口。
7. **任务安全**：默认不中断运行中任务；无法证明空闲时按忙碌处理。MVP 不自动更新运行中的实例。
8. **原生与低权限**：主进程为 SwiftUI/AppKit；DSH/Node 在独立 helper 进程中运行；不使用 root、LaunchDaemon、系统 Node、全局 npm 或用户 shell 初始化文件。
9. **真实状态**：健康必须由就绪日志和认证探测证明；端口开放、静态资源 200、进程存在或窗口打开都不等于健康。
10. **官方 Desktop 隔离**：不共享 Desktop 的 `userData`、Profile、Cookie、Keychain 项、更新 feed 或进程控制权。

### 1.2 非目标

- 不复刻 DSH Web UI，不在 Manager 内实现聊天、Agent 或模型逻辑。
- 不管理官方 Desktop 的 Host，不启动、重置或删除 `desktop` Profile。
- 不支持 Windows/Linux，不在 MVP 提供 x64/Universal 二进制。
- 不进入 Mac App Store，因此 MVP 不使用 App Sandbox；主进程仍按最小权限设计。
- 不提供自动降级；回滚始终是用户显式触发或失败恢复事务的一部分。
- Manager 自更新与 DSH 运行时更新完全分离；Manager 更新只替换 `DSHManager.app`，不得修改 DSH runtime、data generation、Profile 或凭据。

### 1.3 评审裁决与权威契约

本节是跨文档冲突时的权威裁决；`docs/RELIABILITY.md`、`docs/BUILD-RELEASE.md`、`docs/TEST-STRATEGY.md` 与 UI 文档必须遵循。

1. **信任边界**：MVP 没有 App Sandbox、独立用户或可验证的任意代码沙箱。npm lifecycle script、DSH 插件和原生 addon 与 Manager 属于同一 macOS 用户，环境变量隔离不是文件访问安全边界。安装与首次启动必须取得“执行第三方代码”的明确同意；实现只承诺秘密不注入、脚本清单披露、安装前后审计和最小权限，不承诺阻止同用户文件访问。
2. **任务保护**：官方没有第三方任务查询或准入 API。MVP 的任务状态始终为 `unknown`，不显示 busy 计数、不实现准入锁、不承诺确认竞态保护。运行中实例只能由用户显式停止后更新；自动后台安装最多推进到 `READY`，不切换 current、不停止进程。
3. **生命周期**：每实例 `DSHNodeHelper` 是独立 broker，Manager 退出或崩溃不停止 DSH。Helper 通过受认证的本地控制通道提供 detach/adopt；只有显式停止、DSH 自行退出或系统注销/重启才结束受管进程。
4. **打开 Web**：Manager 不内嵌 WebView、不管理 Cookie 或浏览器会话。健康证据通过后，仅通过 `NSWorkspace` 将 DSH 官方就绪 URL 交给系统默认浏览器；token 不进入普通日志、journal 或诊断包。
5. **锁**：Manager 持有全局单实例租约；每个规范化数据根（`DSH_HOME`、`DSH_AGENTS_HOME` 及重叠路径）和 Profile 使用稳定内核锁。锁键不包含 instance ID 或 generation，切换世代不改变锁身份。
6. **数据回滚**：运行时与数据分别使用不可变 generation；唯一 `current` 指针指向不可变 `ActivationRecord`，其中固定一个 runtime generation 和一个 data generation。更新在新 data generation 上启动和写入；失败只原子切回旧 ActivationRecord，绝不恢复覆盖旧数据，也绝不对非空目录做 rename 替换。
7. **安装语义**：npm 负责 alias、peer、optional、bundled dependency、bin link 和脚本顺序。Manager 只做 SRI/归档预检、隔离 `npm ci --ignore-scripts`、脚本审计和 `npm rebuild`，不自行实现 npm install。
8. **应用形态**：唯一形态是 `LSUIElement` Agent `.app`，包含菜单栏、管理窗口和 MVP `DSHNodeHelper`。本机与 CI 均使用同一 SwiftPM target 图和 bundle 组装清单。
9. **更新状态机**：以本文第 11.2 节为唯一顺序；`STAGING_INSTALL` 只执行一次，`READY` 后才进入显式安装，`STOPPING` 取代不存在的准入/quiesce 阶段。
10. **自启**：生产仅使用 `SMAppService.mainApp`，不提供 KeepAlive、LaunchAgent 或 watchdog。Manager 崩溃后由用户下次打开或登录时执行 reconciliation；DSH 由 broker 继续运行。
11. **健康**：ready 的必要条件是当前批次就绪日志加不跟随重定向的 `303 + Set-Cookie`。API/remote.mux 探测是增强证据，失败显示能力降级但不撤销核心 ready。
12. **停止宽限**：Manager 正常停止统一等待 10 秒；其中官方 DSH 内部最长 5 秒 disposal，其余用于后代退出和落盘。超时不自动 SIGKILL。
13. **发布哈希**：候选源 `.app` 的确定性清单 hash、重新签名后的最终 ZIP/DMG hash 和最终 attestation 分开记录；不得要求候选 hash 与最终发布字节相等。

## 2. 关键技术决策

| 领域 | 决策 | 原因 |
|---|---|---|
| 应用形态 | `LSUIElement` Agent 型 `.app` + `MenuBarExtra` + `WindowGroup`/`Settings` | 菜单栏承载高频操作，完整窗口承载维护任务 |
| 最低系统 | macOS 14.0，arm64 | 可使用 Observation、现代 SwiftUI 和 `SMAppService`，并匹配 Apple Silicon 交付 |
| 构建 | SwiftPM，无第三方 Swift 依赖；CArchive 仅封装系统 libarchive | CLT 可构建，供应链面小 |
| 并发 | 值模型 `Sendable`；服务为 actor；UI 为 `@MainActor` | Swift 6 数据竞争在编译期暴露 |
| 运行时 | 不可变 `RuntimeGeneration` + 不可变 `DataGeneration` + 单一原子 `current` ActivationRecord | 多版本共存、旁路安装、无覆盖回滚和冲突数据保留 |
| 进程 | 独立 `DSHNodeHelper` broker + 独立进程组 + 身份复核 + detach/adopt | 不按名称杀进程；Manager 退出/崩溃不终止 DSH |
| 事件 | 有界广播 `EventBus`，每个订阅者独立流 | UI、HealthProbe、LogStore 多消费者互不阻塞、互不抢事件 |
| 日志 | 分段 append-only JSONL + 有界内存索引 | 无数据库损坏单点，支持实时、搜索、导出和轮转 |
| 自启 | 生产仅使用 `SMAppService.mainApp` | 无需 root；不承诺 Manager 崩溃自动重启 |
| 更新 | 自动检查/后台安装至 `READY`；激活要求实例停止并显式确认 | 官方无第三方任务准入 API，unknown 不能当作空闲 |
| 备份 | 文件清单 + SHA-256 + 权限校验 + 凭据加密 | 保证可验证恢复；回滚优先使用 data generation，不覆盖旧数据 |
| Manager 自更新 | 独立 feed/版本/安装目录；只替换应用 Bundle | 与 DSH 更新分离，失败保留旧 app，不触碰实例数据 |

## 3. SwiftPM target 与依赖方向

`Package.swift` 使用 `swiftLanguageModes: [.v6]`，平台声明为 `.macOS(.v14)`，产品包括内部 library、`DSHManager`、`DSHNodeHelper` 和测试工具 `dsh-smoke` 三个 executable。MVP 不引入 Swift Package Manager 外部依赖；系统框架通过 `import` 使用。`dsh-smoke` 是独立测试 product，不进入 `.app`。

| Target | 类型 | 职责 | 依赖 |
|---|---|---|---|
| `DSHManagerCore` | library | 领域模型、服务端口、错误、策略、状态机归约器 | 无 |
| `DSHManagerStorage` | library | 原子写、内核锁、InstanceStore、BackupManager、LogStore、journal | Core |
| `DSHManagerRuntime` | library | Registry、Node、安装、进程、健康、更新协调 | Core、Storage、CArchive |
| `DSHManagerPlatform` | library | Keychain、SMAppService、UserNotifications、系统诊断 | Core |
| `DSHManagerUI` | library | SwiftUI 页面、ViewModels、AppKit/WebKit 适配 | Core |
| `DSHManagerApp` | executable | `@main`、组合根、菜单栏、窗口与生命周期 | Core、Storage、Runtime、Platform、UI |
| `DSHNodeHelper` | executable | 每实例 broker、启动指定 Node、进程组、认证控制通道、detach/adopt | Core、Storage 的文件锁 |
| `dsh-smoke` | executable | 非交互验收 harness、fixture 目录、故障注入与证据汇总 | Core、Storage、Runtime |
| `CArchive` | system library | 系统 libarchive 的 tarball 预检边界；不负责 npm 安装 | 系统 `libarchive` |
| `DSHManagerCoreTests` | test | 模型、 semver、状态机、策略、错误映射 | Core |
| `DSHManagerStorageTests` | test | 原子写、锁竞争、journal、备份、日志 | Storage |
| `DSHManagerRuntimeTests` | test | Registry fixture、SRI、安装、进程、健康、更新 | Runtime |
| `DSHManagerAppTests` | test | 组合根、菜单栏/窗口行为、端到端 macOS 集成 | App |

依赖规则：

- `Core` 不得依赖 SwiftUI、AppKit、URLSession 实现或具体存储路径。
- `UI` 只依赖 `Core` 中的协议和值模型，不直接依赖 `Runtime`/`Storage`。
- `Runtime` 可以依赖 `Storage` 的原子文件和 journal 端口，但不得依赖 UI。
- `Platform` 不依赖 Runtime，避免 Keychain/通知实现反向耦合安装和更新。
- `DSHNodeHelper` 使用 Core 的 IPC 类型和 Storage 的共享根租约。broker 的数据访问限于受管子进程、控制 socket、锁和回执。

## 4. 计划目录结构

```text
DSH Manager/
├── Package.swift
├── Sources/
│   ├── DSHManagerCore/
│   │   ├── Models/
│   │   ├── Ports/
│   │   ├── Policies/
│   │   ├── StateMachines/
│   │   ├── Events/
│   │   └── Errors/
│   ├── DSHManagerStorage/
│   │   ├── AtomicFileWriter.swift
│   │   ├── FileLock.swift
│   │   ├── InstanceStore.swift
│   │   ├── BackupManager.swift
│   │   ├── LogStore.swift
│   │   └── Journals/
│   ├── DSHManagerRuntime/
│   │   ├── Registry/
│   │   ├── Node/
│   │   ├── Installer/
│   │   ├── Process/
│   │   ├── Health/
│   │   └── Update/
│   ├── DSHManagerPlatform/
│   │   ├── Keychain/
│   │   ├── LaunchAtLogin/
│   │   ├── Notifications/
│   │   └── Diagnostics/
│   ├── DSHManagerUI/
│   │   ├── App/
│   │   ├── MenuBar/
│   │   ├── Views/
│   │   ├── ViewModels/
│   │   └── SystemBrowserOpener.swift
│   ├── DSHManagerApp/
│   │   ├── DSHManagerApp.swift
│   │   ├── CompositionRoot.swift
│   │   └── AppModel.swift
│   ├── DSHNodeHelper/
│   └── CArchive/
│       ├── module.modulemap
│       └── shim.h
├── Tests/
├── Resources/
│   ├── Info.plist
│   ├── Entitlements/
│   └── RuntimeManifest.schema.json
├── Scripts/
│   ├── assemble-app.sh
│   ├── run-tests.sh
│   └── verify-release.sh
└── docs/
```

最终 `.app` 布局：

```text
DSHManager.app/
├── Contents/MacOS/DSHManager
├── Contents/Helpers/DSHNodeHelper
├── Contents/Resources/
│   ├── RuntimeManifest.schema.json
│   ├── CHANGELOG
│   └── PrivacyInfo.xcprivacy
└── Contents/Info.plist
```

Node 与 DSH 不写入签名后的 `.app`。它们位于用户级 Application Support 下的版本化目录，由 Manager 动态下载、校验和安装。

## 5. Actor 与 async 并发模型

### 5.1 所有权划分

| 组件 | 隔离 | 拥有的权威状态 |
|---|---|---|
| `DSHManagerApp`、SwiftUI Views、ViewModels、`SystemBrowserOpener` | `@MainActor` | 窗口、菜单、UI 状态 |
| `InstanceStore` | actor | 实例配置、revision、当前 generation 缓存 |
| `ProcessSupervisor` | actor | 子进程句柄、进程组、退出状态、启动/停止串行化 |
| `HealthProbe` | actor | 探测任务、退避状态、最近健康报告 |
| `RegistryClient` | actor | URLSession、条件请求缓存、解析限流 |
| `NodeRuntimeManager` | actor | Node 解析、下载、安装和引用计数 |
| `DSHInstaller` | actor | 安装事务、暂存目录、脚本审计和 smoke |
| `BackupManager` | actor | 备份/恢复任务、清单和保留策略 |
| `UpdateCoordinator` | actor | 每个实例最多一个更新事务、journal 和恢复 |
| `LogStore` | actor | 日志文件句柄、分段、有界索引和导出 |
| `LiveNotificationCenter` | `@MainActor` | UserNotifications 授权和通知展示 |
| `FileLockRegistry` | actor | 进程内锁引用计数、文件描述符和锁顺序 |

所有跨 actor 传递的领域值必须 `Sendable`。`URL`、`Data`、`UUID`、`SemanticVersion` 等值类型可直接传递；文件描述符、`Process` 句柄和 URLSession task 不得随意跨 actor 共享。

### 5.2 并发规则

1. **UI 不阻塞**：View 和 ViewModel 只调用 async 协议；网络、文件复制、解包、进程等待和 Keychain 不进入主线程。
2. **阻塞 I/O 离 executor**：大文件复制、`fsync`、libarchive 和 POSIX 锁操作通过 `withCheckedThrowingContinuation` 交给专用串行队列；队列不持有可变领域状态。
3. **结构化并发**：并发下载、并行校验使用有界 `TaskGroup`；禁止无上限 `async let`。生命周期属于父任务的子任务必须可取消。
4. **受控 detached**：只允许子进程 stdout/stderr 读取循环等必须独立于调用方的任务使用 `Task.detached`，并通过 supervisor 持有的 token 显式取消。
5. **事件流有界且多播**：进程、日志、安装和更新事件统一发布到 `EventBus`。`EventBus` 为每个订阅者创建独立 `AsyncStream`，默认容量 256，慢消费者丢弃最旧事件并增加 `droppedCount`；生产者永不反压，订阅取消时移除消费者。UI、HealthProbe、LogStore 和多个窗口不得共享同一个单消费者流。
6. **取消合作式**：下载、校验和解包响应 `Task.cancelled`；已进入 `SWITCHING` 的更新不可直接取消，必须完成提交或回滚。
7. **防重入**：actor 方法可能重入。所有写操作使用 `expectedRevision` CAS；更新事务在 journal 中先占 lease，再执行副作用。
8. **锁顺序固定**：实例锁 → generation 锁 → backup/journal 锁。任何路径不得反序获取；同一进程内由 `FileLockRegistry` 处理重入和引用计数。
9. **可测试时钟**：超时、重试、健康观察和优雅停止注入 `Clock`/`SuspendingClock`，测试不依赖真实等待。
10. **禁止广泛 `@unchecked Sendable`**：仅在带锁的 FD/句柄封装中使用，并附不变量说明和竞争测试。

### 5.3 事件流与状态所有权

```text
DSHNodeHelper control/log channel
  → ProcessSupervisor（分流、脱敏、就绪行解析、退出信息）
      → EventBus<ProcessEvent>
          ├→ HealthProbe（就绪与认证证据）
          ├→ LogStore（持久化日志）
          ├→ UpdateCoordinator（进程/事务证据）
          └→ 每个 MainActor ViewModel 订阅者

Registry/Installer/UpdateCoordinator
  → EventBus<InstallEvent/UpdateEvent>
      → 每个独立订阅者
```

`EventBus` 只提供订阅后的实时事件，不承担权威状态；新订阅者先读取 snapshot，再接收事件。事件带单调序号，订阅者发现缺口必须重新读取 snapshot。

- `InstanceStore` 是配置和 revision 的权威，不伪造进程状态。
- `ProcessSupervisor` 是进程是否存活、退出码和信号的权威。
- `HealthProbe` 是健康/降级的权威。
- `UpdateCoordinator` 是事务阶段和恢复动作的权威。
- UI 只保存这些权威状态的可观察投影；应用重启后以存储、journal 和真实进程证据重建。

### 5.4 组合根

`CompositionRoot` 在主 actor 创建具体实现，并把协议注入 `AppModel`。测试可替换 Registry、Node、Installer、Supervisor、Store、Backup、Keychain 和 Clock。生产实现不得通过单例隐藏依赖；`FileManager.default`、`URLSession.shared` 和系统通知中心也只出现在组合根或平台适配层。

## 6. 领域模型

以下为接口级声明，不包含实现。所有模型均为值类型，并满足 `Sendable`、`Codable`；身份类型使用 `Hashable`。路径使用经过校验的 `AbsolutePath`/`RelativePath`，不接受任意 shell 字符串。

### 6.1 版本与发布身份

```swift
struct SemanticVersion: Sendable, Codable, Hashable, Comparable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: [PrereleaseIdentifier]
    let buildMetadata: [String]
}

enum SourceChannel: Sendable, Codable, Hashable {
    case npmDistTag(name: String)
    case exact(SemanticVersion)
}

struct ChannelDescriptor: Sendable, Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let resolvedVersion: SemanticVersion
    let resolvedAt: Date
}

struct RegistryCandidate: Sendable, Codable, Hashable {
    let packageName: String
    let channel: SourceChannel
    let version: SemanticVersion
    let registry: RegistryProvenance
    let engines: EngineRequirements
    let platform: PlatformRequirements
    let declaredFamilyVersion: SemanticVersion?
    let resolvedAt: Date
}

struct PreparedRelease: Sendable, Codable, Hashable {
    let candidate: RegistryCandidate
    let lockfile: LockfileDescriptor
    let familyVersion: SemanticVersion
    let optionalDependencySetHash: String
    let lifecycleScripts: [LifecycleScriptDescriptor]
    let upgradeGuideEntries: [UpgradeGuideEntry]
    let compatibility: CompatibilityReport
    let preparedAt: Date
}

struct ResolvedRelease: Sendable, Codable, Hashable {
    let prepared: PreparedRelease
    let installKey: InstallCacheKey
    let generationManifestHash: String
}
```

`RegistryProvenance` 保存 `packumentURL`、`tarballURL`、SHA-512 `integrity`、`shasum`、ETag、Last-Modified、抓取时间和允许的来源类型。`RegistryCandidate` 只包含 Registry 即可证明的数据，不包含升级指南。`PreparedRelease` 在精确 tarball 下载、解包预检和 lockfile 生成后创建，才包含 `upgradeGuideEntries` 与 `CompatibilityReport`。`LockfileDescriptor` 保存 lockfile 内容哈希、生成它的 Node/npm 身份、完整依赖清单摘要和平台可选依赖集合。`LifecycleScriptDescriptor` 保存包名、脚本名、入口文件、脚本内容哈希和审计决策。

**不变量**：

- `RegistryCandidate` 在解析时固定；`PreparedRelease` 在下载并读取目标 tarball 后固定；`ResolvedRelease` 在 generation 发布后不可变。tag 变化只产生新 candidate，不修改已安装 release。
- 安装身份为 `(packageName, exactVersion, lockfileHash, nodeVersion+ABI, os+arch, optionalSetHash, scriptSetHash)`。
- `latest`、`next`、`alpha` 等只是 Registry 返回的用户可见 tag 名称，不在代码中映射到固定版本，也不被解释为稳定性承诺。
- npm 渠道与 Desktop `stable`/`nightly` feed、Manager 自更新渠道使用不同类型，禁止相互转换。

### 6.2 Runtime generation

```swift
struct NodeRuntimeIdentity: Sendable, Codable, Hashable, Identifiable {
    let id: NodeRuntimeID
    let version: SemanticVersion
    let abi: String
    let os: String
    let arch: String
    let downloadURL: URL
    let sha256: String
    let signatureStatus: RuntimeSignatureStatus
    let directory: AbsolutePath
}

enum RuntimeGenerationState: Sendable, Codable {
    case staging
    case verified
    case active
    case retained
    case quarantined
}

struct RuntimeGeneration: Sendable, Codable, Hashable, Identifiable {
    let id: RuntimeGenerationID
    let instanceID: InstanceID
    let release: ResolvedRelease
    let node: NodeRuntimeIdentity
    let installKey: InstallCacheKey
    let directory: AbsolutePath
    let manifestHash: String
    let state: RuntimeGenerationState
    let createdAt: Date
}
```

Generation 目录在发布后不可变。Node 可在实例间共享，但 generation 固定引用具体 Node 身份；清理 Node 时必须保护所有 active/retained generation 的引用。

```swift
struct DataGeneration: Sendable, Codable, Hashable, Identifiable {
    let id: DataGenerationID
    let instanceID: InstanceID
    let parentID: DataGenerationID?
    let directory: AbsolutePath
    let dshHome: AbsolutePath
    let agentsHome: AbsolutePath
    let manifestHash: String
    let state: DataGenerationState
    let createdAt: Date
}

struct ActivationRecord: Sendable, Codable, Hashable, Identifiable {
    let id: ActivationID
    let instanceID: InstanceID
    let runtimeGenerationID: RuntimeGenerationID
    let dataGenerationID: DataGenerationID
    let manifestHash: String
    let createdAt: Date
    let activatedAt: Date?
}

enum DataGenerationState: Sendable, Codable {
    case preparing
    case verified
    case active
    case retained
    case quarantined
}
```

`DataGeneration` 包含一次激活所使用的完整 `dsh-home` 与 `agents-home` 快照。更新时从旧 data generation 做 APFS clone 或校验后的 COW 复制，新 DSH 只写入新目录；旧 data generation 保持不变。`ActivationRecord` 是不可变组合，实例唯一 `current` 符号链接指向它，因此 runtime 与 data 的切换只有一个原子操作。进程记录必须保存 concrete `DataGenerationID` 和绝对路径，启动后不得通过符号链接重定向到另一世代。

### 6.3 实例与进程

```swift
struct Instance: Sendable, Codable, Hashable, Identifiable {
    let id: InstanceID
    let displayName: String
    let profileName: String
    let dshHome: AbsolutePath
    let agentsHome: AbsolutePath
    let portPolicy: PortPolicy
    let launchArguments: [AllowedLaunchArgument]
    let autoStart: Bool
    let desiredChannel: SourceChannel
    let currentActivationID: ActivationID?
    let previousActivationID: ActivationID?
    let sharedRoots: [SharedRootWarning]
    let revision: Int
    let createdAt: Date
    let updatedAt: Date
}

enum PortPolicy: Sendable, Codable, Hashable {
    case automatic
    case fixed(port: UInt16)
}

enum AllowedLaunchArgument: Sendable, Codable, Hashable {
    case trustedHost(loopbackLiteral: String)
}

enum ProcessLiveness: Sendable, Codable, Hashable {
    case stopped(StoppedReason?)
    case starting
    case running
    case stopping(StopRequest)
    case exited(ProcessExit)
    case unknown
}

enum HealthState: Sendable, Codable, Hashable {
    case unknown
    case checking(StartupPhase)
    case ready(HealthSnapshot)
    case degraded(DegradationReason)
}

enum TaskState: Sendable, Codable, Hashable {
    case unknown(TaskEvidence)
}

struct InstanceStateProjection: Sendable, Codable, Hashable {
    let instanceID: InstanceID
    let process: ProcessLiveness
    let health: HealthState
    let task: TaskState
    let update: UpdatePhase
    let evidence: EvidenceFreshness
    let storage: StorageUsage?
    let observedAt: Date
}

enum DisplayState: Sendable, Codable, Hashable {
    case stopped
    case starting
    case ready
    case busy(TaskEvidence)
    case degraded(DegradationReason)
    case updating(UpdatePhase)
    case recovering(RecoveryReason)
    case failed(ProcessFailure)
    case unconfirmed(String)
}

struct ProcessHandle: Sendable, Hashable {
    let instanceID: InstanceID
    let launchID: LaunchID
    let activationID: ActivationID
    let runtimeGenerationID: RuntimeGenerationID
    let dataGenerationID: DataGenerationID
    let pid: Int32
    let processGroupID: Int32
    let processStartTime: UInt64
    let executableIdentity: String
    let startedAt: Date
}

struct ProcessMetrics: Sendable, Codable, Hashable {
    let instanceID: InstanceID
    let sampledAt: Date
    let uptime: Duration
    let cpuUsage: Double
    let residentMemoryBytes: Int64
    let threadCount: Int
}
```

`StartupPhase` 包括 `.spawning`、`.loading`、`.awaitingReadyURL`、`.authenticating`、`.observing`。`ProcessFailure` 保存原始退出码、信号、停止原因、最近 startup diagnostic 的脱敏路径和是否属于预期停止。MVP 的 `TaskState` 只有 `.unknown`，`TaskEvidence` 保存 `source=.unsupported`、`observedAt`、`expiresAt=nil`、`coverage=.none` 和稳定原因码；不得显示为零任务。未来的 `idle`/`busy` 只有取得完整、新鲜证据后才能加入。`ProcessMetrics` 由 Supervisor 周期性采样；采样失败时显示未知，不伪造零值。

`DisplayState` 是唯一 UI 投影，优先级固定为：`recovering` → `updating` → `failed`（真实退出/启动失败）→ `stopping` → `starting` → `degraded` → `ready + busy` → `ready` → `stopped` → `unconfirmed`。`ready + task unknown` 仍显示“就绪 · 任务状态未确认”，不能显示忙碌计数，也不能据此自动更新。API 探测失败只把 `HealthSnapshot.apiCapability` 标为 `.unavailable`，不把核心 ready 改成 failed。

### 6.4 更新、备份与日志

```swift
enum UpdatePhase: Sendable, Codable {
    case idle
    case checking
    case updateAvailable(RegistryCandidate)
    case downloading(RegistryCandidate)
    case verifying(RegistryCandidate)
    case stagingInstall(PreparedRelease)
    case ready(ResolvedRelease)
    case preflight(ResolvedRelease)
    case deferred(DeferReason)
    case stopping(StopRequest)
    case backingUp(BackupID)
    case preparingData(old: DataGenerationID, new: DataGenerationID)
    case smokeTesting(ActivationID)
    case switching(old: ActivationID?, new: ActivationID)
    case restarting(ActivationID)
    case healthObserving(ActivationID)
    case committed(ActivationID, CommitKind)
    case rollingBack(RollbackPlan)
    case retryableError(UpdateError)
    case recoveryRequired(RecoveryReason)
}

enum CommitKind: Sendable, Codable {
    case updated
    case restoredPrevious
}

struct UpdateTransaction: Sendable, Codable, Hashable, Identifiable {
    let id: UpdateTransactionID
    let instanceID: InstanceID
    let fromActivationID: ActivationID?
    let target: PreparedRelease
    let targetGenerationID: RuntimeGenerationID?
    let targetDataGenerationID: DataGenerationID?
    let targetActivationID: ActivationID?
    let phase: UpdatePhase
    let backupID: BackupID?
    let journalPath: AbsolutePath
    let progress: TransactionProgress
    let confirmation: InstallConfirmation?
    let createdAt: Date
    let updatedAt: Date
    let completedAt: Date?
}

enum BackupKind: Sendable, Codable {
    case manual
    case preUpdate(UpdateTransactionID)
    case preRestore
}

struct Backup: Sendable, Codable, Hashable, Identifiable {
    let id: BackupID
    let instanceID: InstanceID
    let kind: BackupKind
    let sourceGenerationID: RuntimeGenerationID?
    let scope: [BackupScope]
    let manifestPath: AbsolutePath
    let manifestHash: String
    let totalBytes: Int64
    let credentialsEncrypted: Bool
    let state: BackupState
    let createdAt: Date
    let expiresAt: Date?
}

struct LogEvent: Sendable, Codable, Hashable, Identifiable {
    let id: LogEventID
    let timestamp: Date
    let instanceID: InstanceID?
    let generationID: RuntimeGenerationID?
    let transactionID: UpdateTransactionID?
    let source: LogSource
    let level: LogLevel
    let message: String
    let metadata: [String: String]
    let redactionVersion: Int
}
```

`BackupScope` 明确区分 `dshHome`、`agentsHome`、`profile`、`sessions`、`storages`、`attachments`、`credentials`、`environment` 和 `managerMetadata`。`BackupState` 为 `.creating`、`.verifying`、`.complete`、`.failed`、`.restoring`。`LogSource` 覆盖 `.manager`、`.stdout`、`.stderr`、`.installer`、`.health`、`.update`、`.backup`、`.system`。

### 6.5 辅助值类型

- `HealthReport`：`readyURL`、HTTP 状态、Cookie 是否存在、API 探测结果、延迟、探测时间和失败原因；不包含 token/Cookie 值。
- `InstallProgress`：阶段、已处理/总字节数、当前包、是否可取消；未知总量时不得伪造百分比。
- `UpdateEvent`：事务 ID、阶段、进度、用户可读状态和诊断引用。
- `RecoveryAction`：`.retry`、`.openWeb`、`.repairPermissions`、`.installNode`、`.restoreBackup`、`.exportDiagnostics`、`.contactSupportWithDiagnostics`。
- `DiagnosticContext`：操作名、实例/事务 ID、脱敏路径、错误类别和底层错误的安全描述。

## 7. 服务协议与职责

协议位于 `DSHManagerCore/Ports`，具体 actor 位于 Runtime/Storage/Platform。接口只暴露领域类型和 async 调用，不把 `Process`、FD、URLSession 或 WebKit 对象泄漏给 UI。

### 7.1 `RegistryClient`

职责：动态获取官方 npm packument/dist-tags，执行条件请求和短 TTL 缓存，把用户选择解析为不可变的 `RegistryCandidate`；不执行 lifecycle script，不信任镜像覆盖官方 SRI，也不在此时伪造尚未读取的升级指南。

```swift
protocol RegistryClient: Sendable {
    func availableChannels(packageName: String, forceRefresh: Bool) async throws -> [ChannelDescriptor]
    func resolve(_ channel: SourceChannel, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate
    func refreshMetadata(for version: SemanticVersion, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate
    func invalidateMetadataCache() async
}
```

实现要求：仅允许 HTTPS 官方 Registry 和用户显式确认的镜像；镜像必须与官方 SRI 比对。dist-tag 使用短 TTL 或 `no-cache`，packument 使用 ETag/Last-Modified。缺失 `dist.integrity`、`engines.node` 或精确版本元数据时 fail-closed。

### 7.2 `NodeRuntimeManager`

职责：从官方 Node 发布索引动态选择满足 `engines.node` 的精确 Node 版本，下载并校验，安装到版本化目录，维护 ABI/平台身份和引用保护；不使用系统 Node 或全局 npm。

```swift
protocol NodeRuntimeManager: Sendable {
    func selectNode(for requirements: EngineRequirements, policy: NodeSelectionPolicy) async throws -> NodeRelease
    func ensureInstalled(_ release: NodeRelease) async throws -> NodeRuntimeIdentity
    func installedRuntimes() async throws -> [NodeRuntimeIdentity]
    func prune(protectedRuntimeIDs: Set<NodeRuntimeID>) async throws -> PruneReport
}
```

`NodeRelease` 必须包含精确版本、官方下载 URL、SHA-256、LTS 信息和解析时间。选择策略是可注入策略（例如优先满足范围的最新 LTS），不是当前版本常量。启动前再次用目标 DSH 的 `engines.node` 校验。

### 7.3 `DSHInstaller`

职责：在临时 prefix/cache/config 中生成完整 lockfile，校验 family、平台和脚本清单，使用 npm 完成真实安装语义，审计并执行必要 lifecycle script，运行 version/help/Web/原生 smoke，最后发布不可变 generation。

```swift
protocol DSHInstaller: Sendable {
    func prepare(candidate: RegistryCandidate,
                 node: NodeRuntimeIdentity,
                 progress: @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease
    func stage(prepared: PreparedRelease,
               node: NodeRuntimeIdentity,
               progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall
    func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration
    func smokeTest(_ generation: RuntimeGeneration,
                   dataGeneration: DataGeneration) async throws -> SmokeReport
    func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async
}
```

`StagedInstall` 包含最终 `ResolvedRelease`、lockfile、脚本审计、暂存目录和缓存键。安装必须使用 npm 的 `ci`/`rebuild` 语义，Manager 不自行展开依赖树或拼接 bin link。任何 SRI、family、路径、平台、脚本审计或签名清单失败都不得发布。

### 7.4 `ProcessSupervisor`

职责：启动/停止/重启受管进程，创建独立进程组，读取输出，记录退出码和信号，验证进程身份，并把就绪 URL/token 仅通过内存事件交给 HealthProbe 与系统浏览器交接层。

```swift
protocol ProcessSupervisor: Sendable {
    func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle
    func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit
    func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle
    func adopt(instanceID: InstanceID) async throws -> ProcessHandle?
    func detach(instanceID: InstanceID) async
    func handle(for instanceID: InstanceID) async -> ProcessHandle?
    func metrics(for instanceID: InstanceID) async -> ProcessMetrics?
}

启动必须通过 `DSHNodeHelper` broker，使用精确 Node/DSH 路径、concrete data generation 路径和净化环境。`detach` 只断开 Manager 控制连接，不停止 broker 或 DSH；`adopt` 必须验证 bootId、PID/PGID/startTime、可执行 CDHash、控制 socket 权限和 Keychain HMAC 挑战。停止先 SIGTERM 进程组，等待 10 秒 Manager 宽限（官方内部 disposal 最长 5 秒），超时默认不自动升级；禁止 `pkill`、按名称批量 kill 或仅凭 PID kill。

### 7.5 `HealthProbe`

职责：把“进程存活 + 权威就绪日志 + 不跟随重定向的 token 换 Cookie 探测”组合为健康报告；可选验证最短生命周期 API 连接；管理重试、退避和 degraded 状态。

```swift
protocol HealthProbe: Sendable {
    func probe(handle: ProcessHandle, readyURL: URL?, startupToken: String?) async -> HealthReport
    func observe(handle: ProcessHandle, readyURL: URL, startupToken: String, timeout: Duration) async throws -> HealthReport
    func cancelObservation(instanceID: InstanceID) async
}
```

禁止使用虚构 `/health`。ready 的必要条件只有当前批次就绪日志和 `303 + Set-Cookie`；API/remote.mux 是可选增强证据，结果写入 `HealthSnapshot.apiCapability`，失败不撤销核心 ready。单次失败保持 starting/degraded 并重试；进程仍存活时连续认证失败只能进入 degraded，不得进入 failed。只有真实退出或明确启动失败才能进入 failed。token 和 Cookie 值不得进入 `HealthReport`、日志或诊断；adopt 后从 Keychain 读取当前 launch token。

### 7.6 `InstanceStore`

职责：实例 CRUD、schema 迁移、revision CAS、原子持久化、当前/上一代 generation 缓存、损坏文件隔离和恢复。

```swift
protocol InstanceStore: Sendable {
    func snapshot() async throws -> [Instance]
    func instance(id: InstanceID) async throws -> Instance?
    func create(_ draft: InstanceDraft) async throws -> Instance
    func apply(_ patch: InstancePatch, expectedRevision: Int) async throws -> Instance
    func activate(_ activationID: ActivationID,
                  previousActivationID: ActivationID?,
                  instanceID: InstanceID,
                  expectedRevision: Int) async throws -> Instance
    func generations(instanceID: InstanceID) async throws -> [GenerationRecord]
    func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws
    func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport
}

`GenerationRecord` 统一描述 runtime/data/activation 的角色、创建/激活时间、保护状态、引用进程和关联备份。`InstanceDeletionPolicy` 只允许 `.tombstoneRetainData` 或 `.exportBackupThenTombstone`；MVP 不提供物理 purge。删除前必须确认实例已停止、无活动事务、无共享根锁和运行进程引用；删除后保留数据并可从维护历史查看。Store 不拥有进程状态；重启后必须由 Supervisor/HealthProbe 重建。schema 迁移前自动备份，迁移失败保留原文件并进入可诊断状态，不得静默覆盖。

### 7.7 `BackupManager`

职责：在写入者停止或获得锁后创建一致备份，生成清单和哈希，验证恢复可读性，加密敏感文件，执行显式恢复并报告权限/兼容性结果。

```swift
protocol BackupManager: Sendable {
    func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup
    func list(instanceID: InstanceID?) async throws -> [Backup]
    func verify(_ backupID: BackupID) async throws -> BackupManifest
    func restore(_ backupID: BackupID, options: RestoreOptions) async throws -> RestoreReport
    func delete(_ backupID: BackupID) async throws
    func prune(policy: BackupRetentionPolicy, protectedIDs: Set<BackupID>) async throws -> PruneReport
}
```

备份目录 `0700`、文件 `0600`。`.credentials.yaml` 和 `.env` 默认不进入明文清单；MVP 必须加密或要求用户显式确认风险。恢复前再次校验 manifest、哈希、权限和目标版本可读性。

### 7.8 `UpdateCoordinator`

职责：唯一的 DSH 更新事务所有者；完成动态检查、后台暂存、前置检查、备份、smoke、原子切换、重启、健康观察、提交、回滚和崩溃恢复。

```swift
protocol UpdateCoordinator: Sendable {
    func check(instanceID: InstanceID, channel: SourceChannel, forceRefresh: Bool) async throws -> UpdateAvailability
    func prepare(instanceID: InstanceID, target: RegistryCandidate) async throws -> UpdateTransaction
    func install(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async throws -> UpdateTransaction
    func cancel(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction
    func rollback(_ transactionID: UpdateTransactionID, mode: RollbackMode) async throws -> UpdateTransaction
    func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async throws -> UpdateTransaction
    func history(instanceID: InstanceID?) async throws -> [UpdateTransaction]
    func recoverInterruptedTransactions() async throws -> [RecoveryReport]
}

`InstallConfirmation` 必须记录用户是否确认停止实例、是否理解任务状态未知、是否理解数据迁移和回滚边界。没有确认时，运行中实例只能进入 `deferred(.taskStateUnknown)`，不能自动停止或切换。自动后台安装只调用 `prepare` 并停在 `READY`。

### 7.9 `LogStore`

职责：接收已脱敏事件，追加到分段 JSONL，维护有界内存索引，支持实时订阅、搜索、导出、轮转和诊断包；不接收原始 token/Cookie。

```swift
protocol LogStore: Sendable {
    func append(_ event: LogEvent) async
    func search(_ query: LogSearchQuery) async throws -> [LogEvent]
    func export(instanceID: InstanceID?, range: DateInterval?) async throws -> URL
    func rotateIfNeeded() async throws
}
```

实时日志由 `EventBus` 的独立订阅流提供；`LogStore` 负责持久化和查询，不再暴露单消费者 `AsyncStream`。
```

日志写入使用 `O_APPEND`，单事件编码后一次写入；轮转在段边界进行。默认日志和诊断导出执行结构化脱敏，秘密值不得先落盘再删除。

### 7.10 `NotificationCenter`

职责：请求 UserNotifications 授权，发送更新可用、安装完成、失败和需要恢复的通知；通知正文不包含路径秘密、token 或凭据。

```swift
@MainActor
protocol NotificationCenter: AnyObject {
    func requestAuthorization() async throws -> Bool
    func notify(_ notification: ManagerNotification) async
    func removeDeliveredNotifications(instanceID: InstanceID?) async
}
```

此处 `NotificationCenter` 是 Manager 领域端口，不是 `Foundation.NotificationCenter`。具体实现为 `LiveNotificationCenter`，仅存在于 Platform target。

### 7.11 `WebURLOpening`

职责：健康证据通过后，调用 macOS 系统默认浏览器打开 DSH 官方就绪 URL。Manager 不内嵌 WebView，不管理 Cookie、导航历史、下载、OAuth callback 或浏览器窗口。

```swift
@MainActor
protocol WebURLOpening: AnyObject {
    func open(_ url: URL) async throws
}
```

生产实现为 `SystemBrowserOpener`，只接受 HTTP(S) loopback ready URL，并通过 `NSWorkspace.shared.open` 交接。token 只随 URL 交给系统浏览器，不进入普通日志、诊断包、剪贴板或标题。

### 7.12 支撑端口

```swift
protocol FileLocking: Sendable {
    func acquire(_ descriptor: LockDescriptor, mode: LockMode) async throws -> FileLease
    func release(_ lease: FileLease) async
}

protocol AtomicFileWriting: Sendable {
    func writeAtomically<T: Encodable>(_ value: T, to url: URL, permissions: FilePermissions) async throws
    func replaceSymlink(_ target: RelativePath, at url: URL) async throws
}

protocol KeychainStoring: Sendable {
    func read(_ descriptor: KeychainDescriptor) async throws -> Data?
    func write(_ data: Data, for descriptor: KeychainDescriptor) async throws
    func delete(_ descriptor: KeychainDescriptor) async throws
}

protocol LaunchAtLoginManaging: Sendable {
    func currentStatus() async -> LaunchAtLoginStatus
    func register() async throws -> LaunchAtLoginStatus
    func unregister() async throws
}

protocol TaskActivityProbe: Sendable {
    func evidence(for instanceID: InstanceID) async -> TaskEvidence
}
```

MVP 唯一实现是 `UnsupportedTaskActivityProbe`，始终返回 `source=.unsupported`、`coverage=.none` 的 `.unknown`。不得用日志关键词、Session 文件安静或“窗口已打开”推断空闲，不实现 busy 计数或任务准入锁。后续官方提供受支持 API 时，可新增实现并扩展 `TaskState`，但必须保持更新状态机不变。

## 8. 文件布局、原子写与内核锁

### 8.1 用户级数据根

默认根目录为 `~/Library/Application Support/DSHManager/`。所有 Manager 创建的目录默认 `0700`，普通文件 `0600`，可执行文件 `0700` 或 `0755`。

```text
DSHManager/
├── manager.json
├── locks/
│   ├── manager.lock                         # 全局单实例租约，稳定 inode
│   ├── globals.lock                         # 全局元数据/发布/缓存写锁
│   ├── roots/<canonical-root-hash>.lock     # DSH_HOME / AGENTS_HOME 及重叠根
│   └── profiles/<root-and-profile-hash>.lock
├── instances/
│   └── <instance-id>/
│       ├── instance.json
│       ├── locks/instance.lock              # 实例操作锁，不含 generation
│       ├── current -> ../../activations/<activation-id>
│       ├── previous -> ../../activations/<activation-id>
│       ├── control/<launch-id>.sock         # Helper 认证控制通道，0700
│       ├── process/<launch-id>.json
│       ├── updates/<transaction-id>/{journal.json,events.jsonl}
│       ├── diagnostics/
│       └── tombstones/<deletion-id>.json    # 删除记录；数据默认保留
├── activations/
│   └── <activation-id>/
│       ├── manifest.json                    # 固定 runtimeGenerationID + dataGenerationID
│       ├── runtime -> ../../generations/<generation-id>
│       └── data -> ../../data-generations/<data-generation-id>
├── generations/
│   └── <generation-id>/
│       ├── manifest.json
│       ├── prefix/
│       ├── lockfile.json
│       ├── install-receipt.json
│       └── native-code-signatures.json
├── data-generations/
│   └── <data-generation-id>/
│       ├── manifest.json
│       ├── dsh-home/
│       └── agents-home/
├── runtimes/node/<version>-<abi>-macos-arm64/
├── downloads/<sha512-or-sha256>/
├── staging/<transaction-id>/
├── backups/<backup-id>/{manifest.json,files/,encrypted/}
├── logs/{manager/,<instance-id>/,web-data/<instance-id>/}
├── quarantine/
└── tmp/
```

MVP 创建实例时只创建 Manager 自有独立根，不默认复用 `~/.dsh` 或 `~/.agents`。导入/共享已有根作为高级能力后续开放，且必须展示共享范围、冲突风险和显式确认。磁盘布局以本节为唯一权威；其他文档只引用路径，不另建布局。

### 8.2 原子写

所有 JSON、manifest、journal 和配置更新遵循同一算法：

1. 在目标目录内创建唯一临时文件，使用 `O_CREAT|O_EXCL|O_CLOEXEC`，权限直接设为 `0600`。
2. 写入完整编码，调用 `fsync`/`F_FULLFSYNC`，关闭句柄。
3. 重新读取临时文件并验证 Codable 解码和必要哈希。
4. 使用同文件系统 `rename` 原子替换目标；不使用“先删目标再写”的方式。
5. 尽力同步父目录，记录原子写审计事件。
6. 失败时删除临时文件，保留原目标；不把部分文件视为有效状态。

`current` 的切换在实例目录内创建指向新 `activations/<activation-id>` 的临时符号链接，然后 `rename` 覆盖 `current`。一次 rename 同时固定新 runtime generation 与 data generation；不存在两个指针的中间状态。旧 activation、runtime generation 和 data generation 均不删除，`previous` 和 journal 保存旧身份。切换后先验证 symlink 和 activation manifest，再更新 `instance.json` 缓存；崩溃时以 journal + symlink + activation manifest 三方 reconciliation 恢复。禁止用 rename 替换非空数据目录。

### 8.3 内核文件锁

- Manager 启动时获取稳定 `locks/manager.lock` 排他租约并持有至退出；第二个 Manager 只提示已有实例运行并尝试激活其窗口，然后退出，不写全局状态。
- 每个规范化数据根单独建锁：`DSH_HOME`、`DSH_AGENTS_HOME` 以及二者祖先/后代重叠路径都映射到 `locks/roots/<canonical-root-hash>.lock`。多个根按 canonical 路径排序后获取，避免死锁。锁键不包含 instance ID、Profile 或 generation。
- Profile 锁键为规范化数据根集合加规范 Profile 名，存于 `locks/profiles/<hash>.lock`。保留 `desktop` 的拒绝判断大小写不敏感，但锁身份使用规范字符串。
- 每个实例另有稳定 `instances/<id>/locks/instance.lock`，保护实例元数据和操作序列；它不能替代共享根锁。
- canonicalization 使用 `realpath` 解析已存在祖先、`standardizedFileURL`、消除 `..`，并在动态检测卷宗大小写行为后统一大小写；不依赖用户原始字符串。路径不存在时 CanonicalPath 记录最近存在祖先，创建后重新校验。
- 锁文件 inode 永不被删除或替换。文件内容只写 PID、进程启动时间、boot ID 和可执行身份，用于诊断，不用于证明锁归属。
- FD 设置 `FD_CLOEXEC`，防止 helper/DSH 继承锁导致父进程退出后锁不释放。`FileLockRegistry` 在进程内维护锁描述符、所有者和引用计数。
- broker 在启动 Node 前取得实例配置根与当前 data generation 根的排他租约，并以共享模式锁定祖先目录。互不重叠的实例可以并行运行。Manager 退出或 detach 后 broker 继续持锁，broker 退出时内核释放锁。备份和恢复使用同一锁目录。
- 锁竞争返回 `.lockContention`，UI 显示“另一个 Manager、实例或恢复操作正在修改此数据根”，不自动删除锁文件。

### 8.4 Journal 与崩溃恢复

每个更新事务在副作用前写 journal，至少记录：事务 ID、实例 ID、旧/新 generation、备份 ID、当前阶段、指针操作意图、确认记录和时间戳。阶段变更使用原子写并同步。

应用启动时 `UpdateCoordinator.recoverInterruptedTransactions()`：

- `READY` 之前：保留暂存物，标记可重试，不触碰 current。
- `PREFLIGHT`/`STOPPING`/`BACKING_UP`/`PREPARING_DATA`/`SMOKE_TESTING`：current 必须仍为旧 activation；旧进程已停止时按 journal 安全重启旧 activation。
- `SWITCHING`：比较 journal、`current`、`previous`、activation manifest 与进程证据；rename 结果不明时进入 `RECOVERY_REQUIRED`，不得猜测。
- `RESTARTING`/`HEALTH_OBSERVING`：先 adopt/确认真实进程身份和健康，再决定提交或原子切回旧 activation；新 data generation 永远保留。
- 任何无法证明结果的状态：进入 `RECOVERY_REQUIRED`，保留所有 runtime/data generation、activation、备份和日志，禁止自动清理。

### 8.5 npm 安装边界与内容校验

- DSH 依赖解析、并发下载、平台裁剪、缓存和解包全部由官方 npm 执行；Manager 不实现第二套 npm 安装机制。
- Manager 在隔离 prefix/cache/config 中运行官方 npm，并校验 lockfile 的 SRI、family、Node/平台与脚本清单。
- libarchive 仅用于 Node 官方发行包和少量明确需要的归档预检，不参与 DSH npm 安装树生成。
- 真实 DSH 安装树由 npm 生成。Manager 验证 npm 输出的路径、文件清单、bin link、可执行位和原生签名，不覆盖暂存目录外路径。
- 缓存命中仍重新验证 lockfile、family、平台、Node ABI 和脚本策略，不得仅凭版本号命中。

## 9. Registry、Node 与安装流水线

### 9.1 动态渠道解析

1. UI 传入 `SourceChannel`（tag 名称或精确 semver），Manager 请求官方 packument/dist-tags。
2. tag 必须当场解析为精确版本，并展示完整 semver、prerelease 标识、Node 要求和 SRI；升级指南摘要只有在精确 tarball 下载并读取后才可展示，`CHECKING`/`UPDATE_AVAILABLE` 不得伪造指南内容。
3. 用户确认后，candidate 固定；后续下载、lockfile、安装、缓存和回滚均使用该精确版本。
4. tag 后续移动只触发新的 `UPDATE_AVAILABLE`，不修改当前 generation。
5. 跨 prerelease/稳定线、跨主版本或兼容性未知时，要求显式确认并强制备份。
6. 禁止自动降级；渠道切换不得静默安装更低版本。

Registry 缓存使用 ETag/Last-Modified 条件请求。dist-tag 缓存短 TTL 或 `no-cache`；安装身份一旦解析即不因缓存刷新变化。所有 Registry 错误保留旧实例并显示上次成功检查时间。

### 9.2 Node 动态解析

- 从官方 Node 发布索引读取候选版本和校验和，按目标 DSH 的 `engines.node` 做 semver 匹配。
- 选择策略注入为 `NodeSelectionPolicy`，例如“满足范围的最新 LTS”；策略不能包含当前固定版本。
- 每个 Node 记录精确版本、ABI、macOS/arm64、下载 URL、SHA-256 和签名状态。
- 启动前再次校验 Node 范围；不满足则阻止启动并提供安装/切换入口。
- 不读取系统 `node`、`npm`、用户 `.npmrc` 或 shell 包管理器状态。

动态下载的 Node 不能在构建时由 Developer ID 签名。MVP 从 Node 官方发布索引取得精确版本、HTTPS URL 与 SHA-256，校验后记录真实 `signatureStatus=.httpsAndSha256Only`，不对未验证的发布签名声称“已验证”。随后对本地副本施加最小化 ad-hoc Hardened Runtime 签名和 Node 专用 entitlements，并记录“未公证”状态；UI 和安装报告必须显示该风险接受。发布门禁必须实测 Gatekeeper/原生 addon 加载。若该路径在目标 macOS 不可接受，后续改为 Manager 签名 feed 分发预签名 runtime bundle。

### 9.3 隔离安装

`DSHInstaller.prepare/stage` 的顺序：

1. 在 `staging/<tx>/` 创建临时 prefix、cache、config、tmp 和 home；使用固定 Node 自带的 npm CLI。
2. 以精确包 spec 运行 `npm install --package-lock-only --ignore-scripts`，生成完整 lockfile。npm 负责 alias、peer、optional、bundled dependency、平台裁剪、缓存和解析；Manager 不重新实现这些功能。
3. 校验 lockfile 中每个 `@deepseek-ai/dsh` / `@deepseek-ai/dsh-*` 的版本精确等于顶层版本，并校验 `os/cpu`、tarball URL、每个 SRI 和 `hasInstallScript` 清单。
4. 在隔离 prefix 中运行官方 `npm ci --ignore-scripts`，由 npm 完成下载、缓存命中、解包、bin link、peer、optional 和 bundled dependency 布局。
5. 验证 npm 生成树的项目依赖范围、DSH 精确版本、CLI/bin link、必需包与符号链接边界。
6. 审计已安装包 `package.json` 中的 preinstall/install/postinstall 脚本，与 lockfile 清单和脚本内容哈希对比；出现未披露脚本即失败。
7. 用户已同意精确脚本集合后，运行 `npm rebuild --foreground-scripts`，由 npm 按依赖顺序执行脚本。脚本超时、非零退出或产生未审计 Mach-O 即使安装失败。
8. 再次枚举 prefix 中所有 Mach-O、dylib、`.node`、`spawn-helper`、`rg` 和其他可执行 helper。有效签名记录原 CDHash；无签名文件按最小 entitlements ad-hoc 签名；无效签名、架构不符或签名后清单不一致即 quarantine。
9. 从 npm 已安装的 DSH 包读取升级指南，生成 `PreparedRelease`、最终 `ResolvedRelease`、install receipt、native signature inventory 和缓存键。
10. 在临时 data generation 运行 `dsh --version`、`dsh --help`、Web 启动/停止和原生 smoke；全部通过后发布不可变 generation。

安装环境设置临时 `NPM_CONFIG_USERCONFIG`、`NPM_CONFIG_GLOBALCONFIG`、`NPM_CONFIG_CACHE`、`NPM_CONFIG_PREFIX` 和 `TMPDIR`，使用最小 PATH，禁止继承用户全局 npm 配置、DSH 凭据、Manager Keychain 项或 Registry 镜像凭据。lifecycle script 与 DSH 插件是受信任的同用户代码执行：环境净化只减少意外泄露，不构成文件访问沙箱。UI 必须在执行前披露脚本清单和同用户权限风险，安装后再审计 generation 与受保护 Manager 元数据哈希；发现外部变更时停止发布并报告，但不能声称完全阻止同用户访问。

### 9.4 缓存键与清理

```text
dsh-install-v1 |
  name=@deepseek-ai/dsh |
  version=<exact> |
  lock=<sha256> |
  node=<version>-<abi> |
  platform=macos-arm64 |
  optional=<sorted-set-hash> |
  scripts=<sorted-script-set-hash>
```

禁止使用 `latest`、`next`、`alpha`、`stable` 或 `nightly` 作为已安装产物键。清理前保护 current、previous、正在安装和保留回滚的 generation/Node；确认没有运行进程引用目录后才能删除。

## 10. 进程、健康、Web 窗口与日志

### 10.1 `DSHNodeHelper` 边界

Helper 是每实例的用户级 broker，不是 daemon，不 root，不访问 Registry/InstanceStore。它接收固定 Node 路径、DSH CLI 路径、concrete data generation、Profile、端口、净化环境和一次性 bootstrap 控制凭据，然后：

1. 用 `posix_spawn` 启动 Node，设置独立进程组并记录 PID/PGID/SID/启动时间。
2. 创建权限 `0600` 的 Unix domain socket 与 Manager 通信；所有控制消息使用长度前缀 NDJSON、单调请求 ID 和 HMAC-SHA256 挑战响应。bootstrap 凭据只通过继承 FD 传递，控制 token 由 Manager 存入 Keychain。
3. 关闭所有无关 FD；输出通过独立日志 socket 发送。Manager 断开时 helper 继续运行，日志环缓冲有界，原始输出只在内存中，落地前必须由 Manager 脱敏；无 Manager 时不写原始日志。
4. 接收 `stop` 控制消息，复验 child 身份后向进程组发送 SIGTERM，等待 10 秒 Manager 宽限，再仅按显式策略发送 SIGKILL。
5. Manager 退出、崩溃或控制管道 EOF 只进入 `detached`，不停止 DSH。helper 保持 socket 监听，等待同版本 Manager adopt。
6. DSH 自行退出、收到显式停止或系统注销/重启时 helper 退出，并报告原始退出码、信号和停止来源。
7. 协议版本不兼容时拒绝新控制请求，但不杀 DSH；Manager 标记 `RECOVERY_REQUIRED`，不得重复 spawn。

Helper 不解析或持久化 DSH token。ProcessSupervisor 在内存中分流就绪行，提取 URL/token 后只发送脱敏日志，并由 Manager 将 token 写入当前 launch 的 Keychain item 供 adopt/重连使用。

### 10.2 启动与停止

启动顺序：

1. 校验 activation manifest、runtime/data generation manifest、Node 身份、`engines.node`、Profile 非 `desktop`。
2. 获取实例锁和规范化共享根排他锁，检查没有其他受管进程引用同一数据根。
3. 由 helper 启动 `node <generation>/prefix/.../dsh ... web --host 127.0.0.1 --port <policy> --no-open ...`，`DSH_HOME`/`DSH_AGENTS_HOME` 指向 activation 固定的 concrete data generation；参数使用数组，不经 shell。
4. 记录 `ProcessHandle`，liveness 进入 `.starting`，health 进入 `.checking(.spawning)`。
5. 等待就绪 URL；解析成功进入 `.awaitingReadyURL`/`.authenticating`。
6. HealthProbe 核心条件通过后 health 进入 `.ready`，task 保持 `.unknown`；认证持续失败且进程仍存活时进入 `.degraded`，不得进入 failed。

停止顺序：

1. UI 明确说明任务状态未知、无法证明没有运行中任务；用户显式确认停止，不显示虚假任务计数。
2. Supervisor 将 liveness 标记 `.stopping`，拒绝新的启动/切换命令。
3. 发送一次 SIGTERM 到记录的进程组，等待 10 秒 Manager 宽限；官方内部 disposal 最长 5 秒。
4. 10 秒超时记录 `stop_timeout`，保持 stopping；只有用户独立确认“强制停止”才重新验证身份并发送 SIGKILL。
5. 确认进程组不存在且身份匹配后 liveness 进入 `.stopped`。未确认退出不得启动替代进程。

进程身份至少包括 PID、进程启动时间、可执行路径和代码签名摘要。每次信号发送前复核；PID 复用或身份不符时拒绝操作并进入诊断状态。

### 10.3 健康探测

权威就绪信号是 Loader settlement 和 startup audit 后打印的 `dsh web: URL`。HealthProbe 规则：

1. 进程必须存活，且未出现 fatal/startup failure。
2. 必须已捕获就绪 URL；解析失败进入 degraded，不猜端口。
3. 对就绪 URL 发起不跟随重定向的认证探测，期望 `303` 且存在 `Set-Cookie`。
4. 可选建立最短生命周期 API 连接，确认 remote.mux 可认证；结果只作为增强能力证据。
5. 单次失败重试并保持 starting/degraded；进程仍存活时连续失败只能 degraded，failed 必须来自真实退出或明确启动失败。

TCP 可连接、静态资源 200、进程存在或浏览器被打开均不能单独证明健康。HealthProbe 的 URLSession 使用一次性 ephemeral cookie storage，不把探测 Cookie 写入日志或磁盘。

### 10.4 系统浏览器打开 Web

- `WebURLOpening` 在 ready 后调用 `NSWorkspace` 打开 DSH 官方就绪 URL。
- 认证、账号授权、Cookie、历史、下载和浏览器会话完全由 DSH 官方 Web 与系统默认浏览器处理。
- Manager 不读取浏览器 Cookie，不创建 Web 窗口，不注入脚本，也不承诺恢复浏览器登录状态。
- 就绪 URL 含 bearer token，只允许传给系统浏览器；不得进入普通日志、journal、诊断包、剪贴板或窗口标题。

### 10.5 日志与脱敏

- 所有 stdout/stderr 在写入 LogStore 前经过结构化脱敏；不先落盘原始 token。
- 脱敏覆盖 URL query token、Cookie、Authorization、API key、grant、私钥和常见凭据文件内容。
- 每条日志保留 `redactionVersion`；规则升级后可重放非敏感来源，但无法恢复已删除秘密。
- 日志分段默认 10 MiB，保留数量可配置；内存索引有界，搜索流式扫描。
- 诊断包默认只含脱敏日志、manifest、版本身份、退出码、锁状态和恢复建议；凭据文件需单独导出并二次确认。

## 11. 状态机

### 11.1 实例/进程状态

```text
liveness:   stopped ↔ starting ↔ running → exited
                 └→ stopping → stopped
                 └→ unknown（身份/证据不足）

health:     unknown → checking → ready ↔ degraded
task:       unknown（MVP 唯一状态）

display:    recovering > updating > failed > stopping > starting
            > degraded > ready+busy > ready > stopped > unconfirmed
```

- `busy` 只有未来取得完整、新鲜任务证据才可出现；MVP 不进入该状态。
- `degraded` 表示进程存活但认证、API 能力、插件或原生组件异常。
- `failed` 必须来自真实退出或明确启动失败，并带退出码、信号、最近诊断和恢复动作；身份丢失进入 `unconfirmed`/`recovering`，不是 failed。
- `stopping → stopped` 必须确认目标进程组已退出；不能仅凭发送信号成功。

### 11.2 更新事务状态

```text
IDLE → CHECKING → UPDATE_AVAILABLE → DOWNLOADING → VERIFYING
  → STAGING_INSTALL → READY
  → PREFLIGHT → STOPPING → BACKING_UP → PREPARING_DATA
  → SMOKE_TESTING → SWITCHING → RESTARTING → HEALTH_OBSERVING → COMMITTED

READY 之前的可恢复失败 → RETRYABLE_ERROR → CHECKING / READY
PREFLIGHT → DEFERRED（任务未知、空间、权限、兼容性或锁冲突）
STOPPING 之前取消 → READY；STOPPING 之后取消 → 重启旧 activation 后回 READY
SWITCHING 之前失败 → 保持 current=old；旧进程已停则重启旧 activation
SWITCHING / RESTARTING / HEALTH_OBSERVING 失败
  → ROLLING_BACK → COMMITTED(restoredPrevious) 或 RECOVERY_REQUIRED
```

| 状态 | 进入条件 | 必须持久化 | 失败/退出 |
|---|---|---|---|
| `CHECKING` | 用户或定时触发 | 渠道、请求时间、ETag | 保留旧版本，显示上次成功检查 |
| `UPDATE_AVAILABLE` | 解析到精确 `RegistryCandidate` | 版本、SRI、Node 要求；指南标记“待获取” | 可自动下载，不自动激活 |
| `DOWNLOADING` | 用户确认或自动策略允许 | URL、SRI、字节进度 | 可重试，缓存按 hash 隔离 |
| `VERIFYING` | 下载完成 | SHA-512、family、平台、归档预检结果 | 失败物删除/quarantine |
| `STAGING_INSTALL` | 完整性通过 | 临时 prefix、npm 命令、脚本审计/输出、native signature inventory | 不触碰 current；失败清理或隔离 |
| `READY` | 旁路安装和基本 smoke 通过 | generation、lockfile hash、脚本清单、指南/兼容性报告 | 可取消，不改变 current；自动后台安装到此为止 |
| `PREFLIGHT` | 用户请求激活 | 任务未知证据、锁、空间、权限、端口、兼容性、确认 | 不满足则 `DEFERRED` |
| `STOPPING` | 用户明确确认停止 | stop transaction、SIGTERM 时间、退出证据 | 超时保持 stopping；取消需重启旧 activation |
| `BACKING_UP` | 旧进程组已停止 | 加密备份 ID、范围、哈希、一致性证据 | 不切换；失败则重启旧 activation |
| `PREPARING_DATA` | 备份完整 | 旧/新 data generation、clone/copy 校验、journal | 失败不切换；保留旧 data generation |
| `SMOKE_TESTING` | 候选 data generation 就绪 | 候选 activation、临时端口、version/help、Web、原生 smoke | 失败保持 current=old，清理测试进程 |
| `SWITCHING` | smoke 通过 | 旧/新 activation、唯一 current 指针意图 | 原子切回旧 activation 或 `RECOVERY_REQUIRED` |
| `RESTARTING` | 指针切换完成 | 新 launchId、PID/PGID/startTime/path/token 引用 | 未确认旧进程退出不得启动新进程 |
| `HEALTH_OBSERVING` | 新进程启动 | 就绪日志、303 Cookie、观察窗口 | 超时回滚评估 |
| `COMMITTED` | 观察窗口通过 | 最终 activation、备份保留、审计事件 | 保留 current、previous 和至少一个回滚点 |
| `ROLLING_BACK` | 切换后失败 | 旧 activation、新 data generation 保留计划 | 成功 `COMMITTED(restoredPrevious)`；否则 `RECOVERY_REQUIRED` |
| `RECOVERY_REQUIRED` | 结果未知 | 所有 runtime/data generation、activation、备份、journal | 禁止自动删除/覆盖，提供诊断/手动恢复 |

### 11.3 安装状态

```text
RESOLVING → DOWNLOADING → VERIFYING → NPM_INSTALLING → SCRIPTING
  → NATIVE_AUDITING → SMOKE_TESTING → STAGED → PUBLISHED

任一步 → FAILED → QUARANTINED / RETRYABLE
PUBLISHED → ACTIVE（由 UpdateCoordinator 切换 activation 后标记）
```

`PUBLISHED` 只表示 generation 字节完整，不表示实例已切换。`ACTIVE` 必须与 `current` 指针一致。

### 11.4 备份状态

```text
CREATING → VERIFYING → COMPLETE
    │          └→ FAILED
    └→ FAILED
COMPLETE → RESTORING → COMPLETE | FAILED
```

恢复完成后必须重新校验文件清单、权限、版本可读性；恢复始终先创建新 data generation，成功 smoke 后再原子切换 activation。失败保留原备份、当前 activation 和当前 data generation，不覆盖唯一恢复副本。

### 11.5 不变式

- 任何时刻 `current` 只能指向一个 manifest 完整的 ActivationRecord，且其 runtime/data generation 均存在。
- 未确认旧进程组退出，不得启动新 activation。
- 未完成备份、data generation 准备和兼容性检查，不得进入 `SWITCHING`。
- 新 DSH 只能写目标 data generation；旧 data generation 在回滚中绝不覆盖。
- 进入 `RECOVERY_REQUIRED` 后禁止自动清理 runtime/data generation、activation、备份、journal 或日志。
- 回滚不是自动降级；只有失败恢复或用户显式恢复才能指向旧 activation。

## 12. 更新协调、任务保护与备份

### 12.1 检查与后台暂存

- `check` 只解析 Registry 和比较精确版本，不停止实例、不修改 current，不要求尚未下载的升级指南。
- `prepare` 可在实例运行时下载、校验、执行 npm 安装和暂存 generation，但不得占用实例写锁或执行会影响 live 数据的 migration。
- 暂存安装使用临时 prefix、npm cache 和临时 data generation；smoke 不读取 live Session、Schedule、Workspace、附件或凭据。
- 自动后台安装在 `READY` 停止，不执行 `install`/激活。同一实例同一时间只允许一个活动事务；新检查复用已下载物或返回当前事务状态。

### 12.2 安装前置检查

`install` 必须依次验证：

1. 事务 journal 和实例 revision 未被其他操作改变。
2. 目标 runtime generation 完整，Node/平台/family/SRI/native signature inventory 全部通过。
3. 目标包升级指南已从精确 tarball 读取；不可逆迁移、数据格式变化和回滚限制已展示。
4. 磁盘空间足够容纳加密备份、data generation clone/copy、暂存和恢复余量。
5. 路径、规范化共享根锁和文件权限有效；没有其他 Manager/恢复操作持锁。
6. 用户明确确认“任务状态未知，仍要停止并更新”；Manager 随后进入 `STOPPING`，未确认旧进程组退出不得继续。
7. 用户确认记录包含停止实例、未知任务风险、数据迁移和回滚边界；不存在任务准入或确认竞态承诺。

MVP 没有官方第三方任务查询 API，`TaskActivityProbe` 始终返回 `.unknown`。运行中实例默认 `DEFERRED(.taskStateUnknown)`；即使用户选择停止，也必须经过独立危险确认，不能把“停止”当作已证明空闲。

### 12.3 备份范围与一致性

默认备份：

- Manager 实例元数据、lockfile、current/previous 指针和更新 journal。
- Profile 的 `package.json`、`cordis.patch.yml`、`pnpm-workspace.yaml`、`pnpm-lock.yaml`。
- `$DSH_HOME` 的 patch、`.env`、sessions、storages、attachments。
- `.credentials.yaml` 加密保存；明文权限保持 `0600`。
- `$DSH_AGENTS_HOME` 仅在用户选择纳入时备份，并明确其可能与其他工具共享。

默认排除 cache、日志、npm/pnpm store、下载暂存和可重装 runtime 字节；但保留版本、SRI、lockfile 和 Node 身份。备份前必须停止所有使用目标数据根的写入者或获得等价内核锁。`session.lock` 存在不等于备份一致；不得在写入句柄存活时复制 Session。

备份完成后生成文件清单、大小、mode、SHA-256，并执行一次恢复演练读取。空间不足时在备份阶段失败，current 不变。

### 12.4 切换、观察与回滚

1. `PREPARING_DATA` 从旧 data generation 创建新 data generation，校验后构造候选 ActivationRecord；旧 data generation 不变。
2. `SMOKE_TESTING` 使用候选 activation 和临时端口启动，验证 version/help、303 Cookie、Session/Schedule/Workspace 可读和原生 smoke，然后停止测试进程。
3. `SWITCHING` 先写 journal，再以一次 rename 替换唯一 `current` 符号链接，随后更新 InstanceStore 缓存。
4. `RESTARTING` 使用候选 activation 的 concrete runtime/data 路径启动；旧进程组必须已确认退出。
5. `HEALTH_OBSERVING` 要求就绪日志、303 Cookie 和观察窗口全部通过；API 探测只作增强证据。
6. 成功后 `COMMITTED(updated)`，保留 previous activation、旧 data generation 和加密备份。
7. 失败时 `ROLLING_BACK` 原子指回旧 activation；新 data generation 保留供用户导出/比较，绝不覆盖旧数据。只有指针或进程结果未知才进入 `RECOVERY_REQUIRED`。

回滚后验证旧版本 version/help、认证、旧 data generation 的 Session 可读、Schedule/Workspace 可读和凭据权限。显式备份恢复也采用“从备份创建新 data generation → smoke → 原子切换 activation”的同一协议，不 rename 非空目录。

### 12.5 Manager 自更新隔离

Manager 自更新是独立能力，使用独立版本、feed、下载目录和状态，不复用 DSH 的 `UpdatePhase` 或 journal。实现支持：

- 从 GitHub Releases 或 JSON feed 动态检查精确版本；
- 下载 ZIP、校验大小与 SHA-256、解压并验证 bundle identity；
- 将当前 app 移动到备份位置，再原子替换为新 app；
- 替换失败恢复旧 app；成功后重新启动 Manager；
- 只替换 `DSHManager.app`，不得修改 `DSH_HOME`、`DSH_AGENTS_HOME`、runtime/data generation、Profile 或凭据。

未配置更新源时明确显示“未配置”，不伪造检查成功。

## 13. 开机自启：SMAppService 与 Broker 生命周期

### 13.1 生产策略

- MVP 最低 macOS 14，生产仅使用 `SMAppService.mainApp` 注册用户级开机自启。
- `LaunchAtLoginManaging` 把 `.enabled`、`.requiresApproval`、`.notRegistered`、`.notFound` 映射为 UI 状态；`requiresApproval` 引导用户到系统设置，不声称已启用。
- 应用为 `LSUIElement` Agent；关闭管理窗口不退出，菜单栏继续显示状态。
- 登录时按用户偏好恢复实例；默认不自动启动所有实例，只恢复明确标记为 `autoStart=true` 的实例。每个实例启动前仍执行共享根锁、activation 和进程身份检查。
- 显式退出 Manager 时提供“取消 / 退出并保持运行 / 退出并停止实例”。选择保持运行时对每个 broker 执行 detach；选择停止时逐实例执行显式停止协议，未确认退出不得继续。
- Manager 崩溃不停止 DSH；下次打开或登录时执行 journal、activation、broker 身份和 Keychain 挑战的 adopt。`SMAppService` 不提供 KeepAlive，因此文档和 UI 不得承诺 Manager 会自动重启。
- 不使用 `LaunchAgent`、`LaunchDaemon`、root、`sudo` 或全局服务；也不实现 watchdog 或 crash-loop safe mode。

### 13.2 自更新与 broker 兼容

Manager 后续替换 `.app` 时，运行中的 broker 继续持有旧 Mach-O 和 DSH。新 Manager 必须支持当前 broker 控制协议；协议不兼容时进入 `RECOVERY_REQUIRED`，要求用户显式停止实例，不得重复 spawn。MVP 无自更新，但 broker 控制协议从首版起带版本号并保持向后兼容。

## 14. Keychain、安全边界与 Desktop 隔离

### 14.1 Keychain

`KeychainStoring` 使用 Manager 专属 service/account/access group，默认 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`、`kSecAttrSynchronizable = false`。MVP 保存：

- 每个 launch 的 broker 控制 token 与 DSH Web 启动 token，按 `instanceID + launchID` 隔离；
- 用户显式配置的 Registry 镜像凭据（MVP 无镜像 UI，保留端口）；
- 备份加密密钥的包装密钥。

DSH 启动 token 只存在于 Keychain、健康探测内存和系统浏览器交接中，不进入普通日志、journal、进程记录或诊断；进程退出后删除对应 Keychain item。Manager 不读取或管理浏览器 Cookie。API key、账号 grant、私钥不进入 Manager Keychain；DSH 自身凭据继续由官方 `$DSH_HOME/.credentials.yaml` 管理。

备份中的 `.credentials.yaml`/`.env` 使用 CryptoKit AES-GCM 加密；每备份 DEK 由 Keychain 中包装密钥保护，manifest 只保存算法、nonce 和密文哈希。需要跨设备恢复时，提供用户主动导出的 recovery key，并明确丢失后无法恢复。

Keychain 不可用或用户拒绝时，相关功能降级（例如禁止保存镜像凭据），不得崩溃、不得回退到明文存储。

### 14.2 安全边界

| 边界 | 允许 | 禁止 |
|---|---|---|
| Manager 主进程 | 文件管理、Registry、进程控制、Keychain、UI | 加载第三方 Node addon、执行 shell、root |
| DSHNodeHelper | 启动固定 Node、进程组、认证控制通道、detach/adopt | Registry、实例数据库、任意路径参数 |
| Node/DSH | 官方发布物、已审计依赖、loopback Web；作为同用户受信任代码运行 | Manager 不声称能阻止其访问同用户文件；不向其注入 Manager 秘密 |
| 安装脚本 | npm 管理的必要构建动作；执行前披露并取得同意 | 不传入 DSH 凭据、Manager Keychain 或用户 npm 配置；不声称环境隔离是沙箱 |
| 系统浏览器交接 | 仅传递已验证的 HTTP(S) loopback ready URL | token 日志、诊断导出、Manager 读取浏览器 Cookie |
| Registry | 官方 HTTPS、批准镜像 | 任意重定向、绕过 SRI、HTTP 降级 |
| 备份 | 显式范围、加密敏感文件 | 明文秘密清单、复制活跃 Session |

主进程不使用 App Sandbox。所有路径来自 Manager 自有根或用户显式选择；敏感文件使用 `O_NOFOLLOW`/`openat` 等降低 TOCTOU 风险。网络层启用 ATS，不添加任意 HTTP 例外。Helper 和 Node 使用最小 entitlements；主 app 不启用 `allow-jit`、`allow-unsigned-executable-memory` 或 `disable-library-validation`。同用户代码执行风险必须在首次安装/启动确认中披露，不能以临时 HOME、prefix 或环境变量允许列表冒充强制隔离。

### 14.3 与官方 Desktop 的隔离

- Bundle ID、Application Support 根、SMAppService 标识和 Keychain service 全部不同。
- Manager 实例 Profile 禁止大小写不敏感地等于 `desktop`；创建、启动、重置和恢复路径都校验。
- 不读取或写入 Desktop `userData`，不共享 `DSH_HOME`、`DSH_AGENTS_HOME`、Cookie、日志或更新 feed。
- 不向 Desktop Host 发送信号，不替换其 Node/DSH，不声称可以查询或保护 Desktop 任务。
- Desktop `stable`/`nightly` feed 与 npm dist-tag、Manager 自更新渠道分字段、分类型、分 UI 展示。
- 后续只读观察 Desktop 必须显式 opt-in，且不能升级为控制或自动更新。

## 15. 错误类型与恢复

### 15.1 错误模型

```swift
enum DSHManagerError: Error, Sendable {
    case registry(RegistryError)
    case integrity(IntegrityError)
    case node(NodeRuntimeError)
    case installation(InstallError)
    case process(ProcessError)
    case health(HealthError)
    case storage(StorageError)
    case lock(LockError)
    case backup(BackupError)
    case update(UpdateError)
    case keychain(KeychainError)
    case web(WebError)
    case validation(ValidationError)
    case cancellation
}
```

每个具体错误携带 `DiagnosticContext`、`isRetryable`、`userImpact` 和一个或多个 `RecoveryAction`。底层 `NSError`/C errno 只进入安全技术详情，不直接展示给用户。UI 文案统一为“发生了什么 → 影响 → 下一步”。

### 15.2 恢复矩阵

| 错误 | 默认行为 | 恢复动作 |
|---|---|---|
| Registry 网络/5xx | 保留旧版本，指数退避重试 | 重试、使用上次元数据、导出诊断 |
| tag 不存在/元数据缺失 | fail-closed，不安装 | 选择其他渠道、刷新 Registry |
| SRI/shasum 不符 | 删除/quarantine 下载物 | 重新下载、报告完整性错误 |
| family 版本混装 | 拒绝发布 | 显示冲突包名/版本、重新解析 |
| Node 不满足 engines | 阻止启动 | 安装兼容 Node、切换版本 |
| lifecycle script 失败 | 保留暂存日志，不切换 | 重试、查看脚本诊断 |
| 路径穿越/链接逃逸 | 立即中止解包 | 报告供应链风险、不重试同物 |
| 锁竞争 | 不等待或短暂等待后返回 | 关闭其他 Manager、重试 |
| 启动失败 | 记录退出码/信号/startup 诊断 | 重试、打开日志、恢复上一代 |
| 认证探测失败 | degraded，按策略重试 | 重新打开 Web、检查端口/版本 |
| 备份空间不足 | 在切换前失败 | 清理空间、缩小范围、重试 |
| 切换结果未知 | `RECOVERY_REQUIRED` | 保留现场、导出诊断、手动恢复 |
| Keychain 不可用 | 禁止持久化秘密，功能降级 | 解锁 Keychain、关闭凭据保存 |
| Web token/Cookie 失效 | 关闭窗口，不记录 token/Cookie | 复用当前 launch 的 Keychain token 重新认证；仅在 token 不可用时重启实例 |

禁止把非零退出统一显示为“崩溃”。预期 SIGTERM、SIGINT、参数错误、StartupError 和未捕获异常必须区分。

## 16. SwiftUI/AppKit 集成架构

### 16.1 应用壳

- `@main` 使用 SwiftUI App，`MenuBarExtra` 提供实例状态和启动/停止/打开 Web 快捷操作。
- `WindowGroup` 提供完整管理窗口，`Settings` 提供偏好设置。
- `NSApplicationDelegateAdaptor` 处理终止确认、SMAppService 状态、通知授权和窗口恢复。
- 关闭窗口不终止 Agent；菜单栏仍可操作。显式 Quit 走任务确认和受管进程停止流程。

### 16.2 ViewModel 与事件

`AppModel` 为 `@MainActor`，组合服务协议并从 `EventBus` 创建独立订阅流。ViewModel 暴露可观察状态和 async 命令，不直接调用 FileManager、URLSession、POSIX 或 WebKit；多个 ViewModel/窗口不共享单消费者流。

- 实例列表状态来自 InstanceStore + ProcessSupervisor + HealthProbe 的合并投影。
- 更新页面状态来自 UpdateCoordinator 事件和 journal。
- 日志页面订阅 LogStore 有界流，搜索/导出走 async 命令。
- 所有危险操作使用原生 sheet/alert，展示精确版本、任务影响、数据风险和回滚限制。

### 16.3 可访问性与原生体验

- 状态同时使用文本/SF Symbol/语义色，不只靠颜色。
- 主要流程支持键盘和 VoiceOver；错误提供明确恢复按钮。
- 遵循 Reduced Motion；进度使用真实字节或不确定进度，不伪造百分比。
- 深浅色使用系统语义色，Manager 品牌不暗示 DeepSeek 官方背书。

## 17. 构建、签名与测试架构

### 17.1 本地 CLT 构建

```sh
swift build -c release --product DSHManager
swift build -c release --product DSHNodeHelper
swift build -c release --product dsh-smoke
swift test
Scripts/assemble-app.sh --configuration release --output dist/DSH Manager.app
Scripts/verify-bundle.sh --app dist/DSH Manager.app --mode adhoc
```

- 不要求 `.xcodeproj` 或完整 Xcode；Info.plist、entitlements、PrivacyInfo.xcprivacy、helper、resource bundle、图标和 bundle manifest 由脚本组装并校验。
- 本地构建使用 ad-hoc 签名，仅用于运行验证；不得作为正式分发产物。
- `CArchive` 通过 macOS SDK 的 `libarchive`，不下载第三方构建工具。
- CI 固定 Swift/SDK 工具链，但不得把当前 npm/Node 版本映射写入生产代码。

### 17.2 发布签名

正式 arm64 包必须 Developer ID Application 签名、Hardened Runtime、公证并 stapling。签名顺序由内到外：Node helper → 主 app → ZIP/DMG。entitlements 仅按需授予 helper/Node；主 app 不获得 JIT、unsigned executable memory 或 disable-library validation。

动态下载的 Node runtime 采用第 9.2 节的校验 + 本地 ad-hoc 签名策略，并在真实 M4/macOS 上通过 Gatekeeper、PTY、flock、ripgrep、sharp 和 spawn-helper smoke。无法通过时不得发布。

GitHub Actions 分为 PR 无发布凭据、候选构建、人工审批发布三条工作流；发布作业固定 action commit、校验产物哈希/架构/签名/公证，并生成 SBOM、SHA-256、provenance 和审计记录。

### 17.3 测试分层

| 层级 | 必须覆盖 |
|---|---|
| Core 单元测试 | semver 边界、动态 tag 变化、状态机、错误映射、渠道类型隔离 |
| Storage 测试 | 原子写崩溃点、`flock` 双进程竞争、journal reconciliation、备份哈希/权限、日志轮转 |
| Runtime 测试 | Registry fixture、SRI 篡改、family 混装、Node engines、路径穿越、生命周期脚本、认证探测 |
| 进程集成测试 | 独立进程组、PID 复用、10 秒停止宽限、Helper detach/adopt、Manager 崩溃后重连、多实例并发 |
| 更新集成测试 | 安装失败、smoke 失败、切换后健康失败、回滚、不可逆迁移、空间不足 |
| 真实安装验收 | 空 home/cache 安装官方 DSH，version/help/Web/原生 smoke，多实例、更新、恢复、Desktop 隔离 |
| 安全测试 | 日志/诊断泄密扫描、Keychain ACL、远程导航阻止、SRI/路径攻击语料 |
| UI/可访问性 | 键盘、VoiceOver、Reduced Motion、深浅色、长版本名和错误文案 |

测试 fixture 可以包含任意历史版本和 tag 映射，但必须是测试数据，不得成为生产 fallback。真实安装验收通过后，架构中的“未验证”项才能转为已验证。

## 18. MVP 必须与后续能力

### 18.1 MVP 必须

1. SwiftPM + Swift 6 并发架构、actor 服务、有界广播 EventBus、组合根和可替换协议。
2. 动态 npm 渠道解析、`RegistryCandidate`/`PreparedRelease`/`ResolvedRelease`、SRI/family/Node/平台校验。
3. 隔离 Node 下载、官方 npm ci/rebuild 安装语义、lockfile/安装树校验、lifecycle script 审计/同意和原生 smoke。
4. 多实例 CRUD/删除、独立 `DSH_HOME`/`DSH_AGENTS_HOME`、`autoStart`、PortPolicy、启动参数允许列表、禁止 `desktop` Profile。
5. 独立 broker/process group、身份复核、10 秒停止宽限、detach/adopt、就绪日志 + 303 Cookie 健康检查。
6. 菜单栏 + 完整管理窗口；健康后通过系统默认浏览器打开 DSH Web，不内嵌 WebView。
7. 实时脱敏日志、搜索、导出、错误诊断和通知。
8. Manager 单实例锁、规范化共享根锁、runtime/data generation、单一 current activation、journal、加密备份、显式恢复和无覆盖回滚。
9. 自动检查/后台安装至 `READY`；激活始终要求实例停止并显式确认，不承诺 busy 计数或任务准入。
10. Keychain、SMAppService、最小权限、Desktop 隔离。
11. generation/backup/transaction 历史查询、保护、清理、任意 activation 切换和安全实例删除。
12. Manager 自更新：动态检查、SHA-256 校验、备份替换、失败恢复与重新启动。
13. arm64 Developer ID 签名、公证、DMG、GitHub Actions 发布和真实 M4 安装验收。

### 18.2 后续能力

- Manager 自更新签名 feed 的 EdDSA/appcast 扩展；当前已实现 SHA-256 + GitHub Releases/JSON feed。
- 官方任务查询/准入 API 集成，取得完整证据后才增加 idle/busy 投影。
- APFS snapshot/clone 备份优化；MVP 已必须实现 data generation 隔离与原子 activation 切换。
- 批量实例操作、存储配额、更细的缓存策略。
- 用户显式配置镜像的完整 UI 和凭据管理。
- 官方 Desktop 只读观察；不得默认获得控制权。
- App Sandbox/Mac App Store 适配；需要重新设计子进程、bookmark 和 Keychain 边界。
- x64/Universal 构建；当前交付只承诺 Apple Silicon。

## 19. 风险与实施验证项

| 风险 | 缓解 | 必须取得的证据 |
|---|---|---|
| 动态 Node 运行时签名/公证限制 | 官方 SHA-256 + 最小 ad-hoc 签名；不满足则签名 feed | M4 实机 Gatekeeper 与原生 addon smoke |
| npm lifecycle script 执行任意代码 | 明确同用户受信任代码模型、脚本清单/同意、秘密不注入、安装前后审计 | 干净账户安装、脚本输出审查、外部变更检测测试 |
| 官方无第三方任务 API | MVP 始终 unknown，不显示 busy 计数，运行中不自动激活 | unknown 场景阻止自动激活；显式停止流程可验证 |
| 数据迁移不可逆 | 新 data generation 写入、旧数据不变、指南读取、冲突副本保留 | 注入不可逆迁移仍可原子切回旧 activation，新数据可导出 |
| Registry/官方行为变化 | 每次升级重新解析元数据和指南 | 动态渠道与 family 校验测试 |
| Web token 泄露 | Keychain 保存当前 launch token、即时脱敏、持久隔离 cookie store | 日志/诊断零 token 扫描；Manager 重启重连测试 |
| PID 复用误杀 | PID + 启动时间 + 可执行身份复核 | 进程身份竞争测试 |
| 备份不一致/空间不足 | 停写、内核锁、哈希清单、恢复演练、空间预检 | 故障注入和真实恢复测试 |
| SMAppService 注册状态误报 | 展示 `.requiresApproval`，不伪造成功 | 登录/注销/系统设置流程实测 |
| CLT 环境缺少完整 UI 测试 | SwiftPM 单元/集成优先，CI 增加 Xcode runner | 发布前 UI/可访问性验收 |
