# DSH Manager 测试策略与可执行验收计划

- 文档日期：2026-12-02
- 适用产品：macOS Apple Silicon 原生 DSH Manager
- 需求基线：`PRODUCT.md`
- 安全与架构基线：`docs/DSH-AUDIT.md`
- 状态：**实施前测试契约**。本文定义测试、门禁与证据；不代表当前工作区已有实现或任何测试已经通过。

## 0. 测试原则与硬约束

1. **动态事实动态取**：npm dist-tag、精确版本、`engines`、family 依赖、tarball URL、SRI、平台可选依赖、升级指南和 Desktop feed 都必须来自运行时响应或本地 fixture。产品代码、测试期望和证据清单不得包含“当前 npm 映射”常量。测试里的合成版本只用于验证算法，不能成为产品安装依据。
2. **确定性测试不访问公网**：Registry、认证、进程与更新故障均由 loopback fixture、测试 helper 和故障注入器产生。真实 Registry/真实 DSH 只进入本文标记的 Live/Manual 门禁。
3. **fail closed**：SRI、family、Node semver、平台、来源、解包、认证或备份校验失败时，不发布新 generation、不切换 current、不报告健康。
4. **真实状态**：端口开放、静态资源 200、进程存在、窗口打开都不能单独证明 ready；进度百分比必须来自真实字节或明确显示为不确定进度。
5. **测试隔离**：自动化测试只能使用临时根目录、临时 home、临时 cache、临时 Keychain service/account 和动态 loopback 端口；禁止读取或修改用户真实的 `~/.dsh`、`~/.agents`、全局 npm 配置或真实凭据。
6. **不跳过 P0**：P0 用例失败、阻塞或未执行均阻止发布。`SKIPPED`、`BLOCKED` 不计为通过；环境不具备时保留阻塞记录，不得伪造通过证据。
7. **每个用例有 ID**：T01–T35 沿用审计报告编号，T36–T48 补齐产品能力，T49–T55 覆盖评审新增的数据 generation、历史协议、EventBus、配置 schema、动态签名、Web 边界和跨进程锁。所有测试显示名、harness JSONL、JUnit/xUnit 和人工证据必须包含同一个 ID。

## 1. 本机测试环境与门禁

### 1.1 已核验的本机基线

编写本文时实际检查到：

| 项目 | 值 |
|---|---|
| 设备 | Apple M4，`Mac16,10`，`arm64` |
| macOS | 27.2.1，build `26B131` |
| Swift | Apple Swift 6.2，`swift-driver 1.127.14.1` |
| 工具链 | Command Line Tools：`/Library/Developer/CommandLineTools` |
| macOS SDK | `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk` |
| 完整 Xcode | 不可用；不得把 `xcodebuild`/XCUITest 设为本机必需门禁 |
| Git | 编写本文时工作区不是 Git 仓库；证据以文件哈希、归档和运行 ID 绑定 |

后续每次运行仍须重新采集环境，不以上表替代运行证据。

### 1.2 四道门禁

| 门禁 | 范围 | 执行环境 | 通过条件 |
|---|---|---|---|
| G0 确定性自动化 | 单元、fixture、状态机、UI 状态、日志扫描 | 本机 CLT，`swift build` + `dsh-smoke selftest`；完整 Xcode 环境另跑 XCTest | T01–T05、T08–T10、T13–T22、T29、T34、T35 的自动部分、T39–T41、T43–T45、T47–T52、T54–T55 全部通过 |
| G1 隔离集成与 smoke | 进程组、安装、认证、更新/回滚故障注入 | 本机 CLT + 独立构建的 `dsh-smoke` | T06–T07、T11–T12、T15–T28、T36、T38、T40、T42、T49–T55 的集成部分全部通过 |
| G2 真实 DSH 验收 | 真实 Registry、真实 Node、真实 DSH、真实多实例 | Apple Silicon macOS，M01–M06 | 所有 Live/Manual 用例通过，证据完整且脱敏 |
| G3 分发门禁 | 签名、公证、DMG、Gatekeeper、Actions 审批 | 有签名凭据的受保护 macOS runner，M07–M08 | T30–T33、T46、T53 全项通过；T35 人工复核签字 |

G0/G1 可以在没有完整 Xcode 的机器上执行。G2 需要真实网络和真实 DSH 安装。G3 需要 Developer ID、公证凭据与受保护 CI；本机缺少这些条件时只能标记 `BLOCKED`，不能宣称产品可发布。

## 2. 测试工程契约与命令

### 2.1 建议的 SPM 测试边界

实现阶段应把纯逻辑、进程边界和 App 壳分开，使 `swift test` 不依赖完整 Xcode：

```text
Package.swift
Sources/
  DSHManagerCore/                 # 模型、semver、状态机、策略、错误
  DSHManagerStorage/              # 原子写、内核锁、备份、日志、journal
  DSHManagerRuntime/              # Registry、Node、安装、进程、健康、更新
  DSHManagerPlatform/             # Keychain、SMAppService、通知、系统诊断
  DSHManagerUI/                   # SwiftUI 页面、ViewModel、AppKit/WebKit
  DSHManagerApp/                  # @main、组合根、菜单栏与窗口
  DSHNodeHelper/                  # 受限 Node helper
  CArchive/                       # 系统 libarchive 安全解包边界
Tests/
  DSHManagerCoreTests/            # Swift Testing：模型、semver、状态机、脱敏
  DSHManagerStorageTests/         # XCTest/Swift Testing：原子写、锁、备份、日志
  DSHManagerRuntimeTests/         # Registry fixture、SRI、安装、进程、健康、更新
  DSHManagerAppTests/             # 组合根、菜单栏/窗口、端到端 macOS 集成
  Support/                        # 临时根、端口、时钟、Keychain、秘密扫描器
  Fixtures/                       # 合成 packument、tgz、fake DSH、fake feed
Tools/
  dsh-smoke/                      # 测试工具，不是 app 发布产品
```

`Package.swift` 必须声明 `.executable(name: "dsh-smoke", targets: ["dsh-smoke"])`，与 `DSHManager`、`DSHNodeHelper` 一样由 `swift build --product` 生成。测试 ID 必须出现在 `@Test("T03 ...")` 或 XCTest 显示名中。`dsh-smoke catalog --format json` 输出 T01–T55 的机器可读清单，CI 校验 ID 唯一且无缺失。

### 2.2 本机可执行入口

以下命令是后续工程必须满足的入口契约，不是当前已执行结果：

```bash
set -euo pipefail
# 在仓库根目录执行
: "${MACOSX_DEPLOYMENT_TARGET:?请按 Package.swift 的部署目标设置}"
TRIPLE="arm64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
EVIDENCE="$PWD/artifacts/tests/$RUN_ID"
mkdir -p "$EVIDENCE/attachments"

{
  sw_vers
  uname -m
  sysctl -n hw.model
  swift --version
  xcode-select -p
  xcrun --sdk macosx --show-sdk-path
  printf 'triple=%s\n' "$TRIPLE"
  shasum -a 256 Package.swift Package.resolved 2>/dev/null || true
} > "$EVIDENCE/environment.txt"

swift package resolve

# G0：完整确定性测试；并行只允许无共享资源的纯单元测试。
swift test --triple "$TRIPLE" --enable-code-coverage \
  --xunit-output "$EVIDENCE/swift-test.xml" \
  --attachments-path "$EVIDENCE/attachments" \
  --show-codecov-path | tee "$EVIDENCE/coverage-path.txt"

# G1：存储、运行时和 App 集成中的进程/端口/锁/更新测试必须串行。
swift test --triple "$TRIPLE" --no-parallel \
  --filter 'DSHManagerStorageTests|DSHManagerRuntimeTests|DSHManagerAppTests' \
  --xunit-output "$EVIDENCE/integration-test.xml" \
  --attachments-path "$EVIDENCE/attachments"

swift build -c release --triple "$TRIPLE" --product DSHManager
swift build -c release --triple "$TRIPLE" --product DSHNodeHelper
swift build -c release --triple "$TRIPLE" --product dsh-smoke
BIN_DIR="$(swift build -c release --triple "$TRIPLE" --product DSHManager --show-bin-path)"
HARNESS="$BIN_DIR/dsh-smoke"
test -x "$HARNESS"
"$HARNESS" selftest --output "$EVIDENCE/smoke-selftest.jsonl"
"$HARNESS" catalog --format json > "$EVIDENCE/test-catalog.json"
```

补充规则：

