# DSH Manager 独立工程审计

2026-12-02。审查对象为本次交接的应用组合根、运行时、helper、存储、测试和发行脚本。结论来自生产调用链、测试断言及本机已有验收记录。审计没有启动、停止用户实例或上传发布。

**交付判断**　安装身份、进程核验、独立数据世代和切换日志都有实际实现。初审时，图形恢复备份、第一次升级后切回初版，以及带备份删除，都能在应用入口遇到现有底层测试覆盖不到的故障。真实 DSH 能在受管目录运行，与用户能从图形界面安全地完成这些操作，需要各自的证据。上述入口已修订。已核验备份恢复独立持久化意图、真实切换后强杀与新进程重开，而且恢复前为停止的实例没有被登录自启立即唤醒。仍需区分这一覆盖到的崩溃窗口、完整 Xcode 测试结果和正式签名分发验收。

## 一、规模与重复量

物理有效行按非空、非整行注释统计。XCTest 树中有 256 个以 test 开头的方法声明，另有 79 个 Swift Testing 的 @Test 声明。生产含 app、helper 和 CArchive 桥。工具、测试与工作流独立计数。排除文档、图标、依赖包、产物和验收输出。

| 范围 | 文件 | 有效行 |
|---|---:|---:|
| App | 11 | 1,494 |
| Core | 31 | 3,281 |
| Runtime | 54 | 10,504 |
| Storage | 18 | 3,547 |
| Platform | 9 | 1,536 |
| UI | 36 | 6,833 |
| Helper | 9 | 1,641 |
| CArchive | 2 | 40 |
| **生产合计** | **170** | **28,876** |
| Swift 测试与夹具 | 108 | 11,051 |
| dsh-smoke | 12 | 3,221 |
| 快照与原生入口验收工具 | 5 | 650 |
| 构建、打包与验收脚本 | 19 | 600 |
| Actions 与 Package.swift | 4 | 229 |

生产 Swift 中有 **244 行**落入跨文件相同的连续十行窗口，涉及 **19 个文件**，占 **28,836 行的 0.85%**。分子计入重复双方，对重叠窗口取行位置并集。它给出可观察的字面重复范围。改名、不同排版和语义相同的不同实现均可能漏计，而协议字段的重复又可能合理。不能由这个比例推导可删除行数或整体冗余比例。

初审可明确量化且已经复核的精简有两处。两个只断言 true 或同类型自比的 PlaceholderTests.swift 已移除，合计 **5 个有效行**。原 UIFakeServices.swift 与快照工具 Fakes.swift 从第 6 行到第 255 行逐行相同，即 **250 个物理行、231 个有效行**。现两个 target 引用同一份夹具，测试专有的 uiTestLineageNode 留在 UIViewModelTests。swift package describe 确认两个 target 均列出了对应源文件。保守计，至少 **236 个非生产有效行**已不必再独立维护；不包含 import 调整、菜单栏状态投影合并或其他语义重复。另有 Platform、Runtime 和 UI 各一个从未承载业务行为的单行 Placeholder 声明已经移除，合计 **3 个生产有效行**。未核实剩余生产实现中可以直接无损删除的具体数目。

在仓库根目录执行文末的只读命令可复算。带尾注的代码行、Swift 字符串中的物理行和条件编译指令计入，脚本 shebang 剔除。符号链接不另计一份源码。当前 Swift 源码没有独立的块注释段。行数随修复变化，以计数快照为界。

## 二、架构与重复抽象

