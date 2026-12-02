# DSH Manager 实施计划

- 日期：2026-12-02
- 状态：可执行实施基线；本文不代表源码、构建、真实 DSH 或签名验收已经完成。
- 产品基线：`PRODUCT.md`（只读）
- 官方行为基线：`docs/DSH-AUDIT.md`（只读）
- 权威技术契约：`docs/ARCHITECTURE.md` 第 1.3、6、8、11 节
- 可靠性契约：`docs/RELIABILITY.md`
- 构建/发行契约：`docs/BUILD-RELEASE.md`
- 测试契约：`docs/TEST-STRATEGY.md`，T01–T55、M01–M08
- UI 契约：`DESIGN.md`、`docs/UI-SURFACE-BRIEF.md`

## 1. 实施原则与不可变决策

1. 只实现 macOS Apple Silicon 原生应用；Swift 6.2、SwiftPM、SwiftUI/AppKit，CLT + macOS SDK 可构建。
2. 不写硬编码 npm 版本、dist-tag 映射、Node 版本、Desktop feed 或 Manager 更新渠道映射；所有发布事实运行时解析并固定为精确身份。
3. DSH 唯一来源是官方 npm 包；npm 负责 alias、peer、optional、bundled dependency、bin link 和脚本顺序，Manager 不自行实现 npm install。
4. lifecycle script、DSH 插件和原生 addon 是同用户受信任代码。临时 HOME/prefix/环境变量不是沙箱；必须披露脚本、取得同意、不注入秘密并做安装前后审计。
5. MVP 任务状态始终 `unknown`；不实现 busy 计数、任务准入锁或确认竞态保护。自动后台安装只到 `READY`，激活必须显式确认未知风险并停止实例。
6. 每实例 `DSHNodeHelper` 是独立 broker；Manager 退出/崩溃只 detach，不杀 DSH。下次启动通过认证控制通道 adopt。
7. Manager 不内嵌 WebView；健康证据通过后，仅通过系统默认浏览器打开 DSH 官方就绪 URL。
8. runtime 与 data 分别使用不可变 generation；唯一 `current` 指向 `ActivationRecord`。更新只写新 data generation，回滚原子切回旧 activation，绝不覆盖旧数据。
9. Manager 单实例租约、规范化共享根锁和 Profile 锁跨进程有效；锁键不含 instance ID 或 generation。
10. 生产自启仅 `SMAppService.mainApp`，不提供 KeepAlive/LaunchAgent/watchdog。Manager 自更新使用独立 feed 与状态，只替换应用 Bundle。
11. ready 必要条件仅是本批次就绪日志 + 不跟随重定向的 `303 + Set-Cookie`；API/remote.mux 是增强证据。
12. 正常停止 Manager 宽限统一 10 秒；官方内部 disposal 最长 5 秒；超时不自动 SIGKILL。
13. 候选源 app 清单 hash、重新签名后最终 ZIP/DMG hash 和最终 attestation 分开记录。

## 2. 工作流与依赖顺序

### 2.1 Wave 0：契约与骨架

- **WS00 工程与 bundle 骨架**：建立 Package.swift、资源、脚本和确定性 bundle manifest。
- **WS01 Core 模型与状态机**：建立所有值模型、端口、EventBus、semver、状态归约器。
- **WS12 测试基础设施**：建立 fixture、临时根、fake clock、故障注入和 `dsh-smoke` catalog 骨架。

WS00、WS01、WS12 可并行，但 `Package.swift` 只能由 WS00 修改；其他 workstream 提交目标文件清单，由集成负责人合并。

### 2.2 Wave 1：存储、动态来源与平台

- **WS02 存储、锁与 journal**：依赖 WS01。
- **WS03 Registry 与 Node**：依赖 WS01。
- **WS07 Keychain 与 SMAppService**：依赖 WS01。

三者并行。WS03 尽早执行“动态 Node 下载 + npm 两阶段安装”spike，避免 WS04 基于错误假设实现。

### 2.3 Wave 2：安装、进程与日志

- **WS04 npm 安装与 native audit**：依赖 WS02、WS03。
- **WS05 broker、进程身份与健康**：依赖 WS02、WS07。
- **WS11 日志、诊断与历史查询**：依赖 WS02、WS05 的事件契约。

三者并行。WS05 先完成 fake DSH 的 detach/adopt，再让 WS06 依赖其稳定协议。

### 2.4 Wave 3：事务、应用壳与 UI 状态

- **WS06 更新、data generation、备份与回滚**：依赖 WS02、WS04、WS05。
- **WS08 应用组合根、菜单栏与窗口生命周期**：依赖 WS02、WS05、WS07。
- **WS09 原生 UI 与 ViewModel**：依赖 WS01、WS08 的协议注入；可使用 fake services 并行开发。

WS06 是关键路径，必须最早开始；WS08/WS09 不得自行改变状态机或协议。

### 2.5 Wave 4：系统浏览器、Manager 自更新、发布与集成

- **WS10 系统浏览器打开**：依赖 WS05、WS08。
- **WS13 打包、签名、CI、DMG 与 Manager 自更新**：依赖 WS00、WS08、WS10 的 bundle 契约。
- **WS14 真实安装、异常恢复与视觉 QA**：依赖 WS06、WS09、WS10、WS13；使用 `dsh-smoke live` 与 `ui-snapshot` 生成本机证据。

### 2.6 并行边界

- 每个 workstream 只修改自己拥有的文件；跨 workstream 类型变更先更新 Core 端口并通知集成负责人。
- 禁止两个 agent 同时修改 `Package.swift`、`docs/ARCHITECTURE.md`、共享 fixture 或黄金截图。
- 所有共享资源测试串行；纯 Core/UI 状态测试可并行。
- 每天至少一次集成：`swift test`、串行集成测试、`dsh-smoke selftest`、bundle assembly。

## 3. Workstream 文件清单与完成标准