- Swift Testing 用于纯逻辑、属性/边界测试和 fixture 驱动测试；XCTest 用于子进程、退出码、信号、超时和需要异步期望的集成测试。
- 进程测试、端口测试、全局锁测试、Keychain 测试和更新事务测试使用唯一临时根并串行执行；不得依赖测试调度顺序。
- 每次运行生成 `runId`、UTC 时间、测试二进制 SHA-256、fixture hash 和命令退出码。任何非零退出都使对应门禁失败。
- 不用 `xcodebuild` 作为本机测试前置条件。需要 `.app` 的检查由可重复的 bundle assembly 脚本完成，并在 T36 中校验产物。
- 本文编写时工作区没有 `Package.swift` 或测试源码；实现者必须先建立上述 target，再把本文件中的场景落成用例。文档本身不声明构建成功。

## 3. 测试替身、本地 Registry fixture 与 smoke harness

### 3.1 本地 Registry fixture

`DSHManagerRuntimeTests` 中的 Registry fixture 启动仅监听 `127.0.0.1`、端口为 0 的 HTTP fixture。fixture 在每次运行时生成合成版本和 tag 映射，并至少提供：

| Fixture 能力 | 必须支持的行为 |
|---|---|
| dist-tags | 返回运行时生成的 `latest`、`next`、`alpha` 及一个任意名称 tag；两次响应可改变映射，用于证明 installed identity 不变 |
| packument | 返回每个精确版本的 `version`、`engines`、`dependencies`、`optionalDependencies`、`os/cpu`、`dist.tarball`、`dist.integrity`、`dist.shasum`、发布时间 |
| 条件请求 | 支持 `If-None-Match`/ETag 返回 304，以及 `If-Modified-Since`/Last-Modified |
| tarball | 提供由 fixture 生成的 `package/` tgz；可返回正确、截断、单字节篡改、错误 SRI、绝对路径、`..`、symlink/hardlink escape、FIFO、异常 mode |
| 错误注入 | 超时、连接重置、429/5xx、404、非法 JSON、缺字段、重复/冲突 SRI、错误 content type、错误 tarball host |
| 隔离来源 | 默认拒绝非允许 origin；测试通过显式依赖注入把 fixture 作为 transport，不增加产品隐藏环境变量后门 |
| Desktop feed | 单独的合成 feed，版本值与 npm fixture 无固定关系，验证两套渠道不互相映射 |

fixture 中的版本号、SRI 和映射均为测试数据，并在证据中标记 `synthetic: true`。真实渠道解析由 Live 验收动态获取，二者不得混用。

### 3.2 进程与系统替身

- **fake DSH helper**：可配置 stdout/stderr、就绪 URL 行、监听端口、退出码、信号处理、忽略 SIGTERM、启动延迟、子进程树、认证响应和健康观察失败。它只用于集成测试，不伪装成真实 DSH 验收。
- **fake clock**：控制 Registry TTL、启动超时、10 秒 Manager 停止宽限、健康观察窗口和退避，避免单元测试真实睡眠。
- **故障注入器**：在事务边界注入下载中断、ENOSPC、脚本失败、校验失败、rename 前后崩溃、进程不退出、备份损坏和恢复中断。
- **临时文件系统**：每个用例独立根目录；预置 0600/0644/0755 文件、只读目录、磁盘配额模拟和 inode/PID 复用场景。
- **Keychain 替身**：单元测试使用内存实现；真实 Keychain 仅在隔离 service/account 下做集成测试，结束后删除测试项。

### 3.3 `dsh-smoke` 可执行契约

harness 必须提供非交互、可脚本化、输出 JSONL 的子命令：

| 子命令 | 用途 | 最小输出 |
|---|---|---|
| `selftest` | 检查 fixture、临时根、端口、秘密扫描器和故障注入器可用 | 每项 ID、状态、耗时 |
| `catalog` | 输出 T01–T55 清单与门禁归属 | JSON 数组，无重复 ID |
| `registry resolve --channel <name>` | 对指定 Registry 动态解析渠道 | `channel`、`resolvedVersion`、`resolvedAt`、ETag、SRI、Node range |
| `install --release <resolved.json> --fault <name>` | 隔离安装并验证 | generation、lock hash、脚本清单、校验结果 |
| `lifecycle --scenario <name>` | 启动、停止、崩溃、信号与进程组场景 | PID/PGID、启动时间、退出码、信号、状态轨迹 |
| `auth --scenario <name>` | 认证与健康探测场景 | HTTP 状态、是否跟随重定向、脱敏后的 Cookie 存在性 |
| `update --from <generation> --to <release> --fault <name>` | 更新与回滚事务 | 每阶段事件、current 指针、备份 ID、最终状态 |
| `self-update --app <path> --feed <fixture>` | Manager 自更新隔离 | app 前后 hash、DSH/home 前后 hash |
| `live --root <path> --keep-root` | 真实双实例、真实更新与显式回滚 | 独立 PID/端口/home、更新阶段、回滚后的 current activation |
| `redaction-scan --input <path>` | 扫描日志与诊断包 | 命中数、规则 ID、文件哈希；不输出秘密原文 |
| `evidence --out <dir>` | 汇总本次运行证据 | manifest、测试结果、环境、哈希、阻断项 |

harness 的测试参数只能存在于测试可执行入口；生产 app 不得提供跳过 SRI、允许任意 Registry、信任任意镜像或关闭认证的环境变量。

## 4. 测试数据、秘密与清理

- 使用唯一 canary 字符串模拟启动 token、Cookie、Authorization、API key、grant 和 `.credentials.yaml` 内容。扫描器同时检查原始值、URL 编码值、base64 值和常见键值形式。
- 失败附件默认脱敏；原始凭据文件不得进入测试附件。需要验证权限时只记录 `stat` 结果和 SHA-256，不记录内容。
- 每个用例在 `defer`/tearDown 中终止自己启动的进程组，关闭 loopback server，删除临时根和测试 Keychain 项。清理失败本身记录为失败。
- 禁止使用 `pkill dsh`、按进程名批量 kill 或删除真实 home。进程测试只对记录的 PID/PGID 和启动身份发信号。
- 证据目录权限为 0700，默认文件为 0600；证据 manifest 记录每个附件的 SHA-256。

## 5. 测试目录与通过标准

层级缩写：`U`=Swift Testing 单元；`X`=XCTest；`I`=隔离集成；`S`=smoke harness；`L`=真实 Live/Manual。证据编号见第 10 节。

### 5.1 Registry、完整性与运行时（T01–T14）