- **进程边界有用途。** ProcessSupervisor 负责控制，独立的 DSHNodeHelper 持有子进程、控制 socket 和写锁。Manager 退出后 DSH 能继续受保护地运行；重新打开时可凭进程身份接管。这个边界有可观察的产品价值。
- **实例状态投影已合并。** 初审时菜单栏与主窗口各自探测健康、计算状态，并都将更新写为 idle。已复核两个入口现在调用 LiveInstanceStateReader.projection；按实例读取最近事务阶段，并写入 updateCoordinator 来源标识。菜单栏仍可传入本次 launch 的退出事件。共享实现消除了两套判断继续分歧的风险。
- **恢复接口过宽。** RecoveryDSHInstaller 为满足 DSHInstalling 编写了三个必然抛错的方法。恢复实际使用 smoke 与隔离失败世代的能力。拆小这个协议可从类型层排除恢复时意外触发安装。
- **跨进程协议值得维持同一份契约。** HelperControlClient.swift 与 BrokerProtocol.swift 各定义命令、字段和校验。ProcessIdentityInspector.swift 与 helper 的 ProcessIdentity.swift 各处理进程身份。报文字段可共享或做固定样本互测，活进程身份仍需要两端核实。ProcessSupervisor 与 UpdateCoordinator 各约千行，优先划分已有职责比按长度拆文件更容易验证。
- **验收工具重复构造业务图。** LiveCommand 自建初装实例及运行时依赖，曾绕开 App 的实例路由。即使 CLI 使用真实 DSH，App 连线错误仍可完全漏过。

## 三、与 PRODUCT.md 最初定位的对应关系

| 产品承诺 | 正常入口与边界 |
|---|---|
| 原生、免终端管理官方 DSH | SwiftUI 管理窗口与菜单栏连接 AppKit 和本地服务。生产注册表解析官方包，Node/npm 在受管目录运行。仓库无需包含上游业务源码。 |
| 能识别真实状态并诊断 | 进程回执、健康探针与脱敏日志都有实现。任务证据明确为 unknown。菜单栏与主窗口现共用状态投影并读取最近事务阶段。环境仍无法确证上游任务是否正在运行。 |
| 多版本、备份及可验证回滚 | 安装、克隆、切换和恢复在运行时中都有实现。首次历史回滚、跨实例归属和图形恢复需另外检验，见下节。 |
| 自动更新不擅自停任务 | AutomaticUpdateService.checkOnce 自动推进至准备阶段。激活需显式确认。通知现在区分发现候选和实际到达 READY。新脚本集需要新授权，后台缺少交互审阅时无法保证每个版本都能自动到 READY。 |
| 接近独立桌面应用的 Web 窗口 | CurrentLaunchStartupEvidence.openWeb 核验本批次认证入口；SystemBrowserOpener 交给系统默认浏览器。README 已说明此行为。源码中未见 Manager 管理的专用 Web 窗口。 |
| 可分发的 ARM64 应用、DMG 和发行流程 | 脚本能组装应用、生成 DMG 和校验签名。Manager 自更新走独立目录与 bundle 校验。ad-hoc 验签、Developer ID 公证和干净 Mac 的 Gatekeeper 验证分别需要相应证据。 |

## 四、进程、隔离、更新与回滚的可靠性

ProcessSupervisor.validateReceipt 检查同次 launch、activation、runtime/data 世代、boot、进程开始时间、PID/PGID/SID、路径和签名散列。StopController.validateGroup 在发送信号前复核进程组。控制 socket 校验属主及权限。BrokerRuntime.init 在 helper 生命周期持有配置目录与当前数据目录的写锁。DataGenerationPreparer.prepare 检查所有权，克隆数据并核对源指纹。ActivationSwitcher 检查前后指针，事务记录切换意图和结果。无法断定副作用时，可以进入人工恢复。恢复先前运行的旧版还有 smoke、重新启动和本次 launch 的 HTTP 303/Cookie 证据链。

高表示核心流程受阻或可能擅自改变原运行状态，中表示特定功能失效、状态误导或故障成本增加。