测试文件路径规则：表中只写文件名的，分别位于 `Tests/DSHManagerCoreTests/`、`Tests/DSHManagerStorageTests/`、`Tests/DSHManagerRuntimeTests/` 或 `Tests/DSHManagerAppTests/`，按 workstream 所属 target 解析；`Tests/Support/` 与 `Sources/dsh-smoke/` 使用表中完整路径。新增文件必须先在所属 workstream 表中登记，禁止 agent 自行创造未审查的公共模块。

### WS00 工程与 bundle 骨架

| 源码/资源路径 | 职责 | 测试/验收 | 完成标准 |
|---|---|---|---|
| `Package.swift` | 声明 macOS 14、Swift 6、五个 library、三个 executable、CArchive 与四个 test target | T36；`swift package describe` | 三个 product 均可 `--show-bin-path`；无第三方 Swift 依赖 |
| `Sources/CArchive/module.modulemap` | 链接系统 libarchive | T10 | CLT 下可编译，不下载第三方库 |
| `Sources/CArchive/shim.h` | 声明 CArchive 边界 | T10 | 头文件与 SDK 兼容 |
| `Resources/Info.plist` | 注入版本/build/bundle ID/部署目标/`LSUIElement=true` | T36 | `plutil -lint` 与回读断言通过 |
| `Resources/PrivacyInfo.xcprivacy` | 隐私清单 | T36 | 可解析并复制到 app Resources |
| `Resources/Entitlements/DSHManager.entitlements` | 主 app 最小权限 | T31/T36 | 无 JIT、unsigned memory、disable-library-validation |
| `Resources/Entitlements/DSHNodeHelper.entitlements` | helper/Node 所需最小权限 | T31/T36 | 每项 entitlement 有说明和测试 |
| `Resources/RuntimeManifest.schema.json` | runtime/data/activation manifest schema | T49/T50 | 非法 manifest 被拒绝 |
| `Resources/AppIcon.png` | 原创图标源图 | T44/T46 | 非官方 Logo，1024×1024 sRGB |
| `Scripts/assemble-app.sh` | 组装 `.app`、helper、resource bundle、图标、privacy、entitlements、manifest | T36 | 输出路径只包含契约内文件 |
| `Scripts/verify-bundle.sh` | 签名前后 bundle 门禁 | T31/T36 | 缺项、错架构、错 entitlement 即失败 |
| `Scripts/run-tests.sh` | G0/G1 统一入口与证据目录 | 全部自动测试 | 非零退出传播，测试串行边界正确 |
| `Scripts/package-release.sh` | arm64 ZIP/DMG/SHA-256/provenance 统一入口 | T31/T33/T46 | 本机与 CI 使用同一脚本 |
| `Scripts/verify-candidate.sh` | 候选源清单/attestation/commit 校验 | T33 | 与最终发布 hash 分开 |
| `Scripts/publish-release.sh` | production 签名、公证、stapling、发布 | T33/M07 | 未审批或校验失败不写 feed |
| `Tools/ci-keychain/Sources/ci-keychain/main.swift` | Security.framework 临时 keychain，密码从 FD 读取 | T33 | 秘密不进 argv/日志，trap 前安装，失败清理 |