| ID | 层级/门禁 | 执行场景与可判定的通过标准 | 证据 |
|---|---|---|---|
| T01 | U/I/L | 本地 fixture 两次改变 tag→精确版本映射，再执行一次 Live 动态解析。每次结果必须含 `channel`、`resolvedVersion`、`resolvedAt`、ETag/条件请求记录；tag 改变只产生候选更新，已安装 release identity、缓存键和 current 指针不变。不得在期望中断言任何当前 npm 版本。 | E01,E02,E08 |
| T02 | U/I/L | 解析指定精确版本元数据。完整响应继续；缺 SRI、缺/非法 `engines.node`、缺 version、tarball 非允许 origin、镜像 SRI 与官方不一致均拒绝。错误必须指出字段与来源，不回退到其他版本/tag。 | E01,E02,E08 |
| T03 | U/I/S | 对同一 tgz 验证正确 SHA-512 SRI；分别注入单字节篡改、截断、空文件、缺失/格式错误/多算法冲突 integrity。只有完整匹配继续，其余 fail-closed，删除暂存物且不发布 generation；缓存命中也必须重新校验。 | E01,E03 |
| T04 | U/I | 从运行时生成 family lockfile：顶层精确版本与所有 `@deepseek-ai/dsh`/`@deepseek-ai/dsh-*` 依赖精确一致才通过。覆盖 dependencies、optionalDependencies、peerDependencies 中影响安装的成员，以及范围、预发布和混装；失败指出包名、期望版本和实际版本。 | E01,E03 |
| T05 | U/I | 由目标 fixture 的 `engines.node` 动态计算下限、下限前一版本、上限边界、被排除主版本、预发布/构建元数据和 OR 范围。仅满足 semver 的 Node 允许启动/升级；缺失、非法或不满足时阻止并给出切换运行时入口。不得假定某个固定 Node 主版本。 | E01,E02 |
| T06 | I/S/L | 空 home、空 cache、隔离 prefix、无系统 Node 的 PATH 下安装动态解析的精确版本。Manager 获取满足 engines 的隔离 Node，由 npm 完成安装，`dsh --version`/`dsh --help` 退出 0；未读取用户 npm 配置、未注入 DSH/Manager 秘密，安装前后 Manager 元数据哈希审计通过。 | E02,E03,E08 |
| T07 | S/L | 对真实安装执行最小原生 smoke：PTY 创建/读写、Session `flock` 竞争、ripgrep 搜索、sharp 图像操作、spawn-helper 可执行。全部成功且无 `ERR_DLOPEN_FAILED`/ABI 错误；只跑顶层 JS 不算通过。 | E03,E08 |
| T08 | U/I/S | 验证 npm 安装语义：alias、peer、optional、bundled dependency、bin link 和脚本顺序由 npm 生成；Manager 不手工展开。lockfile 脚本清单与安装后 `package.json` 审计一致，用户同意后 `npm rebuild` 执行；失败脚本使安装失败且不切换 current。 | E01,E03 |
| T09 | U/I | 对同版本改变 os/arch、Node 版本/ABI、lockfile hash、平台可选依赖集合和脚本策略。缓存键必须不同且不命中错误产物；命中时仍执行 SRI、family、Node 和平台校验。禁止用 tag 作缓存键。 | E01,E03 |
| T10 | U/I/S | 对合成 tgz 注入绝对路径、`..`、symlink/hardlink escape、链接指向暂存区外、FIFO/device、setuid/异常 mode、重复条目和超限解压。全部在写入暂存目录外之前拒绝；保留合法可执行位；失败清理部分文件，不影响既有 generation。 | E01,E03,E09 |
| T11 | I/S | 首次启动 `web` profile 生成官方 `package.json`、`cordis.patch.yml`、`pnpm-workspace.yaml` 等文件；再次启动不覆盖已有 patch。对缺失但可自动初始化的 profile 与必须插件创建的 profile 分别断言。 | E03,E08 |
| T12 | I/S/L | `--from-default-profile` 在 UI 中二次确认并展示破坏性影响。成功时旧目录按官方语义替换且不保留旧插件/本地 patch；注入启动失败时旧数据可恢复，不能假报成功。 | E03,E06,E08 |
| T13 | U/I | 构造继承环境、cwd `.env`、`$DSH_HOME/.env` 和凭据文件的冲突值。有效优先级与审计一致；文件不能覆盖已继承变量，bootstrap 名称限制生效；空白 home 与 `~` 展开按官方规则处理。 | E01,E03 |
| T14 | X/I/L | 将 `.credentials.yaml` 设为 group/other 可读，读取/启动按官方行为拒绝；修复目录 0700、文件 0600 后恢复。写入具有排他 writer lock，权限和内容不被日志/备份清单泄露。 | E03,E05,E08 |

### 5.2 认证、健康、进程与隔离（T15–T23）

| ID | 层级/门禁 | 执行场景与可判定的通过标准 | 证据 |
|---|---|---|---|
| T15 | U/X/I/L | 对就绪 URL 的 `/` 分别发送无 token、错误 token、正确 token；不跟随重定向。前两者 401，正确 token 303 + 签名 Cookie；随后 `/connect` 换 v2 Cookie/remote.mux 成功。stdout、stderr、诊断和 URL 历史无 token/Cookie。 | E01,E04,E08 |
| T16 | X/I/L | 构造跨站 `Origin`、`Origin: null`、陌生 Host 和 `Sec-Fetch-Site: cross-site`。请求被 403/拒绝且无 `Access-Control-Allow-*` 放行；合法 loopback 请求不受影响。 | E01,E04 |
| T17 | U/X/I/L | 分别提供“仅端口开放”“静态资源 200”“有就绪日志但认证失败”“正常就绪日志 + 303 Cookie”。只有最后一种进入核心 ready；API/remote.mux 是可选增强证据，失败只标 `apiCapability=.unavailable`。进程仍存活时连续认证失败进入 degraded，不得 failed；failed 必须来自真实退出/明确启动失败并含退出码/信号/诊断路径。 | E01,E04,E06 |
| T18 | X/I/S | 两个进程同时写同一 Session。只有一个 writer 获得内核 `flock`，另一个得到明确 `SessionAlreadyOwnedError`/冲突；不删除 `session.lock`，不产生半写 JSONL。进程被杀后锁由内核释放。 | E03,E05 |
| T19 | X/I | 两个进程同时编辑同一 Profile patch。写入串行成功或明确冲突；最终文件是完整版本之一，无丢失更新/截断，mode 为 0600；与 HMR/官方文件锁兼容。 | E03,E05 |
| T20 | U/I/L | 对 `desktop`、`Desktop`、`DESKTOP` 等大小写变体尝试启动、重置、安装或接管。Manager 全部拒绝并说明官方所有权；不创建/修改该 profile，不声称可查询非自有 Desktop 的 Host 任务。 | E01,E03,E06 |
| T21 | U/X/I/L | MVP 任务证据始终 `unknown`。运行中实例自动后台安装最多到 `READY`；请求激活进入 `DEFERRED(task_unknown)`。UI 不显示 busy/0 计数；用户显式确认“未知任务仍停止并更新”后才进入 STOPPING。 | E01,E06,E08 |
| T22 | X/I | 用户确认未知任务风险并停止后，即使期间出现新任务，MVP 也不声称有准入锁或竞态保护；确认和审计记录必须包含可能中断说明。自动激活仍在确认前被拒绝。 | E03,E06 |
| T23 | X/I/S/L | 启动带子进程的 fake DSH；测试正常 SIGTERM、忽略 SIGTERM 和独立强制停止。Manager 统一等待 10 秒（官方内部 disposal 最长 5 秒），超时保持 stopping，不自动 SIGKILL；只终止目标进程组并记录退出码/信号/原因。 | E03,E05,E08 |

### 5.3 更新、回滚、渠道与分发（T24–T33）

| ID | 层级/门禁 | 执行场景与可判定的通过标准 | 证据 |
|---|---|---|---|
| T24 | I/S/L | 旧 activation 动态更新到新精确版本。依次记录 CHECKING→UPDATE_AVAILABLE→DOWNLOADING→VERIFYING→STAGING_INSTALL→READY→PREFLIGHT→STOPPING→BACKING_UP→PREPARING_DATA→SMOKE_TESTING→SWITCHING→RESTARTING→HEALTH_OBSERVING→COMMITTED；STAGING_INSTALL 只执行一次，current 仅在 SWITCHING 原子变化。 | E03,E06,E08 |
| T25 | I/S | 在 VERIFYING/STAGING_INSTALL/READY 前 smoke 注入脚本、SRI/family、原生失败。current 保持旧 activation，用户数据哈希不变；不进入 BACKING_UP，诊断完整，重试复用已校验下载物。 | E03,E06,E09 |
| T26 | I/S/L | 切换/重启后注入认证 401、就绪日志缺失、观察超时、新进程崩溃。原子切回旧 activation，最终 `COMMITTED(restoredPrevious)`；新 data generation 保留且旧数据哈希不变，旧版本 version/help、认证、Session、Schedule/Workspace、凭据权限复核通过。 | E03,E06,E08 |
| T27 | I/S/L | 从备份恢复 Profile、Session、Schedule/Workspace、附件和凭据。文件清单哈希一致、目录 0700/文件 0600、恢复后旧版本可读；恢复前停止写入者，不用活动 Session 的临时复制冒充一致备份。 | E03,E05,E08 |
| T28 | I/S | 在下载、备份和恢复阶段注入 ENOSPC/配额不足。均在切换前失败，current 与旧数据不变，显示空间需求与清理动作；部分临时物可清理，备份点不被误删。 | E03,E06,E09 |
| T29 | U/I | npm fixture 的 `latest/next/alpha` 与 Desktop fixture 的 `stable/nightly` 使用不同且可变化的版本值。数据模型分字段保存，UI 分开展示；同名不映射、tag 变化不改变 installed identity，任何跨渠道更新需显式选择。 | E01,E06,E07 |
| T30 | I/S/L | 用合成 GitHub/JSON feed 更新 app 时，只有 `DSHManager.app` 及 Manager 自身元数据变化；DSH runtime/data generation、current activation、两个 home、Profile、凭据哈希不变。下载校验、bundle identity、替换失败恢复旧 app、成功后重新启动均通过；不自动降级。 | E03,E06,E10 |
| T31 | S/L | 对最终 `.app` 和 DMG 运行 `codesign --verify --deep --strict --verbose=2`、requirements、`spctl`、`stapler validate`、`hdiutil verify`。全部退出 0；helper、主 app、动态 Node/addon 的签名身份、Hardened Runtime/entitlements 与 native inventory 符合边界。哈希只对 ZIP/DMG或 app 文件清单，不对目录调用 shasum。 | E10,E11 |
| T32 | L | 在干净 macOS 用户/干净 VM 中首次打开下载 DMG。无“未知开发者”阻断，拖拽安装后可启动；断网或首次启动不依赖未公证组件。记录 Gatekeeper/控制台结果，不能用开发者本机已授权状态代替。 | E08,E11 |
| T33 | I/L | Actions 覆盖未审批、已审批、候选源被替换、fork PR、并发取消、secret 缺失。未审批/候选源清单 hash 或 commit 不符均阻止；重新签名后最终 ZIP/DMG hash 和 attestation 独立校验，全部匹配才发布。 | E10,E12 |