| 严重性 | 初审发现 | 证据与复验要求 |
|---|---|---|
| 高，已修并验证一个实际中断窗口 | 初审的备份恢复在切换指针到健康通过之间缺少持久记录；Manager 被终止时无法自动判断下一步。 | RestoreCoordinator 在切换前保存带 restoredBackupID 的事务，RecoveryCoordinator 在重开时交给 reconcileInterrupted 核对指针、世代、进程与健康。独立验收进程在观察到新指针后确实收到 SIGKILL，新进程从真实持久数据恢复旧指针，旧版保持停止，两个备份通过验证，两个 home 中的标记逐字节吻合，活动恢复记录归零。开启 autoStart 仍保持停止。另一处“回滚指针已改而元数据未写”的窗口使用构造磁盘状态复验。六个服务级分支单独通过。没有模拟物理断电或文件系统损坏。[强杀与重开脚本](../Scripts/run-native-restore.sh) · [数据与元数据断言](../Tools/native-restore/Restore.swift) |
| 高 | 第一次更新后切回初装版本，旧路由只到更新事务的目标里找 activation；初装没有这种事务。另有多个 coordinator 查询共享归档，可能取错所属实例。 | 已复核 CompositionRoot 改按 archive.transaction 的 instanceID 与 GenerationStore.activation 的 instanceID 选择 coordinator。原生应用视图模型验收已从初次安装所得 activation 更新并切回；本轮沿用专用根已有的初装记录。两个实例同时运行的独立性由真实 live 场景另验，不能据此推定实际运行过所有跨实例路由组合。 |
| 高 | RestoreConfirmationSheet 要求 smoke，原组合根把没有 smoke 回调的 BackupManager 交给 MaintenanceViewModel.restore，点击即得到 backup.smoke_unavailable。 | 已复核 CompositionRoot 现在将 RestoreCoordinator 暴露为 backups；其 restore 先让 Storage 解密到新世代，再 smoke、切换、启动及观测健康，向 UI 返回含 activationID、smokePassed 的结果。MaintenanceViewModel 实测在两个 home 中各放一个标记文件，逐字节核对恢复后的旧内容和先前世代的新内容，还验证运行时再次恢复遭拒、进程身份未变、真实 HTTP 303 与 Cookie。该轮使用系统钥匙串，程序直接调用确认框所用视图模型。[恢复事件](evidence/restore.jsonl) |
| 高 | 停机、备份或准备数据时中断，是否需要恢复原运行状态仅存在 Session.resumeOldActivation；重开时 RecoveryCoordinator.resumeOld 可能启动原本已停止的实例。 | 已复核 UpdateCoordinator 在进入 stopping 前记录可选 wasRunningBeforeStop。RecoveryCoordinator 仅在明确为 true 时恢复旧进程；旧日志缺字段时，切换后回退要求人工介入，切换前保留旧指针且不擅自启动。未见覆盖每个断电窗口的实机证据。 |
| 高，旧 READY 已失效处理 | 用户先准备更新，随后恢复备份，当前 activation 和写入进程都换了。若仍按旧确认执行，可能停掉刚恢复的进程。 | UpdateCoordinator.performInstall 在进入 preflight 和停机之前调用 verifiedUpdateSource，核对实例记录、current 指针与当前进程的运行时/数据世代。来源一致但与旧事务起点不同，旧 READY 被归档为 IDLE，返回 update.source_changed。重新准备相同候选使用新的事务与恢复后的 activation；离线夹具实际通过，原 launch 保持不变。若记录与进程身份相互矛盾，该操作抛出需要恢复的错误。[回归断言](../Tests/DSHManagerRuntimeTests/UpdateCoordinatorTests.swift) |
| 中 | 先检查一次更新，再次检查或点准备，可能请求状态机从 UPDATE_AVAILABLE 再次进入同一阶段。 | 已复核 UpdateCoordinator.check 在无活跃事务时总是从新的 checking 评估候选，原来的重复转移已消除。仍可用连续两次检查、切换渠道再 prepare 测试 App 层调用顺序。 |
| 中 | “导出备份后删除”原先将请求交给未注入 backupManager 的 InstanceStore，直接发生 backup.unavailable。 | 已复核 AppViewModel.delete 经生产注入的 InstanceDeletionService 校验进程、事务和备份后才 tombstone；BackupCoordinator.updateScope 含两个 home。普通 tombstone 另有写锁。 |
| 中 | 更新后备份从当前数据世代读取，而 AppBackupSizing 原按实例初建 home 估算；当前数据增长后可能在停机后才发现容量不足。 | 已复核 AppBackupSizing 改从 currentActivation 对应的数据世代取两个 home，与 BackupManager.collectSources 一致。即使取对路径，可用空间从探测到实际写入之间仍会变动。 |
| 中 | 退出对话框点“取消”时，原 delegate 给所有分支同一个肯定回调，异步对话框使用同步取消返回值。 | 已复核 ApplicationDelegate.applicationShouldTerminate 改为 terminateLater，完成回调传递布尔决定。检查取消取得 false 且没有 stop/detach，保持运行取得 true。 |