### WS01 Core 模型、端口与状态机

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerCore/Models/SemanticVersion.swift` | semver 解析、比较、range 匹配 | `Tests/DSHManagerCoreTests/SemanticVersionTests.swift` | T05 边界全通过，无固定 Node 版本 |
| `Sources/DSHManagerCore/Models/ReleaseModels.swift` | `SourceChannel`、`RegistryCandidate`、`PreparedRelease`、`ResolvedRelease` | `ReleaseModelsTests.swift` | 指南只在 prepared 阶段出现；tag 不改安装身份 |
| `Sources/DSHManagerCore/Models/RuntimeModels.swift` | Node/runtime/data generation、ActivationRecord | `RuntimeModelsTests.swift` | activation 同时固定 runtime/data，路径不可二义 |
| `Sources/DSHManagerCore/Models/InstanceModels.swift` | Instance、PortPolicy、AllowedLaunchArgument、autoStart、删除策略 | `InstanceModelsTests.swift` | T52；危险参数与秘密拒绝 |
| `Sources/DSHManagerCore/Models/ProcessModels.swift` | liveness、health、task unknown、metrics、DisplayState | `ProcessModelsTests.swift` | ready+busy 可表达；MVP 不产生 busy；failed 仅真实退出 |
| `Sources/DSHManagerCore/Models/UpdateModels.swift` | UpdatePhase、transaction、backup、history | `UpdateModelsTests.swift` | 阶段顺序与架构第 11.2 节一致 |
| `Sources/DSHManagerCore/Models/EvidenceModels.swift` | observedAt、coverage、freshness、storage usage | `EvidenceModelsTests.swift` | 陈旧/缺失来源不伪造 0 |
| `Sources/DSHManagerCore/Ports/RegistryClient.swift` | Registry 端口 | `PortContractTests.swift` | 返回 RegistryCandidate |
| `Sources/DSHManagerCore/Ports/NodeRuntimeManaging.swift` | Node 端口 | 同上 | 动态选择和引用保护 |
| `Sources/DSHManagerCore/Ports/DSHInstalling.swift` | prepare/stage/publish/smoke 端口 | 同上 | npm 语义不泄漏到 UI |
| `Sources/DSHManagerCore/Ports/ProcessSupervising.swift` | start/stop/restart/adopt/detach 端口 | 同上 | 无 Process/FD 泄漏 |
| `Sources/DSHManagerCore/Ports/HealthProbing.swift` | 健康探测端口 | 同上 | API 增强证据独立 |
| `Sources/DSHManagerCore/Ports/InstanceStoring.swift` | CRUD、activation、generation、delete | 同上 | T50 查询/保护/删除契约齐全 |
| `Sources/DSHManagerCore/Ports/BackupManaging.swift` | create/list/verify/restore/delete/prune | 同上 | 历史列表完整 |
| `Sources/DSHManagerCore/Ports/UpdateCoordinating.swift` | check/prepare/install/cancel/rollback/history/activateHistorical | 同上 | 自动安装边界明确 |
| `Sources/DSHManagerCore/Ports/LogStoring.swift` | append/search/export/rotate | 同上 | 不暴露单消费者流 |
| `Sources/DSHManagerCore/Ports/WebURLOpening.swift` | 调用系统默认浏览器 | 同上 | 只传已验证 ready URL，不管理 Cookie |
| `Sources/DSHManagerCore/Ports/PlatformPorts.swift` | Keychain、SMAppService、通知、诊断 | 同上 | 平台对象不跨 actor |
| `Sources/DSHManagerCore/Events/EventBus.swift` | 有界多播、独立订阅、丢事件计数、snapshot 缺口 | `EventBusTests.swift` | T51：三消费者、慢消费者、取消、序号缺口 |
| `Sources/DSHManagerCore/StateMachines/UpdateStateMachine.swift` | 唯一更新归约器 | `UpdateStateMachineTests.swift` | T24/T25/T49；非法迁移拒绝 |
| `Sources/DSHManagerCore/StateMachines/DisplayStateProjection.swift` | 正交状态到 UI 投影 | `DisplayStateProjectionTests.swift` | 优先级与新鲜度规则一致 |
| `Sources/DSHManagerCore/Policies/LaunchArgumentPolicy.swift` | typed allowlist 与保留参数拒绝 | `LaunchArgumentPolicyTests.swift` | host/port/profile/auth/破坏性参数不可覆盖 |
| `Sources/DSHManagerCore/Policies/RetentionPolicy.swift` | current/previous/backup/引用保护 | `RetentionPolicyTests.swift` | 运行中和恢复中 generation 不可清理 |
| `Sources/DSHManagerCore/Errors/DSHManagerError.swift` | 稳定错误码、影响、恢复动作 | `ErrorMappingTests.swift` | 非零退出不统一叫崩溃 |

### WS02 存储、锁与 journal

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerStorage/AbsolutePath.swift` | canonical path、最近存在祖先、大小写行为检测 | `AbsolutePathTests.swift` | 重叠根和 `..`/symlink 规范化确定 |
| `Sources/DSHManagerStorage/AtomicFileWriter.swift` | O_EXCL、fsync、解码复读、rename、父目录同步 | `AtomicFileWriterTests.swift` | 崩溃点不留下半写 JSON |
| `Sources/DSHManagerStorage/FileLock.swift` | flock lease、CLOEXEC、稳定 inode | `FileLockTests.swift` | 进程退出内核释放，锁文件不删除 |
| `Sources/DSHManagerStorage/FileLockRegistry.swift` | 进程内引用计数、固定锁顺序 | `FileLockRegistryTests.swift` | 重入不死锁，根锁按路径排序 |
| `Sources/DSHManagerStorage/ManagerLease.swift` | `manager.lock` 全局单实例租约 | `ManagerLeaseTests.swift` | T55：第二 Manager 不写全局状态 |
| `Sources/DSHManagerStorage/SharedRootLockRegistry.swift` | DSH_HOME/AGENTS_HOME/重叠根稳定锁 | `SharedRootLockTests.swift` | 不同 instance ID 共享根仍互斥 |
| `Sources/DSHManagerStorage/InstanceStore.swift` | instance CRUD、revision CAS、activation、generation 查询、tombstone delete | `InstanceStoreTests.swift` | T50/T52/T55；删除默认保留数据 |
| `Sources/DSHManagerStorage/GenerationStore.swift` | runtime/data/activation manifest 发布与校验 | `GenerationStoreTests.swift` | current 只指向完整 activation |
| `Sources/DSHManagerStorage/Journals/TransactionJournal.swift` | append-only intent/result、幂等键、校验和 | `TransactionJournalTests.swift` | 重放不重复副作用 |
| `Sources/DSHManagerStorage/Journals/RecoveryReconciler.swift` | journal/current/process/backup 对账 | `RecoveryReconcilerTests.swift` | 未知结果进入 RECOVERY_REQUIRED |
| `Sources/DSHManagerStorage/BackupManager.swift` | 加密备份、清单、HMAC、恢复演练、新 data generation 恢复 | `BackupManagerTests.swift` | T27/T28；非空目录不做 rename 替换 |
| `Sources/DSHManagerStorage/DataGenerationCloner.swift` | APFS clone 或校验 COW copy、manifest/hash | `DataGenerationClonerTests.swift` | T49：旧 data generation 字节不变 |
| `Sources/DSHManagerStorage/LogStore.swift` | 分段 JSONL、索引、搜索、导出、轮转 | `LogStoreTests.swift` | T39；秘密落盘前脱敏 |
| `Sources/DSHManagerStorage/SecretRedactor.swift` | URL/header/YAML/嵌套 JSON 脱敏与 canary 扫描 | `SecretRedactorTests.swift` | T34 零命中 |