### 5.4 安全、UI、运行时与交付补全（T34–T48）

| ID | 层级/门禁 | 执行场景与可判定的通过标准 | 证据 |
|---|---|---|---|
| T34 | U/X/I/S | 向 stdout/stderr、启动参数、日志文件、搜索索引、崩溃报告、诊断包、复制摘要和导出文件注入 canary token/Cookie/API key/grant/凭据值。默认日志与诊断包零命中；原始值、URL 编码和 base64 形式均扫描。用户主动导出凭据需独立二次确认且不进入普通诊断包。 | E01,E05,E09 |
| T35 | U/L | 开启 Reduced Motion 后走启动、更新、恢复；非必要动画关闭，状态变化仍可理解。VoiceOver 可完成启动、停止、打开 Web、更新确认、恢复和导出；标签含实例名、状态、动作，焦点顺序正确。自动部分验证状态/标签契约，真实 VoiceOver 由 M06 签字。 | E06,E07,E08 |
| T36 | X/S/L | 仅用 CLT 构建 `DSHManager`、`DSHNodeHelper`、`dsh-smoke` 并组装 `.app`。检查三者 arm64、LSUIElement、PrivacyInfo、entitlements、resource bundle、图标、bundle manifest 和 helper 签名；无 Electron/另一架构 addon。 | E03,E10,E11 |
| T37 | X/I/L | 模拟 Manager 崩溃/退出、broker 崩溃、DSH 崩溃、系统重启和 SMAppService。Manager 断开不杀 DSH；下次启动精确 adopt，不重复 spawn、不误判 PID；broker 协议不兼容进入 RECOVERY_REQUIRED。 | E03,E05,E08 |
| T38 | X/I/L | 对可控 CPU/内存负载的 fake/真实进程采样运行时长、CPU、内存和状态。指标来自可验证系统 API，单位/刷新频率正确；进程退出后归零/标记不可用，不伪造 0 或持续旧值。 | E03,E06,E08 |
| T39 | U/X/I/L | 验证实时 stdout/stderr 日志、安装字节进度、不确定进度、搜索、过滤、导出和诊断复制。日志按时间顺序且可暂停/恢复；搜索不泄露原始秘密；导出文件可读且权限正确；未知进度不显示假百分比。 | E01,E05,E07 |
| T40 | I/S/L | 两个精确版本与 Node 共存，A/B 切换互不影响；generation 列表/保护/清理保留 current、previous 和回滚点，运行中引用不删除。历史精确版本可输入/解析；回滚只到显式选择/已备份 activation。 | E03,E06,E08 |
| T41 | U/I/L | 首次运行检测已有 `~/.dsh`/`~/.agents` 并展示共享风险；新建实例隔离两个 home、Profile、端口、版本、autoStart 和 typed 启动参数。共享根按 canonical path 跨 Manager 进程争锁；不把不同 profile 宣传为完全隔离。 | E01,E03,E07 |
| T42 | I/L | 健康证据通过后，“打开 Web”调用系统默认浏览器打开 DSH 官方就绪 URL；Manager 不创建 WKWebView/Web 窗口，不读取 Cookie。token 不在日志/诊断/剪贴板/标题；浏览器打开失败不改实例状态。 | E04,E07,E08 |
| T43 | U/X/I/L | 自动检查、后台下载和 npm 安装推进到 READY；不停止进程、不备份 live 数据、不切换 current。请求激活因 task_unknown 延期；渠道变化不改已安装身份。Manager 自更新使用独立 feed 与状态。 | E01,E03,E06 |
| T44 | U/L | 浅色/深色、default/hover/focus/active/disabled/loading/error/warning/success 状态可辨；使用原生控件、语义色、SF Symbols 和清晰层级；不使用完整官方鲸鱼 Logo，不暗示官方背书。菜单栏与完整管理窗口职责分离。 | E07,E08 |
| T45 | U/X/L | 全部主流程可键盘完成，焦点可见，关键控件至少 44×44 pt，正文可读；状态不只靠颜色，VoiceOver 标签含实例名/状态/动作；错误文案说明“发生了什么→影响→下一步”，技术详情默认折叠。 | E06,E07,E08 |
| T46 | S/L | 交付物检查：完整源码、测试、中英文 README、arm64 `.app`、DMG、SHA-256、SBOM、构建 commit/workflow run/attempt、更新与回滚说明齐全；README 命令可在干净 CLT 环境复现；正式下载目录无未签名调试包。 | E08,E10,E12 |
| T47 | U/S/L | CHECKING/UPDATE_AVAILABLE 只读取 Registry 元数据；精确 tarball 下载后才读取 `docs/upgrade-guide/README.md` 与具体指南并生成 CompatibilityReport。上游变化使旧缓存/结论失效；不可逆迁移强制备份并显示数据回滚风险。 | E01,E02,E08 |
| T48 | U/I/L | 仅使用菜单栏和管理窗口完成首次安装、启动、停止、重启、打开 Web、更新、日志诊断和回滚，不要求终端。每个动作有真实结果反馈；危险操作二次确认；失败时保留可复制的脱敏诊断与下一步动作。 | E06,E07,E08 |
| T49 | X/I/L | 更新时创建新 data generation；新版本写入 canary 后注入健康失败。回滚原子切回旧 activation，旧数据哈希不变，新 data generation 保留可导出；禁止 rename 非空目录或恢复覆盖。 | E03,E05,E06,E08 |
| T50 | U/I/L | generation、backup、transaction 列表/查询/保护/清理、历史精确版本输入/解析、任意 activation 切换和实例删除均通过协议与 UI 完成；删除默认 tombstone 保留数据，运行中/活动事务拒绝。 | E01,E03,E06,E08 |
| T51 | U/X/I | EventBus 至少三个独立订阅者并发消费，慢消费者丢弃有界且不阻塞生产者；取消订阅不影响其他消费者，序号缺口触发 snapshot 重读。 | E01,E06 |
| T52 | U/I | Instance 配置包含 autoStart、PortPolicy 和 typed launch allowlist；拒绝覆盖 host/port/profile/认证/破坏性参数，秘密不进入元数据。 | E01,E03,E06 |
| T53 | I/S/L | 安装后枚举所有 Mach-O/dylib/.node/helper/rg，验证或 ad-hoc 重签并记录 CDHash；脚本后 diff 发现未审计二进制即失败；干净账户原生 smoke 通过。 | E03,E09,E11 |
| T54 | X/I/L | Web 仅允许精确 loopback origin；外部 scheme 用户点击交系统浏览器，OAuth callback 仅显式 handoff 允许列表；下载经保存面板，新窗口同 origin 内联，token 不泄露。 | E04,E07,E09 |
| T55 | X/I | 两个 Manager 进程争 manager.lock 只有一个写全局状态；不同 instance ID 共享/重叠 DSH_HOME 或 AGENTS_HOME 时根锁互斥；切换 generation 锁身份不变。 | E03,E05,E06 |

## 6. Registry、SRI、family 与 Node semver 的详细执行

### 6.1 动态解析流程（T01、T02、T29、T43、T47）

1. 渠道名由用户选择或 fixture 生成；harness 只把渠道名作为查询键，不在代码或期望中保存 tag→版本表。
2. 获取 dist-tags 后立即记录 UTC 时间与响应头；请求目标精确版本的 packument，并把 `resolvedVersion` 固定到本次安装事务。
3. 确认安装身份只包含精确版本、SRI、lockfile hash、Node/平台和解析时间，不包含可变 tag。
4. 在下载、缓存命中、安装、升级和回滚各边界重新校验已保存身份；任何字段缺失或不一致均拒绝。
5. 同一个渠道随后指向新版本时，只生成 UPDATE_AVAILABLE；已安装实例、缓存键、current 指针和正在运行的进程不变。
6. npm 来源渠道与 Desktop/Manager feed 渠道使用独立类型和字段；UI 不得根据版本后缀推断渠道或稳定性。

Live 抽查命令只允许使用运行时变量：

```sh
CHANNEL='<用户在界面上选择的 npm 渠道>'
"$HARNESS" registry resolve --channel "$CHANNEL" \
  > "$EVIDENCE/live-resolved.json"
# live-resolved.json 中的精确版本是本次证据，不得回写成产品常量。
```

### 6.2 SRI 与来源（T02、T03、T09）