附带问题：LiveInstanceCreationCoordinator.create 先写目录、创建实例，再执行安装，失败主要隔离已发布 runtime。初审时早期失败可留下没有当前 activation 的实例。已复核出错分支现用 discardUnactivatedDraft，在锁内比较 revision 并验证仍未激活才做 tombstone，保留原数据。测试新增失败草稿与并发变化的断言。维护与版本页面曾用无条件 defer 立即覆盖 failed 操作状态，复核树里这十二处已移除。退出取消分支的 XCTest 现在检查最终回复值。本机实际点击及多轮故障恢复仍独立于这些源码修复。

## 五、测试究竟验证了什么

| 证据 | 实际支持的判断 | 边界 |
|---|---|---|
| Scripts/run-tests.sh 和 dsh-smoke selftest | run_logged 传播命令退出码。七个自测含原子写、锁竞争、事件总线及选取的服务夹具。 | 本机明确跳过需要完整 Xcode 的 XCTest。测试 ID、声明数量及 CI 配置均不表示某次作业通过。 |
| BrokerFakeChildTests 与 Scripts/test-broker-writer-lock.py | 实际 helper、子进程、独立进程竞争和 OS 写锁可验证环境过滤、后代退出、共享根竞争。 | 测试子进程覆盖 OS 边界，真实 DSH 的认证与运行要看 live。 |
| helper 在小线程池中的退出与接管 | GitHub 候选门禁在等待 helper 退出时超时，本地严格协作线程池可复现。修复将长时间 accept 放到 GCD 队列，helper 管道及控制 socket I/O 和客户端连接、命令、日志读取经 withBlockingIO 移出 Swift 协作执行器。客户端关闭时先 shutdown 以唤醒读者，随会话释放再关闭描述符。本地严格模式下写锁门禁和八项 helper 行为检查通过，覆盖后代退出、脱离与接管、日志重放、优雅停机及显式强停界限。[阻塞 I/O 实现](../Sources/DSHManagerCore/Ports/BlockingIO.swift) · [严格模式门禁](../Scripts/run-tests.sh) | 新客户端用例单独断言空闲日志订阅期间第二条控制连接能查询同一 launch，关闭后读任务返回。该用例与前述八项分开计数。[客户端回归](../Tests/DSHManagerRuntimeTests/ProcessHelperControlClientTests.swift) |
| helper 日志积压与帧长 | ControlServer.streamLogs 保留 256 条的初始快照；若合并编码后超过单帧 64 KiB，则先确认订阅、逐条重放，随后按序号接入实时流。客户端与服务端的帧长都按负载字节数计，末尾换行另算。夹具确认 helper 已脱离后才触发 400 行突发写入，每行超过一次 4 KiB 管道读取；写完标记出现后检查淘汰和 256 条有序重放，若末行标识尚未出现则按连续序号读取后续帧；协议测试另检验恰满 64 KiB 的请求。[日志回归](../Tests/DSHManagerRuntimeTests/BrokerLogChannelTests.swift) · [协议边界](../Tests/DSHManagerRuntimeTests/BrokerProtocolTests.swift) | 环容量固定，长时间断连时只能重放尚未淘汰的日志。该修复改变传输边界，不扩大脱敏规则或日志保留范围。 |
| UpdateRollbackTests 与 RecoveryCoordinatorTests | 断言旧 activation、保留新数据、未完成切换意图阻止提交。桩可重复制造故障窗口。 | 健康探针与安装器替身不能验证真实 npm 或上游 Web 行为。 |
| dsh-smoke update 与 live | update 合成发行并主动推进状态；live 使用真实包，核查 PID/端口/home，接管进程，写入数据标记来区分新旧世代。 | 各轮必须各看终态和断言，不能从失败轮次拼成功。live 绕开 App 服务路由，未操作维护页恢复与删除按钮。 |
| AppCompositionRootTests、AppLifecycleTests、UISurfaceContractTests | 验证构图、事件归属、退出决策及状态标签。 | 空目录构图通过也可能把要求 smoke 的按钮连到不支持 smoke 的服务。离屏快照与文案断言不能验收实际键盘、VoiceOver 或窗口行为。 |