### WS03 Registry 与 Node

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerRuntime/Registry/RegistryClient.swift` | packument/dist-tags、ETag、短 TTL、允许 origin | `RegistryClientTests.swift` | T01/T02/T29；无版本映射常量 |
| `Sources/DSHManagerRuntime/Registry/RegistryCandidateMapper.swift` | Registry 响应到不可变 candidate | `RegistryCandidateMapperTests.swift` | 缺 SRI/engines/version 即失败 |
| `Sources/DSHManagerRuntime/Registry/TarballInspector.swift` | Node 发行包 CArchive 路径/链接/类型/大小预检 | `TarballInspectorTests.swift` | T10；不参与 DSH npm 安装 |
| `Sources/DSHManagerRuntime/Registry/UpgradeGuideReader.swift` | 从 npm 已安装包读取指南并生成 CompatibilityReport | `UpgradeGuideReaderTests.swift` | T47；CHECKING 阶段不要求指南 |
| `Sources/DSHManagerRuntime/Node/NodeReleaseIndexClient.swift` | 官方 Node 索引、URL、SHA-256、签名状态 | `NodeReleaseIndexClientTests.swift` | 动态版本；真实记录 checksum-only |
| `Sources/DSHManagerRuntime/Node/NodeRuntimeManager.swift` | semver 选择、下载、ad-hoc 签名、引用保护 | `NodeRuntimeManagerTests.swift` | T05/T06；多 Node 共存 |
| `Sources/DSHManagerRuntime/Node/NativeCodeSignatureInventory.swift` | Mach-O/dylib/.node/helper/rg 枚举、CDHash、重签 | `NativeCodeSignatureInventoryTests.swift` | T53；脚本后未审计二进制失败 |

### WS04 npm 安装与 native audit

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerRuntime/Installer/NpmCommandRunner.swift` | 固定 Node/npm、隔离 config/cache/prefix、数组 argv、超时与退出码 | `NpmCommandRunnerTests.swift` | 不经 shell，不继承用户 npm 配置 |
| `Sources/DSHManagerRuntime/Installer/LockfileResolver.swift` | `npm install --package-lock-only --ignore-scripts` 与 lock 校验 | `LockfileResolverTests.swift` | family/platform/SRI/script 清单完整 |
| `Sources/DSHManagerRuntime/Installer/NpmCiInstaller.swift` | 官方 `npm ci --ignore-scripts`，验证 npm 生成树 | `NpmCiInstallerTests.swift` | bin link/peer/optional 与 npm 对照一致 |
| `Sources/DSHManagerRuntime/Installer/LifecycleScriptAuditor.swift` | 安装后 package.json 脚本与 lock 清单/内容哈希对比 | `LifecycleScriptAuditorTests.swift` | 未披露脚本即失败 |
| `Sources/DSHManagerRuntime/Installer/LifecycleScriptConsent.swift` | 精确脚本集合同意与审计记录 | `LifecycleScriptConsentTests.swift` | 新脚本集合重新同意 |
| `Sources/DSHManagerRuntime/Installer/NpmRebuildRunner.swift` | `npm rebuild --foreground-scripts`，npm 顺序执行 | `NpmRebuildRunnerTests.swift` | 脚本失败/超时不发布 |
| `Sources/DSHManagerRuntime/Installer/DSHInstaller.swift` | prepare/stage/publish/quarantine 编排 | `DSHInstallerTests.swift` | T06/T08/T25；STAGING_INSTALL 一次 |
| `Sources/DSHManagerRuntime/Installer/InstallReceiptWriter.swift` | ResolvedRelease、lock、script、native inventory、缓存键 | `InstallReceiptWriterTests.swift` | 安装身份可复现，无秘密 |
| `Sources/DSHManagerRuntime/Installer/InstallerSmokeRunner.swift` | version/help/临时 Web/原生 smoke | `InstallerSmokeRunnerTests.swift` | T07；真实 DSH 不用 fake 代替 |

### WS05 broker、进程身份与健康

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHNodeHelper/main.swift` | broker 入口、协议版本、退出语义 | `Tests/DSHManagerRuntimeTests/BrokerProtocolTests.swift` | 协议不兼容不杀 DSH |
| `Sources/DSHNodeHelper/ControlServer.swift` | Unix socket、NDJSON、HMAC 挑战、请求 ID | `BrokerControlServerTests.swift` | 未认证/重放/越权请求拒绝 |
| `Sources/DSHNodeHelper/ChildLauncher.swift` | posix_spawn、PGID/SID、净化环境、FD 关闭 | `ChildLauncherTests.swift` | 不继承锁，独立进程组 |
| `Sources/DSHNodeHelper/ProcessIdentity.swift` | PID/PGID/SID/startTime/proc_pidpath/CDHash | `ProcessIdentityTests.swift` | T23/T37；PID 复用零信号 |
| `Sources/DSHNodeHelper/StopController.swift` | 一次 SIGTERM、10 秒宽限、显式 SIGKILL | `StopControllerTests.swift` | 超时不自动升级 |
| `Sources/DSHNodeHelper/LogChannel.swift` | 有界内存环、脱敏前不落盘、断开缓冲 | `LogChannelTests.swift` | Manager 断开不写原始秘密 |
| `Sources/DSHManagerRuntime/Process/ProcessSupervisor.swift` | start/stop/restart/adopt/detach、事件发布 | `ProcessSupervisorTests.swift` | Manager 崩溃后 adopt 不重复 spawn |
| `Sources/DSHManagerRuntime/Process/LaunchRecordStore.swift` | launch 回执、bootId、Keychain 引用 | `LaunchRecordStoreTests.swift` | spawn 后崩溃可对账 |
| `Sources/DSHManagerRuntime/Health/ReadyURLParser.swift` | 当前批次权威就绪行解析 | `ReadyURLParserTests.swift` | 不猜端口，多 URL/非法 URL 拒绝 |
| `Sources/DSHManagerRuntime/Health/HealthProbe.swift` | 303 Cookie、退避、degraded、API 增强 | `HealthProbeTests.swift` | T17；进程活着不 failed |
| `Sources/DSHManagerRuntime/Health/StartupTokenKeychainStore.swift` | 当前 launch token 写入/读取/删除 | `StartupTokenKeychainStoreTests.swift` | adopt 可重连，退出即删除 |
| `Sources/DSHManagerRuntime/Process/ProcessMetricsSampler.swift` | CPU/内存/运行时长 | `ProcessMetricsSamplerTests.swift` | T38；采样失败显示未知 |

### WS06 更新、data generation、备份与回滚

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerRuntime/Update/UpdateCoordinator.swift` | 唯一事务所有者、阶段推进、取消边界、history | `UpdateCoordinatorTests.swift` | T24/T43；自动安装停在 READY |
| `Sources/DSHManagerRuntime/Update/UpdatePreflight.swift` | revision、锁、空间、端口、兼容性、未知任务确认 | `UpdatePreflightTests.swift` | task_unknown 默认 DEFERRED |
| `Sources/DSHManagerRuntime/Update/ActivationSwitcher.swift` | 一次 rename 切换 current activation | `ActivationSwitcherTests.swift` | T49；无双指针中间态 |
| `Sources/DSHManagerRuntime/Update/DataGenerationPreparer.swift` | clone/copy、manifest、候选 activation | `DataGenerationPreparerTests.swift` | 旧数据哈希不变 |
| `Sources/DSHManagerRuntime/Update/UpdateRollback.swift` | 原子切回旧 activation、保留新数据、验证旧版本 | `UpdateRollbackTests.swift` | T26/T49；不恢复覆盖 |
| `Sources/DSHManagerRuntime/Update/HistoricalActivationInstaller.swift` | 历史精确版本解析、任意 activation 切换 | `HistoricalActivationInstallerTests.swift` | T40/T50；不自动降级 |
| `Sources/DSHManagerRuntime/Update/GenerationLifecycleService.swift` | generation 列表、保护、清理、引用检查 | `GenerationLifecycleServiceTests.swift` | 当前/previous/运行中不可删 |
| `Sources/DSHManagerRuntime/Update/InstanceDeletionService.swift` | 停止检查、事务检查、备份/tombstone | `InstanceDeletionServiceTests.swift` | T50；默认保留数据 |
| `Sources/DSHManagerRuntime/Backup/BackupCoordinator.swift` | pre-update/manual/pre-restore 备份编排 | `BackupCoordinatorTests.swift` | T27/T28；空间不足不切换 |
| `Sources/DSHManagerRuntime/Backup/BackupCrypto.swift` | AES-GCM 分块、DEK 包装、HMAC | `BackupCryptoTests.swift` | 损坏/错误密钥 fail-closed |
| `Sources/DSHManagerRuntime/Backup/RestoreCoordinator.swift` | 备份→新 data generation→smoke→activation | `RestoreCoordinatorTests.swift` | 不 rename 非空目录，冲突副本保留 |
| `Sources/DSHManagerRuntime/Recovery/RecoveryCoordinator.swift` | 启动时 journal/process/current/backup 对账 | `RecoveryCoordinatorTests.swift` | F01–F47 对应崩溃点 |