- 只接受 Registry 元数据中的 SHA-512 SRI 作为完整性门槛；shasum 仅作辅助证据，不能替代 SRI。
- 测试单个 token、多 token、非法 base64、错误算法、空值、sha1-only、下载中断、代理返回错误对象和缓存文件被篡改。
- 下载 URL 必须属于允许的官方 Registry 或用户显式确认的镜像；重定向落到未允许 origin 时拒绝。镜像必须与官方 SRI 一致。
- 内容寻址缓存以 SRI 为键；缓存命中后仍验证文件字节、family、Node 和平台，不允许“命中即信任”。

### 6.3 family 一致性（T04）

从合成 lockfile 生成正例和反例：顶层精确版本、内部依赖精确匹配、范围依赖、预发布不一致、optional/peer 成员缺失、scoped 包名大小写/名称边界、vendor/native 独立版本被误当作 family。只有所有应属于 release family 的 `@deepseek-ai/dsh`/`@deepseek-ai/dsh-*` 安装成员精确等于顶层版本才通过。错误信息必须可定位到包名和版本。

### 6.4 Node semver（T05）

测试数据从目标 fixture 的 `engines.node` 动态派生，不写死当前 DSH 所需 Node 版本：

- 下限允许、下限前一个 patch 拒绝、上限边界按 range 语义判断、被排除主版本拒绝。
- `^`、`~`、`>=`、`<`、OR、prerelease、build metadata、空白/非法 range 和缺失 engines。
- 已安装 Node 版本、ABI、os/arch 与 DSH release 的兼容矩阵；不兼容时阻止启动并保留可执行的升级/切换动作。
- 两个 DSH 版本需要不兼容 Node 时允许并存，不强行共享运行时目录。

## 7. 安全解包与隔离安装（T03、T06–T10）

### 7.1 解包不变量

1. 在写入任何条目前验证完整归档：只允许 `package/` 前缀；拒绝绝对路径、盘符、`..`、NUL、空名和规范化后逃逸的路径。
2. 不调用会盲目跟随链接的 shell 解包。使用不跟随符号链接的相对根操作；symlink/hardlink 的目标必须解析在暂存根内，且不得通过后续条目替换父目录形成逃逸。
3. 拒绝 FIFO、socket、device、setuid/setgid、异常 owner/mode、重复冲突条目、超量文件/字节和压缩炸弹。
4. 合法 `bin`、spawn-helper、ripgrep 等可执行位必须保留；普通文件不得获得多余特权位。
5. 任一失败只清理本次暂存目录，不触碰旧 generation、current 指针或用户数据。

### 7.2 安装流水线断言

- 解析 lockfile 时禁止 lifecycle script；真实安装使用 npm ci/rebuild，Manager 只预检 tarball、审计脚本和验证结果，不重写 npm 语义。
- 脚本环境使用隔离 HOME、临时 prefix/cache/config、最小 PATH 和超时；不注入 DSH/Manager 秘密。脚本是同用户受信任代码，测试不能声称环境隔离阻止其访问用户 home。
- 安装成功后依次执行 `dsh --version`、`dsh --help`、Web 启动/认证/停止、native signature inventory 和原生 smoke，再原子发布 runtime generation。
- 安装缓存键至少包含 exact version、完整 lockfile hash、Node 版本/ABI、os/arch、排序后的平台可选依赖集合和脚本策略 hash。
- 历史清理前检查运行中进程引用，保留当前版本和至少一个回滚点。

## 8. 进程、认证、健康与多实例隔离

### 8.1 进程管理测试（T18、T20、T23、T37、T38）

- 启动时创建独立进程组，记录 PID、PGID、进程启动时间、可执行文件身份和 generation。PID 文件只作诊断，不能作为锁归属证明。
- 停止顺序：明确任务未知风险→用户确认→SIGTERM→Manager 等待 10 秒（官方内部最长 5 秒）→超时保持 stopping→独立确认才 SIGKILL。记录原始退出码、信号和原因；SIGINT 130、普通 SIGTERM 0、第二次信号立即结束要有覆盖。
- fake DSH 派生一个子进程并忽略 SIGTERM，验证只向目标进程组发信号、子进程不成为孤儿、其他实例不受影响。
- 在进程退出后人为复用 PID，验证 Manager 通过启动时间/可执行身份拒绝误杀；锁文件 inode 保持稳定，内核锁在进程死亡后释放。
- 模拟 Manager 崩溃、DSH 崩溃和系统重启，验证恢复策略、登录项和重复启动防护。
- CPU、内存和运行时长使用系统 API 对可控负载取样；采样失败显示不可用，不伪造指标。

### 8.2 认证与健康探测（T15–T17、T42）

1. 只从子进程 stdout 的权威就绪 URL 行取得地址；测试相似但不完整的日志、多个 URL、非法 URL、启动失败日志和 URL 随后失效。
2. 探测必须不跟随重定向：无 token/错误 token 为 401；正确 token 为 303 且存在签名 Cookie。
3. 进一步验证 `/connect` 的 v2 Cookie/remote.mux 认证；同一 API Peer 只允许一个 remote.mux socket。
4. 单次失败进入 starting/degraded 并重试；只有连续失败才进入 failed。静态 200、端口监听、进程存在、窗口打开分别作为反例。
5. 验证 Origin/Host/Sec-Fetch-Site fence；请求超时、连接重置和错误证书都不能被当作 ready。
6. 全链路扫描 token、Cookie 和 Authorization；URL 仅允许出现在内存/认证请求中，日志与诊断只保留脱敏形式。

### 8.3 多实例隔离矩阵（T18–T20、T40、T41）

| 维度 | 必须验证 |
|---|---|
| 两个独立实例 | 不同 `DSH_HOME`、`DSH_AGENTS_HOME`、Profile、端口、版本和启动参数；文件、凭据、Session、Schedule、附件互不可见 |
| 共享/重叠 home | 显示共享范围与风险；按 canonical DSH_HOME、AGENTS_HOME 及重叠根分别建稳定锁，Profile 另加锁；锁键不含 instance ID/generation，不能宣称完全隔离 |
| 共享 agents home | 明确 Agent 配置共享边界；备份/恢复前由用户选择是否纳入 |
| 同一 Session | 无论从哪个入口，内核单写者锁只能让一个 writer 成功 |
| 同一 Profile patch | 串行或明确冲突，无丢失更新，mode 0600 |
| 同一端口 | 第二个实例明确失败/改端口，不劫持第一个实例 |
| 不同版本/Node | 可共存，切换只影响目标实例；停止 A 不终止 B |
| 保留 `desktop` profile | 大小写不敏感拒绝接管，不读取/重置其私有数据 |
| 非自有 Desktop | 无任务 API 时显示未知，禁用自动更新或要求用户完全退出 |

隔离验证不仅检查“启动成功”，还要写入 canary 文件后从另一实例读取、检查进程环境、端口、日志、备份和锁归属，证明没有串扰。

## 9. 更新、备份、回滚与故障注入

### 9.1 事务不变量（T21–T28、T40、T43、T47、T49；T30 为后续）

- `current` 只在校验、备份、旁路安装、smoke 和旧写入者退出确认后原子切换；任何阶段失败都不得留下“半个 current”。
- MVP 任务始终 unknown；自动安装只到 READY，激活请求 DEFERRED。用户显式确认未知风险后进入 STOPPING，不存在准入锁或竞态复查。
- 备份包含实例元数据、Profile、home patch、Session、Schedule/Workspace、附件和凭据；`.env`/凭据单独保护，`DSH_AGENTS_HOME` 由用户选择。
- 备份前停止所有目标数据写入者或获得官方内核锁；生成文件清单、大小、mode、SHA-256，并做一次恢复演练读取。
- 数据格式迁移前读取目标版本升级指南。不可逆迁移强制备份并明确“回滚需恢复数据”；未获得兼容性结论时进入 PREFLIGHT 拒绝。
- 更新/回滚都不得删除 Session、Schedule、Workspace、附件或凭据。至少保留一个可验证回滚点。
- 切换、rename、备份恢复结果不明时进入 `RECOVERY_REQUIRED`，保留所有 generation、备份和日志，不自动清理。
- 回滚是显式恢复动作；失败更新恢复此前 generation 不等于自动安装任意更低版本。Manager 自更新与 DSH 更新使用独立状态机和目录。

### 9.2 故障注入矩阵