已读取同一轮真实 DSH 记录。0.2.3-alpha.3 切换到 0.2.2-rc.5、初始进程的 detach/adopt、两实例隔离、显式历史回滚及注入切换后健康证据缺失的回退，均有 PASS 事件及终态 live-summary。该轮 reusedReady 为 true，本轮执行 stage 为零，事务历史共一次 STAGING_INSTALL。已核对本机另一独立运行从无 READY 开始，reusedReady 为 false，stageCallsThisRun 为 1，也到达 live-summary PASS。两轮覆盖重新准备和沿用已有事务两种行为。[READY 重试原始事件](evidence/live-ready-retry.jsonl) · [从无 READY 开始的事件](evidence/live-fresh-stage.jsonl)

生产签名环境也影响测试可信度。SecurityKeychainBackend 现在读取自身 entitlement，具备授权组或应用标识时选择 Data Protection，无授权的本地构建使用登录钥匙串。真实 DSH 工具使用内存钥匙串。本机另以 ad-hoc 测试应用从默认后端实际写入、读回和删除随机项目；交接记录记载旧默认模式报 -34018、修复后通过。[本机验收记录](ACCEPTANCE.md)

ManagerUpdateService 的本地自更新记录使用 1.0.0 与 2.0.0 的应用夹具，验证替换、保留旧包、DSH 数据不变，以及七种负例（含收据写入出错后的回退）。生产签名主体连续性还取决于已安装程序的签名模式；ad-hoc 路径没有相同 Team ID 的身份保证。[自更新事件](evidence/manager-self-update.jsonl)

独立审计未重跑上游下载、GitHub Actions、公证或 clean Mac。

**现存维护成本（中）**。GenerationStore.scanGenerationRecords 枚举全局目录，先用 GenerationManifestCodec.readRuntime 校验每份清单及其文件，再过滤 instanceID。一次实例版本列表读取会受其他实例的校验耗时和损坏文件影响。可先用按实例归属的轻量索引进行定位，对所选实例保留完整校验；当前缺少多实例大树的延迟基准。DSHInstaller.publish 把暂存世代复制到正式目录并返回，成功路径保留本次 staging 工作区。反复准备多个版本会积累逻辑文件量，APFS 共享块意味着不能把目录逻辑大小直接换算为实际可回收磁盘。清理设计须区分已提交、进行中及仍需诊断的工作区。

## 六、上游变化后的维护成本