### WS07 Keychain 与 SMAppService

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerPlatform/Keychain/KeychainStore.swift` | service/account/access group、ThisDeviceOnly、ACL | `KeychainStoreTests.swift` | 失败不回退明文 |
| `Sources/DSHManagerPlatform/Keychain/KeychainDescriptors.swift` | launch token、控制 token、备份密钥命名 | `KeychainDescriptorsTests.swift` | 实例/launch 隔离，无秘密日志 |
| `Sources/DSHManagerPlatform/LaunchAtLogin/SMAppServiceManager.swift` | register/unregister/status 映射 | `SMAppServiceManagerTests.swift` | requiresApproval 不伪报 enabled |
| `Sources/DSHManagerPlatform/LaunchAtLogin/AutoStartRestorer.swift` | 仅恢复 autoStart=true，先 adopt 再启动 | `AutoStartRestorerTests.swift` | 不重复 spawn |
| `Sources/DSHManagerPlatform/Notifications/LiveNotificationCenter.swift` | 更新/失败/恢复通知 | `NotificationCenterTests.swift` | 正文无路径秘密/token |
| `Sources/DSHManagerPlatform/Diagnostics/SystemDiagnostics.swift` | sw_vers、SDK、磁盘、进程、签名证据 | `SystemDiagnosticsTests.swift` | 证据可复现且脱敏 |

### WS08 应用组合根、菜单栏与窗口生命周期

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerApp/DSHManagerApp.swift` | `@main`、MenuBarExtra、WindowGroup、Settings | `AppLifecycleTests.swift` | LSUIElement，关闭窗口不退出 |
| `Sources/DSHManagerApp/CompositionRoot.swift` | actor/服务/EventBus/协议注入 | `CompositionRootTests.swift` | 测试可替换全部端口 |
| `Sources/DSHManagerApp/AppModel.swift` | 全局 snapshot、订阅、命令、recovery 门禁 | `AppModelTests.swift` | 多订阅不抢事件 |
| `Sources/DSHManagerApp/ApplicationDelegate.swift` | Quit 确认、detach/stop、SMAppService、窗口恢复 | `ApplicationDelegateTests.swift` | 退出保持运行不杀 DSH |
| `Sources/DSHManagerApp/ManagerInstanceCoordinator.swift` | manager.lock、第二实例激活已有窗口后退出 | `ManagerInstanceCoordinatorTests.swift` | T55 |
| `Sources/DSHManagerApp/RecoveryBootstrap.swift` | 启动 reconciliation 完成后开放自动操作 | `RecoveryBootstrapTests.swift` | 未完成显示恢复中 |
| `Sources/DSHManagerUI/MenuBar/StatusBarPopover.swift` | 菜单栏状态与高频动作 | `StatusBarPopoverTests.swift` | 键盘/VoiceOver/状态一致 |
| `Sources/DSHManagerUI/App/ManagerSidebar.swift` | 六项固定导航 | `ManagerSidebarTests.swift` | 路由与焦点恢复 |
| `Sources/DSHManagerUI/App/PageToolbar.swift` | 标题、搜索、Inspector、主操作 | `PageToolbarTests.swift` | 禁用原因可读 |