每次注入都运行完整清理与二次启动检查，并保存状态轨迹、current 指针、数据哈希和进程状态。本文使用 `FI01–FI15` 作为 T21–T30 的注入别名，避免与 `docs/RELIABILITY.md` 的 `F01–F47` 主编号冲突；实现时应在 journal 中同时记录对应 RELIABILITY 编号：FI01→F26，FI02→F23/F24，FI03→F26，FI04→F27，FI05→F25，FI06→F28/F36，FI07→F32，FI08→F30，FI09→F05/F08/F42，FI10→F33，FI11→F31，FI12→F34/F35，FI13→F37，FI14→F27/F29，FI15→F45。

| 注入点 | 场景 | 期望结果 |
|---|---|---|
| FI01 CHECKING | Registry 超时、429、5xx、非法 JSON | 保留旧版本，显示错误和上次成功检查时间；可重试 |
| FI02 VERIFYING | 缺 SRI、SRI 不符、family 混装、Node 不兼容 | fail-closed，删除暂存物，不进入 READY |
| FI03 DOWNLOADING | 连接中断、短读、磁盘写失败 | 可续传/重试，不复用其他版本缓存，不切换 current |
| FI04 DOWNLOADING | ENOSPC/配额不足 | 在切换前失败，报告所需/可用空间 |
| FI05 STAGING_INSTALL | lifecycle script 非零、超时、尝试写隔离目录外 | 安装失败，保留可追溯输出，旧版本不变 |
| FI06 BACKING_UP | ENOSPC、文件读取失败、哈希不一致 | 不进入切换；备份标记不可用，保留旧运行时 |
| FI07 SMOKE_TESTING | version/help 失败、认证失败、原生 addon 失败 | current 仍为旧 activation；进入 RETRYABLE_ERROR，旧进程已停则重启旧 activation |
| FI08 SWITCHING | rename 前失败、rename 后进程崩溃 | 前者旧指针不变；后者进入 RECOVERY_REQUIRED 或按日志恢复，禁止猜测删除 |
| FI09 RESTARTING | 旧进程未确认退出、新进程启动失败 | 未确认旧进程退出不得启动替代 Host；原子恢复旧 activation |
| FI10 HEALTH_OBSERVING | 401、无就绪日志、持续崩溃、观察超时 | 原子恢复旧 activation，保留新 data generation，最终提交旧版本 |
| FI11 COMMITTED | 提交记录写入中断、清理旧 generation 失败 | 版本已可用但审计/清理进入可恢复状态；不误报完全成功 |
| FI12 数据迁移 | 迁移中途失败、旧版本无法读新数据 | 按明确策略恢复备份或 RECOVERY_REQUIRED，不能静默丢弃新数据 |
| FI13 备份恢复 | 恢复中断、权限失败、校验失败 | 保持停止/恢复中，保留原备份，报告影响与手动恢复步骤 |
| FI14 历史清理 | 删除运行中 generation、磁盘删除失败 | 拒绝删除或保留引用；当前/回滚点始终可用 |
| FI15 Manager 自更新 | app 替换失败、校验失败、feed 回滚 | 保留可启动旧 app，不触碰 DSH runtime/data/home/凭据 |

### 9.3 每个故障用例的共同断言

1. 旧版本在失败前可用时，失败后仍可启动或已明确进入恢复中；不能显示新的 ready。
2. 用户数据文件哈希要么保持不变，要么严格等于已确认备份/迁移策略的结果。
3. 审计事件包含阶段、时间、错误类别、备份 ID、generation、PID/PGID 和恢复动作；秘密必须脱敏。
4. 重试幂等：重复执行不会重复迁移、覆盖更新后数据或创建不完整备份。
5. 故障恢复后执行 T26/T27 的 version/help、认证、Session、Schedule/Workspace 和凭据权限复核。

## 10. 日志脱敏与 UI 状态测试

### 10.1 日志与诊断脱敏（T14、T15、T34、T39）

扫描范围必须覆盖：子进程 stdout/stderr、Manager 日志、启动参数、HTTP URL/header、日志搜索索引、崩溃报告、安装脚本输出、测试附件、诊断包、复制摘要、导出日志、备份清单和 UI 技术详情。

| 秘密类别 | 测试方式 | 通过标准 |
|---|---|---|
| 启动 token | 注入就绪 URL/查询字符串/错误消息 | 原始、URL 编码、base64 形式零命中 |
| Cookie/Authorization | 注入 `Set-Cookie`、请求头、连接错误 | 普通日志/诊断零命中，只保留“Cookie 存在”等非敏感事实 |
| API key/grant | 注入环境、`.env`、凭据文件和异常输出 | 零命中；Keychain/凭据文件内容不进入附件 |
| 凭据 YAML | 注入多行真实结构 canary | 普通诊断包不包含文件正文，权限和哈希可记录 |
| 备份/导出 | 扫描 manifest、ZIP/tar 清单和文本附件 | 默认导出脱敏；凭据单独导出需二次确认 |

脱敏不能把状态机证据一并删掉：时间、阶段、退出码、信号、包名、错误类别、备份 ID 和恢复动作必须保留。扫描结果只记录规则 ID、位置和命中数，不回显秘密。

### 10.2 UI 状态契约（T17、T21、T29、T35、T39、T41–T45、T48）

不依赖完整 Xcode 的部分由 Swift Testing/XCTest 驱动 ViewModel 和可访问性状态；真实视觉、VoiceOver 和窗口行为由 M06 验证。

| 状态/流程 | 必须断言 |
|---|---|
| 已停止 | 显示停止原因/最后运行版本；启动动作可用 |
| 启动中 | 显示真实阶段和不确定进度；不得提前显示 ready |
| 就绪 | 只能由“就绪日志 + 303 Cookie”驱动；API 认证是增强证据，失败显示能力不可用；提供打开 Web |
| 任务状态未确认 | MVP 显示 unknown 来源和原因，不显示 0/busy 计数；自动激活禁用或延期 |
| 降级 | 显示具体原因和重试动作；不能使用成功色/文案伪装健康 |
| 失败 | 显示发生了什么、影响、下一步；技术详情含退出码、信号、诊断路径且默认折叠 |
| 更新中 | 显示精确目标版本、当前阶段、真实字节进度或不确定进度；取消不破坏 current |
| 恢复中 | 显示正在恢复的 generation/备份；结果不明时保留 RECOVERY_REQUIRED |
| 更新确认 | 完整精确版本含预发布后缀；明确是否中断任务、是否迁移数据、是否可回滚 |
| 渠道 | npm 来源渠道与 Desktop/Manager 更新渠道分栏；不根据 semver 后缀猜稳定性 |
| 多实例 | 列表和详情显示实例名、状态、Profile、版本、活动任务；共享 home 风险可见 |
| 日志/诊断 | 搜索、过滤、暂停、导出、复制摘要可用；复制内容通过同一脱敏器 |
| 首次运行 | 共享目录风险、实例名称、Profile、隔离 Node/DSH 安装和认证入口顺序清晰 |
| 无障碍 | 状态不只靠颜色；VoiceOver 标签含实例名/状态/动作；键盘焦点顺序正确；主控件至少 44×44 pt |
| 动效 | Reduced Motion 下无非必要动画；状态反馈在 150–250ms 预算内且可减少 |

自动 UI 状态测试使用可控 fixture 数据，不断言任何真实 npm 版本。视觉截图只作为人工证据，不用一张通过截图替代状态机和交互断言。

## 11. 手动真实验收脚本

### 11.1 共同准备

1. 使用专用 macOS 测试用户或全新测试账户；记录设备、macOS build、Swift/SDK、app/DMG SHA-256、构建 commit 和 workflow run。
2. 创建由 `mktemp -d` 生成的隔离验收根，权限 0700。所有测试实例的 home、cache、备份和导出均放在该根下；禁止指向真实 `~/.dsh`/`~/.agents`。
3. 从界面动态选择 npm 渠道，由 Manager 解析精确版本并保存脱敏 metadata。验收脚本不写死渠道映射或版本。
4. 每个步骤前后采集进程列表、current activation、runtime/data generation、实例元数据、相关文件 mode/hash、Manager/DSH 日志和秘密扫描结果。
5. 涉及凭据时使用测试账号/测试 key；截图和录屏前关闭敏感内容，证据归档前再次运行 T34 扫描。

```sh
ACCEPT_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dsh-manager-accept.XXXXXX")"
chmod 700 "$ACCEPT_ROOT"
mkdir -p "$ACCEPT_ROOT/evidence" "$ACCEPT_ROOT/instances" "$ACCEPT_ROOT/exports"
chmod 700 "$ACCEPT_ROOT/evidence" "$ACCEPT_ROOT/exports"
printf '%s\n' "$ACCEPT_ROOT" > "$EVIDENCE/acceptance-root.txt"
# 后续命令只使用 "$ACCEPT_ROOT" 下的路径；清理由测试负责人审阅后执行。
```