| 上游变化 | 影响与源码位置 | 最小复验 |
|---|---|---|
| dist-tag 指向新版本 | 低。Registry 动态解析精确版本与完整性，普通 tag 移动无需修改 Swift。 | 核对新旧候选与已安装 activation 的身份。 |
| 包布局、Node engines、bin、原生依赖、生命周期脚本变化 | 中至高。涉及 RegistryCandidateMapper、LockfileResolver、DSHInstaller、签名清单与新授权。InstallerSmokeRunner 已改为去除首尾空白后完整匹配精确版本。若上游改变输出格式，需要用真实样本更新解析规则。 | 隔离安装新包，按完整版本核查输出，再验 scripts、原生加载和真实 Web 启动。 |
| ready 行、令牌、重定向、Cookie 或探针变化 | 高。ReadyURLParser、HealthProbe、Web 移交、安装 smoke 和 live 均依赖这些约定。实际活着的进程可能失去就绪资格。 | 检查新旧版真实日志、有效和无效令牌、静态页面、上一 launch 的旧证据。 |
| 升级指南措辞、路径或数据布局变化 | 高。UpgradeGuideReader 匹配文件路径和中英文关键词，兼容报告固定设置 isCompatible 为 true。文字筛查无法证明用户数据可逆。 | 用旧版写入会话、附件、Profile，执行真实迁移，回到旧 activation 核查内容，并验证新数据仍保留。 |
| 新增任务状态/准入接口 | 中至高。UnsupportedTaskActivityProbe 与 UpdatePreflight 当前明确期望 unsupported。 | 验证任务证据覆盖、过期及检查到停止之间的竞争，再改变自动化行为。 |

优先保留一条走打包应用服务入口的回归场景：初装、升级、选回初装 activation，同时核对第二实例的进程和数据。再从恢复按钮恢复带已知标记的备份，并检查一次拒绝操作后的错误反馈。这两条回归能覆盖本次发现的入口断层。

Tools/native-onboarding/Onboarding.swift 通过生产 CompositionRoot 和 AppViewModel 驱动脚本审阅对话框、版本准备、激活与历史选择。记录显示同次运行完成精确版本重试、一次脚本审阅、READY、切换及选回初始 activation，使用内存钥匙串，并复用该专用根曾经完成的初装。随后另一轮在全新目录从初装开始，经两次脚本审阅、激活、选回首个 activation 和停止完成整套流程。系统钥匙串及备份恢复有单独的真实验收。[从空目录开始](evidence/native-onboarding.jsonl) · [复用专用初装](evidence/native-exact-history.jsonl)

## 复算命令

```sh
python3 - <<'PY'
from collections import defaultdict
from pathlib import Path
import re

extensions = {'.swift', '.sh', '.py', '.h', '.modulemap', '.yml', '.yaml'}
groups = defaultdict(list)
for folder in ['Sources', 'Tests', 'Tools', 'Scripts', '.github']:
    for path in sorted(Path(folder).rglob('*')):
        if path.is_symlink() or path.suffix not in extensions:
            continue
        group = path.parts[1] if folder == 'Sources' else folder
        groups[group].append(path)
groups['SwiftPM'] = [Path('Package.swift')]

windows = defaultdict(list)
swift_lines = 0
for group, paths in sorted(groups.items()):
    total = 0
    for path in paths:
        prefix = '#' if path.suffix in {'.py', '.sh', '.yml', '.yaml'} else '//'
        lines = [row.strip() for row in path.read_text().splitlines()
                 if row.strip() and not row.lstrip().startswith(prefix)]
        total += len(lines)
        if path.suffix == '.swift' and path.parts[0] == 'Sources' and group != 'dsh-smoke':
            swift_lines += len(lines)
            for i in range(len(lines) - 9):
                windows[tuple(lines[i:i + 10])].append((path, i))
    print(group, len(paths), total)

positions = defaultdict(set)
for occurrences in windows.values():
    if len({path for path, _ in occurrences}) > 1:
        for path, start in occurrences:
            positions[path].update(range(start, start + 10))
print('dup', sum(map(len, positions.values())), len(positions), swift_lines)
test_files = [path.read_text() for path in groups['Tests']]
print('SwiftTesting', sum(len(re.findall(r'^\s*@Test\b', t, re.M)) for t in test_files))
print('test declarations', sum(len(re.findall(r'^\s*func test\w+\(', t, re.M)) for t in test_files))
PY
```