### WS09 原生 UI 与 ViewModel

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerUI/ViewModels/AppViewModel.swift` | 全局命令与状态投影 | `AppViewModelTests.swift` | T17/T21/T43 |
| `Sources/DSHManagerUI/ViewModels/InstanceListViewModel.swift` | 实例列表、过滤、共享根警告 | `InstanceListViewModelTests.swift` | 刷新不丢选择/滚动 |
| `Sources/DSHManagerUI/ViewModels/InstanceDetailViewModel.swift` | 进程/健康/任务/资源/配置证据 | `InstanceDetailViewModelTests.swift` | unknown 不显示 0 |
| `Sources/DSHManagerUI/ViewModels/VersionLineageViewModel.swift` | generation/activation/渠道/历史输入 | `VersionLineageViewModelTests.swift` | T40/T50 |
| `Sources/DSHManagerUI/ViewModels/MaintenanceViewModel.swift` | 更新、备份、事务历史、清理 | `MaintenanceViewModelTests.swift` | 阶段与架构一致 |
| `Sources/DSHManagerUI/ViewModels/LogsViewModel.swift` | 实时流、搜索、暂停、导出 | `LogsViewModelTests.swift` | 慢消费者不阻塞 |
| `Sources/DSHManagerUI/ViewModels/SettingsViewModel.swift` | autoStart、PortPolicy、保留策略、Manager 自更新 | `SettingsViewModelTests.swift` | T30/T52 |
| `Sources/DSHManagerUI/Views/OverviewView.swift` | 总览表、关注条、更新准备度 | `OverviewViewTests.swift` | 首屏可判断下一步 |
| `Sources/DSHManagerUI/Views/InstanceListView.swift` | 实例列表 | `InstanceListViewTests.swift` | 虚拟化/稳定 ID |
| `Sources/DSHManagerUI/Views/InstanceDetailView.swift` | 状态/配置/数据与安全标签 | `InstanceDetailViewTests.swift` | 证据时间可见 |
| `Sources/DSHManagerUI/Views/VersionLineageView.swift` | runtime lineage 签名交互 | `VersionLineageViewTests.swift` | 节点不按 semver 重排 |
| `Sources/DSHManagerUI/Views/GenerationDetailView.swift` | generation/backup/迁移/允许动作 | `GenerationDetailViewTests.swift` | 历史精确版本入口 |
| `Sources/DSHManagerUI/Views/MaintenanceView.swift` | 事务时间线、备份列表、缓存、修复 | `MaintenanceViewTests.swift` | 历史查询/保护/清理可用 |
| `Sources/DSHManagerUI/Views/LogsView.swift` | 虚拟化日志与过滤器 | `LogsViewTests.swift` | 导出脱敏 |
| `Sources/DSHManagerUI/Views/SettingsView.swift` | 分组 Form、Manager 更新状态与安装动作 | `SettingsViewTests.swift` | T30；更新源分离 |
| `Sources/DSHManagerUI/Components/StatusBadge.swift` | 形状+文字+颜色状态 | `StatusBadgeTests.swift` | 不只靠颜色 |
| `Sources/DSHManagerUI/Components/FreshnessLabel.swift` | observedAt/陈旧/缺失 | `FreshnessLabelTests.swift` | 不伪造实时 |
| `Sources/DSHManagerUI/Components/BackupProtectionRecord.swift` | 范围/完整性/加密/资格 | `BackupProtectionRecordTests.swift` | VoiceOver 完整 |
| `Sources/DSHManagerUI/Sheets/NewInstanceSheet.swift` | 动态渠道、精确预览、PortPolicy、autoStart | `NewInstanceSheetTests.swift` | 安装前重新解析 |
| `Sources/DSHManagerUI/Sheets/TaskRiskConfirmationSheet.swift` | 未知任务停止/激活风险确认 | `TaskRiskConfirmationSheetTests.swift` | 无 busy 计数/竞态承诺 |
| `Sources/DSHManagerUI/Sheets/RestoreConfirmationSheet.swift` | 备份范围、迁移、冲突保留 | `RestoreConfirmationSheetTests.swift` | 危险动作默认安全焦点 |
| `Sources/DSHManagerUI/Sheets/DeleteInstanceSheet.swift` | tombstone/导出备份后删除 | `DeleteInstanceSheetTests.swift` | 运行中/活动事务拒绝 |
| `Sources/DSHManagerUI/Theme/DesignTokens.swift` | 语义色、字体、间距、圆角、动效 | `DesignTokensTests.swift` | 无散落硬编码 |
| `Sources/DSHManagerUI/Theme/AccessibilityLabels.swift` | 状态/动作/世代关系标签 | `AccessibilityLabelsTests.swift` | T45 |

### WS10 系统浏览器打开

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerCore/Ports/WebURLOpening.swift` | 系统浏览器端口 | `PortContractTests.swift` | 不暴露 WebKit |
| `Sources/DSHManagerApp/AppServiceAdapters.swift` | `SystemBrowserOpener` 调用 NSWorkspace | `AppServiceAdaptersTests.swift` | T42；打开失败可重试 |

### WS11 日志、诊断与历史查询

| 源码路径 | 职责 | 测试文件 | 完成标准 |
|---|---|---|---|
| `Sources/DSHManagerRuntime/Logging/StructuredLogger.swift` | 字段允许列表、统一 schema、脱敏 | `StructuredLoggerTests.swift` | T34；无原始 token/Cookie |
| `Sources/DSHManagerRuntime/Logging/LogEventRouter.swift` | EventBus→LogStore/UI，多订阅 | `LogEventRouterTests.swift` | T51；不抢事件 |
| `Sources/DSHManagerRuntime/Logging/DiagnosticPackBuilder.swift` | 脱敏日志、manifest、进程/锁/版本证据 | `DiagnosticPackBuilderTests.swift` | 默认不含凭据和 WebDataStore |
| `Sources/DSHManagerRuntime/Logging/SecretScanner.swift` | canary 原始/URL/base64/常见键值扫描 | `SecretScannerTests.swift` | 命中即拒绝导出 |
| `Sources/DSHManagerRuntime/History/GenerationHistoryQuery.swift` | runtime/data/activation 列表与角色 | `GenerationHistoryQueryTests.swift` | T50 |
| `Sources/DSHManagerRuntime/History/BackupHistoryQuery.swift` | 备份列表、范围、完整性、资格 | `BackupHistoryQueryTests.swift` | T50 |
| `Sources/DSHManagerRuntime/History/TransactionHistoryQuery.swift` | 更新/回滚/恢复历史与诊断 | `TransactionHistoryQueryTests.swift` | T50 |
| `Sources/DSHManagerRuntime/History/StorageUsageCalculator.swift` | runtime/data/backup/cache 用量 | `StorageUsageCalculatorTests.swift` | 缺失来源不补 0 |
| `Sources/DSHManagerRuntime/History/SafeDeletionPlanner.swift` | 实例/generation/backup 删除前置检查 | `SafeDeletionPlannerTests.swift` | 活动引用一律拒绝 |

### WS12 测试基础设施与 dsh-smoke