### 11.2 M01–M08 脚本

| ID | 对应测试 | 手动步骤 | 通过标准与证据 |
|---|---|---|---|
| M01 | T01–T11、T36、T41、T47 | 全新用户首次打开 app；选择动态渠道；创建隔离实例；完成 Node/DSH 安装；运行 version/help、Web 启动/认证/停止 | 无需终端；安装来源与 SRI 可追溯；两个 home 独立；原生 smoke 通过；记录 E01–E04、E08 |
| M02 | T13–T20、T38、T40–T42、T48 | 创建 A/B 两个实例，使用不同版本/Node/Profile/端口；分别启动、打开 Web、写 Session/配置 canary、停止 A | B 不受影响；无文件串扰；只停止目标进程组；指标真实；记录进程树、端口、文件 hash、E03–E05、E08 |
| M03 | T17、T23、T37 | 启动带子进程实例；测试正常停止、忽略 SIGTERM、Manager 崩溃/退出保持运行、DSH 崩溃、注销/重启和 SMAppService | Manager 10 秒宽限正确；断开不杀 DSH；下次启动 adopt 不重复 spawn；无孤儿/误杀；记录 E03、E05、E08 |
| M04 | T21–T26、T29、T40、T43、T47、T49 | 运行真实 Web Host；确认自动安装只到 READY、激活因 unknown 延期；显式确认停止后完成更新；注入切换后健康失败并回滚 | 无虚假 busy/竞态承诺；阶段完整；回滚保留新 data generation 且旧数据不变；记录状态轨迹、E02、E03、E06、E08 |
| M05 | T12、T14、T27、T28、T34、T39 | 备份后修改测试 Profile/Session/凭据；执行恢复；模拟空间不足；导出日志和诊断；尝试单独导出凭据 | 哈希/权限一致，旧版本可读；空间不足不切换；默认导出零秘密命中；凭据导出二次确认；记录 E03、E05、E09 |
| M06 | T35、T41–T45、T48 | 在浅色/深色、Reduced Motion、全键盘、VoiceOver 下走首次运行、启动、更新确认、恢复、日志导出；检查菜单栏与管理窗口 | 主流程均可完成；标签/焦点/对比度/触达面积合格；错误文案完整；无官方 Logo 误用；记录带时间戳的截图/录屏和签字 E07、E08 |
| M07 | T31、T32、T46、T53 | 在干净 macOS 用户/VM 打开下载 DMG；拖拽安装；首次启动；执行验签、Gatekeeper、stapler、hdiutil、ZIP/DMG SHA-256 和真实 DSH 原生 smoke | 无未知开发者阻断；所有命令退出 0；helper/动态 native inventory 一致；记录 E10、E11 |
| M08 | T33、T46 | 在受保护 Actions 环境验证未审批/已审批/候选源替换、fork PR runner 和最终哈希 | 未审批或候选源清单 hash 不符阻止；最终 ZIP/DMG attestation 独立通过；源码、双语文档、SBOM、provenance 齐全；记录 E10、E12 |

### 11.3 签名门禁命令（M07）

```sh
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --requirements=1 --verbose=4 "$APP"
spctl --assess --type execute -vv "$APP"
xcrun stapler validate "$APP"
hdiutil verify "$DMG"
shasum -a 256 "$ZIP" "$DMG"
# 如需证明 app 来源，先生成确定性文件清单再哈希清单；不得对目录调用 shasum。
```

只有 T31–T33 在真实签名/公证环境通过后，才能把 G3 标记为通过。本机 CLT 环境缺少证书和公证凭据时，M07/M08 的相应部分保持 `BLOCKED`。

## 12. 用户验收标准到测试 ID 的完整映射

以下 AC 编号覆盖 `PRODUCT.md` 的平台、目的、能力、品牌、原则和可访问性要求；每项至少有一个自动测试，真实产品能力另有 M 系列人工验收。

| AC | 用户验收标准 | 对应测试 ID |
|---|---|---|
| AC01 | 唯一目标为 macOS Apple Silicon 原生应用；Swift + SwiftUI/AppKit + SPM；无 Electron；不 Fork/修改/自行编译 DSH | T36、T44、T46、T48 |
| AC02 | 用户无需终端即可安装、启动、停止、重启、更新、多实例管理、日志诊断和回滚 | T06、T24、T27、T39、T48；M01、M02、M04、M05 |
| AC03 | 快速看清每个实例的真实状态、活动任务、更新、备份和存储 | T17、T21、T38、T39、T45 |
| AC04 | 安全执行高频操作，不误杀、不覆盖数据、不泄露凭据、不擅自中断任务 | T18–T23、T27、T34、T37、T48 |
| AC05 | 更新或故障时知道发生了什么、影响和下一步 | T25–T28、T39、T45 |
| AC06 | 运行时动态解析 Alpha、Next、Latest 与历史精确版本；不硬编码版本/渠道映射 | T01、T02、T29、T47 |
| AC07 | 官方 npm 包是唯一 DSH 来源；不依赖额外服务器 | T02、T03、T46、T47 |
| AC08 | 自动检测/下载/管理隔离 Node，不污染系统全局 npm 环境 | T05、T06、T08、T09、T13、T36 |
| AC09 | 多版本共存、后台预安装、版本切换、历史清理和显式回滚 | T24–T28、T40、T43 |
| AC10 | 每个实例独立 DSH_HOME、DSH_AGENTS_HOME、Profile、端口、运行版本和启动参数 | T18–T20、T40–T42 |
| AC11 | 可靠管理后台进程组、开机自启、异常恢复、健康检查、运行时长、CPU 与内存 | T17、T23、T37、T38 |
| AC12 | 自动检查更新、后台下载和安装；不得擅自中断运行中的 Agent 任务 | T21、T22、T43 |
| AC13 | 接近独立桌面应用的 Web UI 窗口体验，并正确处理认证入口 | T15–T17、T42 |
| AC14 | 实时日志、安装进度、错误诊断、搜索与导出 | T34、T39、T45 |
| AC15 | Manager 自更新与 DSH 运行时更新分离 | T30、T33、T43 |
| AC16 | 本机真实安装并运行 DSH，验证多实例、进程、版本切换、更新、异常恢复与回滚 | T06、T07、T24、T26、T27；M01–M05 |
| AC17 | 交付完整源码、测试、中英文 README、arm64 `.app`、DMG 与 GitHub Actions 发行流程 | T31–T33、T36、T46；M07、M08 |
| AC18 | macOS 原生设计语言、深浅色、菜单栏高频操作、管理窗口复杂操作、无官方背书/完整 Logo | T35、T44、T45、T48；M06 |
| AC19 | 安全优先：不误杀进程、不覆盖用户数据、不泄露凭据、不擅自中断任务 | T03、T10、T18–T23、T27、T34、T37 |
| AC20 | 真实状态：健康、进度、版本和错误来自可验证证据，不伪造指标或成功 | T17、T38、T39、T45 |
| AC21 | 可恢复：安装、更新、切换与恢复有明确状态机和可保留诊断 | T24–T28、T39、T40 |
| AC22 | 终端无关：所有主要任务都能在图形界面完成 | T48；M01、M02、M04、M05、M06 |
| AC23 | 主要流程支持键盘操作与 VoiceOver | T35、T45；M06 |
| AC24 | 状态不能只依靠颜色表达 | T35、T44、T45；M06 |
| AC25 | 支持 Reduced Motion | T35、T45；M06 |
| AC26 | 正文与关键控件满足 macOS 可读性和至少 44×44 pt 触达区域 | T45；M06 |
| AC27 | 错误文案说明问题、影响与恢复动作 | T39、T45；M04、M05、M06 |

## 13. 审计风险到测试 ID 的映射

| 风险 | 测试 ID |
|---|---|
| R01 dist-tag 被当作稳定版或可复现版本 | T01、T29、T47 |
| R02 DSH family 混装 | T04、T47 |
| R03 Node engines 不满足 | T05、T06 |
| R04 tarball 篡改或路径穿越 | T03、T10 |
| R05 忽略生命周期脚本导致原生组件缺失 | T07、T08 |
| R06 错误共享 DSH_HOME / DSH_AGENTS_HOME | T18、T41 |
| R07 多进程写同一 Session 或 Profile | T18、T19、T27 |
| R08 更新中断运行任务 | T21、T22、T43 |
| R09 不可逆数据迁移后回滚旧运行时 | T26、T27、T47 |
| R10 token/凭据泄露 | T14、T15、T34 |
| R11 端口开放被误判健康 | T17、T42 |
| R12 混淆 npm 与 Desktop 渠道 | T29、T43 |
| R13 缓存跨平台/Node/脚本策略污染 | T09、T40 |
| R14 接管官方 desktop profile | T20 |
| R15 签名/公证不完整 | T31、T32 |
| R16 自动降级或 feed 回滚误用 | T26、T30、T40 |
| R17 备份空间不足或复制不一致 | T27、T28 |
| R18 停止进程时误杀其他实例 | T23、T37 |
| R19 切换结果未知后自动清理 | T25、T26、FI08 |
| R20 官方源码/Registry 后续变化 | T01、T02、T47 |
| R21 第三方 Desktop 状态不可见 | T20、T21、T43 |
| R22 Manager 自更新覆盖 DSH 数据 | T30 |