| 源码路径 | 职责 | 测试/验收 | 完成标准 |
|---|---|---|---|
| `Tests/Support/TemporaryRoot.swift` | 唯一 0700 根、teardown、哈希 | 全部集成 | 不触碰真实 home |
| `Tests/Support/LoopbackFixtureServer.swift` | 动态端口 Registry/Auth/API fixture | T01–T17 | 仅监听 127.0.0.1 |
| `Tests/Support/SyntheticPackumentFactory.swift` | 运行时生成版本/tag/SRI/tarball | T01–T10 | 无当前 npm 映射常量 |
| `Tests/Support/FakeDSHProcess.swift` | 就绪日志、401/303、子进程、忽略 SIGTERM | T15–T26/T37 | 不冒充真实 DSH |
| `Tests/Support/FakeClock.swift` | TTL、10 秒停止、观察窗口 | 状态机/进程 | 生产常量不缩短 |
| `Tests/Support/FaultInjector.swift` | ENOSPC、rename 前后、脚本/备份/进程故障 | FI01–FI15 | 每个边界可复现 |
| `Tests/Support/SecretCanary.swift` | token/Cookie/key/grant canary | T34 | 扫描不回显秘密 |
| `Tests/Support/TestKeychain.swift` | 隔离 service/account 与清理 | Keychain 集成 | 不读写用户真实项 |
| `Sources/dsh-smoke/main.swift` | 子命令入口、JSONL、退出码 | T36/T46 | 非交互、可脚本化 |
| `Sources/dsh-smoke/TestCatalog.swift` | T01–T55 与 M/E 映射 | T36 | ID 唯一无缺失 |
| `Sources/dsh-smoke/RegistryCommand.swift` | Live 动态解析证据 | M01 | 不写死版本 |
| `Sources/dsh-smoke/InstallCommand.swift` | 隔离安装/故障注入 | T06–T10 | 输出 lock/script/native inventory |
| `Sources/dsh-smoke/LifecycleCommand.swift` | 进程/崩溃/adopt 场景 | T23/T37 | PID/PGID/退出证据完整 |
| `Sources/dsh-smoke/AuthCommand.swift` | 认证/健康/Web 场景 | T15–T17/T42 | 脱敏 Cookie 存在性 |
| `Sources/dsh-smoke/UpdateCommand.swift` | 更新/回滚/data generation | T24–T28/T49 | 阶段序列与 current 证据 |
| `Sources/dsh-smoke/EvidenceCommand.swift` | 汇总 manifest、环境、哈希、扫描 | 全部 | 证据目录 0700/0600 |
| `Sources/dsh-smoke/RedactionScanCommand.swift` | 文件/ZIP 清单秘密扫描 | T34 | 只输出规则 ID/命中数 |
| `Sources/dsh-smoke/SelfUpdateCommand.swift` | 后续 T30，MVP catalog 标记 post-MVP | T30 | 不进入 MVP 门禁 |

### WS13 打包、签名、CI 与 DMG

| 源码/配置路径 | 职责 | 测试/验收 | 完成标准 |
|---|---|---|---|
| `Scripts/generate-icon.sh` | PNG→icns，CLT 工具 | T36/T44 | Finder 图标正确 |
| `Scripts/sign-app.sh` | helper→主 app→嵌套 bundle 逐个签名 | T31 | 不用 `--deep --sign` 作为生产策略 |
| `Scripts/notarize-app.sh` | ZIP notarytool、staple、spctl | T31/M07 | Accepted 且 staple validate |
| `Scripts/create-dmg.sh` | 只读 UDZO、Applications 链接、签名/公证 | T31/M07 | hdiutil verify 通过 |
| `Scripts/generate-sbom.sh` | CycloneDX/SPDX、工具版本 | T46 | production 不接受 incomplete |
| `Scripts/generate-provenance.sh` | commit/run/工具链/候选源与最终 hash | T33/T46 | 两类 hash 分开 |
| `.github/workflows/pr.yml` | fork 仅 hosted， 同仓库才可 self-hosted，G0/G1/T36 | T33/T55 | 无发布 secret/权限 |
| `.github/workflows/candidate.yml` | 受保护候选构建、attestation、SBOM | T33 | 产物绑定 commit/run/attempt |
| `.github/workflows/publish.yml` | 人工审批、`actions: read`、重新签名、最终 attestation | T33/M08 | 未审批/源被替换即失败 |
| `README.md` | 本机安装、显式替换 app、真实验收说明 | T46/T48 | 中英文术语一致 |
| `README.zh-CN.md` | 中文用户文档 | T46 | 所有主流程终端无关 |
| `CHANGELOG.md` | Manager 自身版本记录 | T46 | 不混入 DSH 渠道映射 |

### WS14 真实安装、异常恢复与视觉 QA

| 验收路径/证据 | 职责 | 对应测试 | 完成标准 |
|---|---|---|---|
| `artifacts/acceptance/<run-id>/environment.txt` | M4/macOS/Swift/SDK/app/DMG 证据 | M01–M08 | 每次运行重新采集 |
| `artifacts/acceptance/<run-id>/live-resolved.json` | 动态 Registry/Node/指南快照 | T01/T02/T47 | 不回写产品常量 |
| `artifacts/acceptance/<run-id>/install/` | 真实 npm 安装、脚本、native inventory、smoke | T06–T10/T53 | 干净账户真实 DSH |
| `artifacts/acceptance/<run-id>/multi-instance/` | A/B 实例、共享根锁、切换、停止隔离 | T18–T23/T40/T41/T55 | 无串扰/误杀 |
| `artifacts/acceptance/<run-id>/recovery/` | Manager 崩溃 adopt、broker/DSH 崩溃、journal 崩溃点 | T26/T37/T49；F01–F47 | 不重复 spawn、不覆盖数据 |
| `artifacts/acceptance/<run-id>/visual/light/`、`dark/` | 六页面、菜单栏、Web 外壳、状态矩阵 | T44/M06 | 深浅色/焦点/长文本齐全 |
| `artifacts/acceptance/<run-id>/accessibility/` | VoiceOver、键盘、Reduced Motion、动态字号 | T35/T45/M06 | 人工签字 |
| `artifacts/acceptance/<run-id>/release/` | app/DMG/ZIP/SBOM/provenance/公证 | T31–T33/T46/M07–M08 | 最终字节与 attestation 一致 |
| `artifacts/acceptance/<run-id>/secret-scan.json` | 日志、诊断、截图文案、证据扫描 | T34 | 零命中 |

## 4. 分阶段门禁

### G0：工程可编译

- WS00/WS01 完成，三个 product 可构建，T36 的架构/plist/privacy/entitlements 检查通过。
- Core 单元测试通过；EventBus、semver、状态机、配置 schema 无 P0 失败。

### G1：隔离集成可运行

- WS02–WS05、WS11、WS12 完成；fake DSH 覆盖启动、停止、崩溃、detach/adopt、303 健康、Web 重连。
- npm 两阶段安装在合成 alias/peer/optional/bundled/bin/script 语料上与 npm 对照通过。
- 共享根与 Manager 单实例跨进程测试通过。

### G2：真实 DSH 产品闭环

- WS06–WS10 完成；M01–M06 在真实 Registry/Node/DSH 上通过。
- 至少两个真实实例、两个精确版本/Node（按动态 engines 决定），验证多实例隔离、多版本共存与版本切换；完成一次成功更新、一次切换后失败回滚、一次备份恢复。
- 新 data generation 写入 canary 后回滚，旧数据哈希不变且新数据可导出。
- 无终端完成首次安装、启动、停止、打开 Web、更新、日志诊断和回滚。

### G3：可分发

- WS13/WS14 完成；arm64 `.app`、DMG、ZIP、SBOM、provenance、SHA-256 齐全。
- Developer ID、Hardened Runtime、app/DMG 公证并 staple，`spctl`/`hdiutil`/`codesign` 全通过。
- 干净 macOS 用户/VM 首次下载、拖拽、启动、真实 DSH 原生 smoke 通过。
- 候选源清单 hash 与最终 ZIP/DMG hash/attestation 分别校验；T30 不属于 MVP。

## 5. 实现阶段阻塞项

| 阻塞 | 影响范围 | 解除条件 | 负责人 |
|---|---|---|---|
| 当前无 `Package.swift`/源码/Git 元数据 | 所有构建与证据绑定 | 主 agent 确认版本控制策略并完成 WS00 | 主 agent |
| npm 离线 cache + `npm ci --ignore-scripts` + `npm rebuild` 尚未在动态 Node/npm 实测 | WS04、G1/G2 | WS03 spike 输出真实命令、退出码、依赖树对照和限制；失败则暂停安装实现 | 主 agent 优先 |
| 无完整 Xcode | XCUITest/Accessibility Inspector 自动化 | 用 ViewModel/AppKit harness + M06 人工验收；不得声称 XCUITest 通过 | QA |
| 无 Developer ID/公证凭据/受保护 Actions | production、G3 | 配置证书、notary profile、production environment、ARM64 runner | 发布负责人 |
| 无 `Tools/ci-keychain` | production 签名 | 实现 FD 密码读取、search list 恢复、失败清理并通过 T33 | WS13 |
| 真实 DSH 动态版本行为未运行 | 安装、健康、迁移、Web | M01–M05 使用动态解析版本完成；发现差异先更新契约 | 主 agent |
| APFS clone/COW 与系统浏览器认证行为需真机验证 | data generation、Web 打开 | M4 干净账户验证 clone 失败回退 copy、系统浏览器能完成官方认证 | WS06/WS10 |
| App Sandbox 不存在 | 任意代码隔离 | 已裁决为同用户受信任代码；落实披露/同意/秘密不注入/审计，不等待沙箱 | 主 agent |
| 官方无任务查询/准入 API | busy/自动激活 | 已裁决 MVP unknown；不阻塞 MVP，阻塞未来 idle/busy 自动化 | 产品/主 agent |

## 6. 主 agent 优先完成的关键路径

1. **先做 WS00 + WS01**：固定 target 图、模型和状态机；所有 agent 共享同一份端口，避免并行返工。
2. **立即做 WS03 真实 spike**：动态读取 Registry/Node，验证 npm 两阶段安装、脚本审计、native addon 签名和 `dsh --version/--help`。这是 G2 的最高技术风险。
3. **随后打通 WS02→WS05 纵向切片**：临时根 → 锁 → fake/真实 DSH → 303 健康 → Manager 崩溃 adopt → Keychain token 重连。
4. **再完成 WS06 纵向切片**：真实旧版本 → READY 新 generation → 停止 → 加密备份 → 新 data generation → smoke → 单 current 切换 → 健康失败 → 原子回滚并保留新数据。
5. **在 G2 前完成 WS08/WS09/WS10 最小 UI**：至少真实完成新建、启动、停止、打开 Web、更新确认、维护历史、日志导出，不以静态 mock 代替。
6. **最后做 WS13 production**：只有 G2 真实安装/回滚通过后才投入签名公证；避免给错误 bundle 做不可逆发布工作。
7. **每个 Wave 合并门禁**：主 agent 运行 `Scripts/run-tests.sh`、串行集成、`dsh-smoke selftest/catalog`、bundle assembly，并更新本计划阻塞表。

## 7. 完成定义

一个 workstream 只有同时满足以下条件才可标记完成：

- 表中每个文件存在且职责单一，无跨 workstream 越权修改。
- 对应测试文件存在并在 G0/G1/G2 的适用门禁 `PASS`；`BLOCKED`/`SKIPPED` 不算完成。
- 无硬编码 npm/Node/Desktop 版本或渠道映射，无秘密进入日志/诊断/证据。
- UI workstream 提供深浅色、焦点、长文本、VoiceOver 标签和 Reduced Motion 证据。
- 涉及进程/锁/事务的 workstream 提供崩溃恢复与二次启动证据。
- 涉及安装/回滚的 workstream 提供真实 DSH 证据，不用 fake helper 代替 Live 验收。
- 涉及发布的 workstream 提供最终 ZIP/DMG hash、attestation、签名/公证结果和干净账户 smoke。
- 主 agent 已合并并通过集成门禁，未关闭 P0 为零。