## 14. 证据清单与结果格式

### 14.1 必备证据

| 证据 ID | 内容 | 最少字段/文件 |
|---|---|---|
| E01 | 自动单元/fixture 结果 | xUnit XML、Swift Testing 附件、覆盖率路径、测试目录 JSON、fixture hash、失败堆栈 |
| E02 | Live Registry/升级指南快照 | 请求 UTC、渠道、解析精确版本、ETag/Last-Modified、SRI、Node range、family 结果、指南路径与 hash；不得回写为产品常量 |
| E03 | 安装/集成/smoke 结果 | 命令与退出码、lockfile hash、缓存键、脚本清单、generation 目录 hash、version/help、原生 smoke 结果 |
| E04 | 认证/健康证据 | 脱敏 HTTP 状态、是否跟随重定向、Cookie 存在性、Host/Origin 结果、就绪日志 hash；无 token/Cookie 原文 |
| E05 | 进程/锁/权限证据 | PID/PGID、启动时间、可执行身份、退出码/信号、进程树、锁竞争结果、`stat` mode、Keychain 测试项存在性 |
| E06 | 状态机/更新证据 | JSONL 阶段轨迹、任务类别/数量、确认次数、备份 ID、current 前后指针、数据 hash、回滚结果、RECOVERY_REQUIRED 原因 |
| E07 | UI/可访问性证据 | 浅/深色截图、关键状态截图、键盘焦点顺序、VoiceOver 标签/录屏、Reduced Motion 结果、44×44 pt 检查 |
| E08 | 人工验收签字 | M01–M06 步骤、预期/实际、测试人、UTC 时间、设备/用户、结果、阻断项、证据路径 |
| E09 | 安全/脱敏证据 | 扫描规则版本、输入文件 hash、命中数（必须为 0）、故障注入名称、越界写入检查、清理结果；不回显秘密 |
| E10 | 构建/发布产物 | app/DMG/update ZIP/SBOM/provenance/appcast/SHA-256、构建 commit、workflow run/attempt、签名身份 |
| E11 | 签名/公证证据 | `codesign`、`spctl`、`stapler`、`hdiutil`、`notarytool` 日志与退出码、Gatekeeper 实机结果 |
| E12 | Actions/审批证据 | 触发者、环境审批、分支/tag、候选包 hash、重新校验结果、artifact 路由、发布记录；不含 secret |

### 14.2 单条测试结果格式

harness 和人工记录统一使用以下字段；附件路径必须位于本次证据目录：

```json
{
  "testId": "T26",
  "runId": "<run-id>",
  "startedAt": "<utc-rfc3339>",
  "finishedAt": "<utc-rfc3339>",
  "status": "PASS",
  "level": "I",
  "environmentRef": "environment.txt",
  "fixture": "synthetic",
  "assertions": ["current restored", "data hash unchanged", "old release healthy"],
  "artifacts": ["E03/update.jsonl", "E06/state-transitions.jsonl"],
  "secretScan": {"hits": 0, "ruleset": "<hash>"},
  "notes": ""
}
```

状态只允许 `PASS`、`FAIL`、`BLOCKED`、`SKIPPED`。`BLOCKED`/`SKIPPED` 必须写原因、负责人和解除条件；任何 P0 的非 PASS 状态阻止发布。

## 15. 执行顺序与 CI 分层

### 15.1 实施顺序

1. **P0 正确性基线**：T01–T05、T09–T10、T13–T23、T34、T51–T52、T55；先让解析、完整性、锁、认证、配置 schema 和未知任务保护可失败。
2. **P0 安装与事务**：T06–T08、T11–T12、T24–T28、T49；完成 npm 安装、data generation、原子 activation、故障回滚和恢复演练。
3. **P1 产品可用性**：T29、T35–T48、T50、T53–T54；完成 UI 状态、历史协议、日志、多实例、后台安装、Web 边界、无障碍和终端无关流程。T30 留到后续自更新。
4. **Live 验收**：M01–M06；真实 Registry/Node/DSH，不使用 fake helper 代替。
5. **分发**：T31–T33、T46、T53、M07–M08；签名、公证、Gatekeeper、Actions 审批和交付物检查。

### 15.2 CI 分层

| 工作流 | 环境 | 必须运行 | 禁止 |
|---|---|---|---|
| PR 快速门禁 | macOS arm64 + CLT | G0 全部；T36 的编译/架构检查；秘密扫描；fixture 完整性 | 公网 Live 安装、发布、使用发布 secret |
| PR 集成门禁 | macOS arm64 + CLT | G1 全部，进程/更新测试串行；`dsh-smoke selftest` | 并行共享端口/锁；跳过 P0 |
| 候选构建 | 受保护 macOS runner | G0/G1、arm64 bundle、T31 的 ad-hoc/候选检查、SBOM/provenance | 未签名产物进入正式目录 |
| 发布 | 受保护 production environment | T31–T33、T46、T53、M07–M08；校验候选源清单 hash 与最终 ZIP/DMG attestation | 未审批、候选源被替换、`cancel-in-progress: true` 中断签名/公证 |
| 动态上游巡检 | 定时/发布前 | T01/T02/T47 的 Live 元数据与指南检查 | 把巡检版本写成期望常量或自动安装 |

当前交付范围只要求 Apple Silicon；T09 的跨架构缓存键用合成 os/arch 验证，不把 x64 实机或 x64 发行变成本地门禁。未来范围变化时再增加对应 runner 和人工验收。

## 16. 发布门禁与完成定义

只有以下条件全部满足，才可把候选包标记为可发布：

- [ ] T01–T29 全部 `PASS`，且 T01/T02/T47 包含本次发布前 Live 动态元数据与升级指南证据；T30 为后续能力，不阻塞 MVP。
- [ ] T31–T33 在真实签名/公证/审批环境 `PASS`；候选源清单 hash 与最终 ZIP/DMG hash/attestation 分别校验。
- [ ] T34 自动扫描 `PASS`，默认日志与诊断包零秘密命中。
- [ ] T35 自动部分 `PASS`，M06 的 Reduced Motion/VoiceOver/键盘人工验收已签字。
- [ ] T36–T55（除 T30）全部 `PASS`；T46 的交付物清单完整。
- [ ] M01–M06 真实 DSH 验收 `PASS`，M07–M08 分发验收 `PASS`。
- [ ] 无未关闭的 P0 `FAIL`、`BLOCKED` 或 `SKIPPED`；所有失败均有修复后重跑证据。
- [ ] 升级指南、数据兼容性、备份范围与回滚说明已按目标精确版本审查。
- [ ] SBOM、SHA-256、构建 commit、workflow run/attempt、签名身份和审批记录齐全。
- [ ] 证据目录 0700、文件 0600，manifest 哈希校验通过，且证据本身通过秘密扫描。

测试完成定义不是“`swift test` 退出 0”，而是：需求→AC→T/M→断言→证据→门禁全部闭合，且真实安装、真实进程、真实更新/回滚和真实分发环境均有可复核记录。

## 17. 维护与已知限制

- 新增需求时必须新增 AC 映射和测试 ID；不得复用或改变既有 T ID 的含义。删除测试需记录原因和替代证据。
- Registry/上游行为变化时，先更新 fixture 和 T47 的再审计流程，再调整实现；不得把新观察到的版本/tag 写成产品常量。
- XCTest 除进程/集成测试外，也用于 AppKit/Objective-C 互操作或既有 XCTest 兼容单元测试；两种框架均由 `swift test` 执行。
- 本机没有完整 Xcode，因此 XCUITest、Accessibility Inspector 自动化和真实 UI 测试不作为本地 G0/G1 前置条件；对应能力由 ViewModel/可访问性契约测试和 M06 人工验收覆盖。
- 本机缺少 Developer ID、公证凭据和受保护 Actions 环境，T31–T33/M07–M08 在具备条件前必须保持 `BLOCKED`。
- 当前没有 Manager 源码、测试工程或真实 DSH 验收结果；本文所有命令和场景都是待实现、待执行的契约。
