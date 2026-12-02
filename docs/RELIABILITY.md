# DSH Manager 可靠性设计

- 文档状态：产品级设计基线，待实现与验收。
- 适用平台：macOS Apple Silicon 原生应用；Manager 使用 Swift 6 + SwiftUI/AppKit，DSH 由隔离 Node helper 运行。
- 输入基线：`PRODUCT.md`、`docs/DSH-AUDIT.md`。本文细化审计报告第 5–7、10 节，不把建议写成已有实现。
- 范围：进程安全、健康检查、未知任务保护、更新事务、data generation 回滚、凭据保护、broker detach/adopt、SMAppService、故障注入与可观测性。
- 非目标：不 Fork 或修改 DSH，不实现 DSH 聊天客户端，不把官方 Desktop 的有限更新恢复能力当作完整回滚能力，不实现任务准入锁或 Manager 自动重启。
- 权威契约：磁盘布局、领域模型和更新阶段以 `docs/ARCHITECTURE.md` 第 1.3、6、8、11 节为准；本文只描述可靠性与验证行为，不定义另一套路径或状态机。

## 0. 规范术语与动态事实规则

本文使用“必须”“不得”“应当”。`must` 级约束是发布门禁，不能以“当前版本可用”为由绕过。

所有发布事实都在运行时解析并固定为精确身份：

- npm dist-tag 到精确版本的映射必须在每次检查时重新获取；不得硬编码 `latest`、`next`、`alpha` 或任何当前映射。
- 安装身份必须保存精确版本、完整 lockfile hash、Node 版本/ABI、平台、可选依赖集合、生命周期脚本清单、tarball URL、SRI 与解析时间。
- Desktop 的 `stable` / `nightly` feed 与 npm 渠道是独立字段，不得互相推导。
- 目标版本的 `engines`、升级指南、数据迁移与平台依赖必须从该精确版本重新读取；未知兼容性按不安全处理。
- Registry 或 feed 失败时可以展示带时间戳的上次成功结果，但不得把缓存结果伪装成本次新检查，也不得自动安装。

## 1. 核心不变量

1. **不误杀**：任何信号发送前必须验证启动批次、PID、PGID、启动时间、可执行路径和 token；禁止 `pkill`、`killall` 或按进程名批量操作。
2. **不伪健康**：只有当前启动批次出现权威就绪日志，且 token 换 Cookie 探测得到预期 `303 + Set-Cookie`，才能显示就绪。
3. **不擅自中断任务**：MVP 任务状态始终未知；自动后台安装只能停在 `READY`，不得停止进程或激活。激活必须由用户显式确认未知风险并停止实例。
4. **不原地覆盖**：DSH release 使用不可变 generation；`current` 只通过原子指针切换。
5. **先备份后切换**：备份未完成、未校验、未通过恢复演练时，不得改变 `current`。
6. **未知状态不破坏**：进程退出、指针切换、备份恢复或数据迁移结果未知时进入 `RECOVERY_REQUIRED`，保留所有 generation、备份和日志。
7. **秘密不扩散**：token、Cookie、API key、grant、凭据文件和备份密钥不得进入普通日志、命令行参数、诊断包正文或未加密备份。
8. **事务可重入**：每个更新阶段有持久化 journal、幂等键和预期状态；重复命令返回已记录结果，不重复产生副作用。
9. **回滚不等于自动降级**：回滚是显式恢复到已备份 generation 的事务，不查询更低版本渠道，不自动安装更低版本。
10. **可验证**：每个状态都必须能追溯到进程证据、健康证据、任务证据、备份清单或 journal 事件。

## 2. 架构与信任边界

### 2.1 角色

| 角色 | 职责 | 不得做的事 |
|---|---|---|
| Manager 主进程 | 实例元数据、UI、更新事务、备份、Keychain、journal、健康与任务证据 | 不直接加载 DSH 第三方插件或原生 addon |
| 每实例 DSHNodeHelper broker | 创建独立子进程组，精确启停 Node/DSH，提供受认证控制通道，Manager 断开后继续运行 | 不解析业务凭据，不记录 token，不按名称找进程 |
| DSH Node 子进程 | 运行精确版本 DSH 与业务任务；属于同用户受信任代码 | Manager 不声称能阻止其访问同用户文件；不向其注入 Manager 秘密 |
| SMAppService | 登录后启动 Manager | 不提供 KeepAlive，不代替 Manager 决定更新、回滚或杀死 DSH |
| 安装流水线 | 在隔离 prefix/cache 中由 npm 下载、校验、安装并执行已披露脚本 | 不接收 DSH 凭据，不修改 current；环境隔离不被视为沙箱 |

Manager 自更新与 DSH 运行时更新使用独立版本号、独立目录和独立状态机。Manager 自更新只能替换 `DSHManager.app`，不得修改 `$DSH_HOME`、runtime/data generation、Profile 或凭据；替换失败必须恢复旧 app。

### 2.2 状态根与锁

Manager 自有状态根与 DSH home 分离，唯一权威布局是 `~/Library/Application Support/DSHManager/`，完整树见 `docs/ARCHITECTURE.md` 第 8.1 节。本文不定义替代路径。

- Manager 启动持有 `locks/manager.lock` 全局单实例租约；第二个进程不得写 manager.json、generation、download 或日志。
- 每个规范化 `DSH_HOME`、`DSH_AGENTS_HOME` 和重叠根分别持有 `locks/roots/<canonical-root-hash>.lock`；Profile 另持 `locks/profiles/<hash>.lock`。锁键不包含 instance ID 或 generation。
- 每个实例另持稳定 `instances/<id>/locks/instance.lock`；更新事务在同一实例 lease 内串行，端口分配持全局 port lock。
- 受管 DSH 运行期间持续持有共享根排他租约；切换 runtime/data generation 不改变锁身份。
- 锁文件不得在进程存活时删除；PID 文件只作诊断，不能替代内核锁。
- Manager 状态目录 `0700`，敏感文件 `0600`；创建时使用 `O_NOFOLLOW`/等价保护，拒绝符号链接逃逸。
- 同一 Session 的官方 `flock` 不得绕过、删除或在写入句柄存活时复制为“一致备份”。

## 3. 进程安全

### 3.1 进程身份记录

每次启动生成不可复用的 `launchId`，并在 Manager 状态根写入启动 journal。进程记录至少包含：

```text
instanceId, launchId, bootId
supervisor: pid, startTime, procPidpath, executableIdentity
child:      pid, pgid, sid, startTime, procPidpath, executableIdentity
runtimeGeneration, exactDshVersion, nodeVersion, nodeAbi, profile
tokenKeychainRef, createdAt, lastValidatedAt, stopReason
```

- `bootId` 使用 macOS boot session UUID，防止重启后记录误匹配。
- `startTime` 使用 `proc_pidinfo(PROC_PIDTBSDINFO)` 提供的秒/微秒值，不得用 Manager 自己的启动时间代替。
- `procPidpath` 必须与预期 Node 可执行文件绝对路径一致；可行时同时记录代码签名 CDHash/Team ID。
- `tokenKeychainRef` 只是 Keychain item 引用，token 本身不得写入普通进程记录。
- DSH 的 Web 启动 token 与 Manager 的进程启动 token 是两种不同秘密，必须分开命名、存储和轮换。

### 3.2 启动协议

1. 获取实例 writer lock 与端口分配 lock，确认没有有效旧进程记录。
2. 创建 `launching` journal，生成 256 位随机进程 token，写入 Keychain。
3. 启动每实例 broker，使其位于独立进程组；broker 再以 `pgid = child pid` 启动 Node，DSH 及其后代继承该进程组。
4. 不使用 shell 拼接命令；环境变量采用允许列表，启动参数使用 typed allowlist并脱敏。
5. broker 通过继承 FD 获得一次性 bootstrap 控制凭据，随后通过权限 `0600` 的 Unix socket + HMAC 挑战响应通信；秘密不通过命令行或日志传递。
6. broker 写入含 child PID/PGID/SID/startTime/path/CDHash 的启动回执；Manager 校验后持久化正式进程记录并 `fsync`。
7. Manager 断开只 detach broker，不停止 DSH。若 Manager 在回执前崩溃，重启后只能根据回执、Keychain 控制/启动 token 和完整进程身份 adopt；无法证明时标记 `unknown`，不得发送信号或重复 spawn。

### 3.3 精确 PID/PGID/startTime/proc_pidpath/token 验证

任何 `SIGTERM`、`SIGKILL` 或进程组信号前，必须依次执行：

1. 检查记录未撤销、`bootId` 匹配、实例锁仍由当前事务持有。
2. 确认 PID 存在，且 `startTime` 与记录逐字段相等。
3. 确认 `proc_pidpath`、PGID、SID 与记录一致；SID/PGID 用于阻止 PID 或进程组复用。
4. 确认可执行文件身份未变化；路径存在但文件被替换不能直接放行。
5. 从 Keychain 读取进程 token，与 Supervisor 做带随机挑战的 HMAC 质询/响应，常量时间比较；不得在通道中发送明文 token。
6. 在信号发送前再次读取进程身份。首选由 Supervisor 在其持有 child handle 的同一进程内复验并发送信号，缩小检查与信号之间的 TOCTOU 窗口。
7. Supervisor 不可用时，只有完整身份、Keychain token 和 bootId 全部匹配的显式恢复流程才可直接操作；自动维护一律拒绝。

验证失败必须记录 `identity_mismatch`，保留记录并进入人工恢复；不得“试着杀一下”。

### 3.4 独立进程组与停止顺序

- 停止时只向已验证的负 PGID 发送信号，不向进程名、端口或目录名派生命令。
- 第一次且仅第一次正常停止发送 `SIGTERM`，同时记录 `termSentAt`。
- 从信号被接受起给予 **10 秒宽限**；官方 DSH 自身最长 5 秒优雅 disposal，Manager 的额外时间用于子代理、PTY 和文件落盘。
- 宽限期内每 100–250 ms 检查 leader、进程组残留和退出状态，不重复发送 `SIGTERM`。
- leader 退出但组内仍有后代时，状态仍是 `stopping`，不能显示已停止。
- 10 秒后仍存活则记录 `stop_timeout`，保持 `stopping`，禁止进入更新。默认不自动升级为 `SIGKILL`。
- 只有用户明确执行“强制停止”并二次确认后，才重新验证身份、发送 `SIGKILL`、等待最多 2 秒并枚举残留；仍有残留则进入 `RECOVERY_REQUIRED`。
- 正常停止必须保存原始退出码、信号、停止原因和每个残留 PID 的证据。

### 3.5 残留、PID 复用与陈旧记录

- Manager 重启时不得因 PID 文件存在就认定进程属于自己；必须重新验证完整身份。
- PID 被复用、路径变化、启动时间变化、PGID/SID 变化或 token 质询失败，都将旧记录标记为 `stale`，绝不发送信号。
- 停止后枚举所有 PID 的 BSD info，按 PGID/SID 查找残留；记录每个残留的 PID、startTime、path 和父级证据。
- 无法证明残留属于本实例时，不杀进程、不删除其文件，进入 `RECOVERY_REQUIRED`。
- 清理 PID 文件、runtime 目录或缓存前，必须确认没有存活进程引用该 generation；清理旧 backup 还必须确认保留策略仍满足可回滚要求。

### 3.6 端口冲突

- 固定端口启动前持 port lock 做绑定预检，并识别现有监听者；预检不能替代 DSH 的真实 bind 结果。
- 遇到 `EADDRINUSE` 时不杀死占用者。若占用者是本实例且身份完全匹配的陈旧进程，提供精确停止入口；否则返回 `port_conflict`。
- DSH bind 失败是启动失败，不能通过“端口能连接”改写为健康。
- 允许 `--port 0`，但必须从当前启动批次就绪日志解析 OS 分配端口，并确认它与实例记录一致。
- 两个实例竞争同一端口时，port lock 保证 Manager 侧分配串行；外部进程造成的竞态仍以 DSH bind 为最终裁决。

## 4. 健康检查与就绪证据

### 4.1 权威就绪信号

官方 DSH 没有 `/health`、`/healthz` 或 `/readyz`。Manager 不得虚构健康端点，也不得把 TCP 端口开放、静态资源 `200`、进程存在或浏览器窗口打开当作健康。

当前启动批次必须同时满足：

1. Supervisor 与 child 身份有效，进程未退出，且未记录 fatal/startup failure。
2. 在当前批次启动日志中捕获 Loader settlement 与 required startup audit 成功后打印的就绪 URL 行。
3. 就绪 URL 可解析，scheme/host/port 与实例配置一致；host 必须是预期 loopback 本地地址，不能含 userinfo 或意外查询参数。
4. 使用该 URL 的 process token 完成认证探测，得到预期 `303` 和有效 `Set-Cookie`。
5. 在更新观察窗口内，可选完成一次最短生命周期 API/remote.mux 认证握手；结果写入 `apiCapability`，失败不撤销由就绪日志 + 303 Cookie 建立的核心 ready，但 UI 必须显示“API 增强探测不可用”。

就绪日志解析失败时保持 `starting` 或 `degraded`，不得猜测端口或扫描其他端口。

### 4.2 303 Cookie 探测

- 请求当前批次的就绪 URL，显式禁止自动跟随重定向；loopback 请求绕过系统 HTTP proxy。
- 默认连接/读取超时 2 秒，单次探测不修改 DSH 数据，不建立持久浏览器会话。
- 预期状态为 `303`，且 `Set-Cookie` 包含非空签名 Cookie；只检查属性与存在性，不持久化 Cookie 值。
- 无 token、错误 token 的负向探测应得到 `401`，不能放宽为成功。
- URL 中的 token、请求头、Cookie、重定向 Location 在捕获、journal、UI 技术详情和诊断导出中全部脱敏。
- `303` 缺少 Cookie、重定向到非预期 host、TLS 校验失败、`401` 或协议握手失败均不得显示就绪。
- 单次连接拒绝、超时或网络抖动进入重试；只有连续失败达到阈值才变更状态。

### 4.3 状态阈值

| 场景 | 默认阈值 | 状态处理 |
|---|---|---|
| 启动到就绪日志 | 120 秒，可按慢速设备配置 | 超时记 `startup_timeout`，保留日志并显示失败证据 |
| 启动期认证探测 | 每 2 秒一次，直到启动截止时间 | 未达到成功条件保持 `starting` |
| 稳态健康探测 | 每 5 秒一次 | 连续 3 次失败转 `degraded`，连续 3 次成功恢复 `ready` |
| 更新后观察 | 至少 60 秒且至少 12 次成功探测 | 任一次 fatal 或连续失败即触发回滚评估 |
| 任务证据 | MVP 无查询来源 | 始终 `unknown`；未来实现要求证据不超过 5 秒 |

健康状态与任务状态必须正交：未来取得完整证据后 `ready + busy` 是有效状态；MVP 只有 `ready + task unknown`，不能因进程健康而推断任务空闲。

## 5. 任务保护与更新准入

### 5.1 任务状态模型

MVP 只有以下任务状态：

```text
unknown : 官方没有第三方任务查询 API，source=unsupported、coverage=none
```

`TaskEvidence` 必须记录 `source`、`observedAt`、稳定原因码和 `coverage=.none`。不得显示任务计数为 0，不得用日志关键词、Session 文件安静、浏览器窗口关闭或 API 200 推断空闲。未来的 `idle`/`busy` 只有取得完整且新鲜证据后才可加入模型。

### 5.2 不实现任务准入锁

Manager 自有 Web Host 与 DSH 之间没有受认证的任务准入代理，也没有官方任务生产请求协议。因此 MVP 不实现 `draining`/`quiesced`、busy 计数、确认后竞态保护或“停止任务并更新”准入流程。任何依赖这些能力的测试和 UI 承诺均不属于 MVP。

### 5.3 自动与手动更新规则

- **自动后台安装**：允许检查、下载、校验、npm 安装和 smoke，并停在 `READY`。不得停止进程、备份 live 数据、切换 current 或激活新版本。
- **手动激活/更新**：运行中实例默认 `DEFERRED(task_unknown)`。用户只能通过独立危险确认选择“任务状态未知，仍要停止并更新”；确认后进入 `STOPPING`，不存在任务准入或竞态复查。
- **停止/重启**：停止前明确显示任务状态未知；强制停止是另一独立危险动作，不复用更新确认。
- **Schedule**：官方退出检查只覆盖本次运行已加载 Session 的 armed reminders；未加载 Session 既不计入，也不会在应用关闭后继续运行。Manager 必须展示这一边界，不能声称检查了所有未来任务。
- **第三方 Desktop**：没有官方任务检查/安装控制 API 时，Manager 只能只读观察；不自动安装或激活，也不接管 Host。

## 6. 更新事务

### 6.1 状态机

```text
IDLE
  → CHECKING
  → UPDATE_AVAILABLE
  → DOWNLOADING
  → VERIFYING
  → STAGING_INSTALL
  → READY
  → PREFLIGHT
  → STOPPING
  → BACKING_UP
  → PREPARING_DATA
  → SMOKE_TESTING
  → SWITCHING
  → RESTARTING
  → HEALTH_OBSERVING
  → COMMITTED(updated)

PREFLIGHT → DEFERRED(task_unknown | space | permission | compatibility | lock)
STOPPING 前取消 → READY；STOPPING 后取消 → 重启旧 activation 后回 READY
切换前失败 → current=old；旧进程已停则重启旧 activation
切换后失败 → ROLLING_BACK → COMMITTED(restoredPrevious) | RECOVERY_REQUIRED
任何不确定状态 → RECOVERY_REQUIRED
```

- `READY` 表示目标 generation 已在旁路安装并完成基本完整性/版本/原生 smoke，但 `current` 仍指向旧版本。
- `PREFLIGHT` 在进入 `STOPPING` 前必须再次执行，不能依赖用户点击更新时的旧结果。
- `COMMITTED(restoredPrevious)` 是回滚成功后的终态，必须记录原事务、失败原因和旧 activation，不得伪装成更新成功。
- `RECOVERY_REQUIRED` 不是失败清理状态；它禁止自动删除、覆盖、启动替代进程或恢复数据，直到用户明确选择恢复动作。

### 6.2 阶段契约

| 状态 | 进入条件 | 必须持久化的证据 | 失败处理 |
|---|---|---|---|
| `CHECKING` | 用户或定时触发 | 请求渠道、Registry ETag、解析时间、请求 ID | 保留 current，显示上次成功检查时间 |
| `UPDATE_AVAILABLE` | 动态解析到 `RegistryCandidate` | 精确版本、SRI、Node 要求；指南标记待获取 | 可自动下载，不把 tag 当身份 |
| `DOWNLOADING` | 用户确认或自动策略允许 | 官方 URL、SRI、已接收字节、内容寻址暂存路径 | 有界重试或保留部分下载；不改变 current |
| `VERIFYING` | 下载完成 | SHA-512 SRI、shasum、family/平台/脚本清单/归档预检 | 任一不符即 fail-closed，隔离暂存物 |
| `STAGING_INSTALL` | 完整性通过 | npm ci/rebuild、临时 prefix、脚本审计/输出、native signature inventory | 不触碰 current；失败清理或隔离 staging |
| `READY` | 旁路安装与基本 smoke 通过 | generation manifest、文件哈希、缓存键、可执行位、升级指南 | 自动后台安装到此为止；可取消，不改变 current |
| `PREFLIGHT` | 用户请求激活 | task unknown 证据、空间、权限、端口、兼容性、备份策略 | task_unknown/空间不足等进入 `DEFERRED` |
| `STOPPING` | 用户明确确认停止 | stop transaction、SIGTERM 时间、进程组退出证据 | 超时保持 stopping；取消须重启旧 activation |
| `BACKING_UP` | 旧进程组已停止且无残留 | backup ID、范围、一致性证据、哈希、密钥引用 | 备份失败不切换；必要时重启旧 activation |
| `PREPARING_DATA` | 备份完整 | 旧/新 data generation、clone/copy 校验、journal | 失败不切换；旧 data generation 不变 |
| `SMOKE_TESTING` | 候选 data generation 就绪 | 候选 activation、临时端口、version/help、原生 smoke、303 Cookie | 失败保持 current=old；清理测试进程 |
| `SWITCHING` | smoke 通过 | 旧/新 activation、唯一 current 指针、rename 前后 journal | 原子切回旧 activation 或 `RECOVERY_REQUIRED` |
| `RESTARTING` | 指针已切换 | 新 launchId、PID/PGID/SID/startTime/path/CDHash/token 引用 | 旧进程未确认退出不得启动新进程 |
| `HEALTH_OBSERVING` | 新进程已启动 | 就绪日志、303 Cookie、API 增强结果、观察起止时间 | 超时或失败进入回滚评估 |
| `COMMITTED` | 观察窗口通过 | 最终 activation、backup 保留策略、审计事件 | 清理前确认无进程引用且备份有效 |

### 6.3 幂等与 journal

每个更新事务分配 `transactionId`，每个阶段操作分配 `idempotencyKey`。命令必须携带 `expectedPhase` 和 `expectedCurrentGeneration`。

- journal 采用 append-only、校验和记录；状态变更先写 intent，再执行副作用，再写 result，并对关键记录 `fsync`。
- 重复命令若 intent/result 已存在，返回已记录结果，不重复下载、备份、发信号或 rename。
- 阶段恢复只接受哈希匹配的 artifact；generation、backup、tarball 或 lockfile 变化即拒绝复用。
- `current` 指针与 journal 不一致时，以指针实际值和进程证据进行 reconciliation，不得盲目重放最后一条命令。
- 一个实例同一时刻只能有一个活动更新事务；用户取消只允许在安全点取消，取消后必须恢复旧进程或进入人工恢复。

### 6.4 runtime/data generation 与 activation 原子切换

- runtime generation 和 data generation 各自不可变；manifest 分别记录 release/Node/SRI/脚本/文件哈希，以及 data parent、home 路径、文件清单和哈希。
- `ActivationRecord` 固定一个 runtime generation 和一个 data generation；实例唯一 `current` 指向 `activations/<activation-id>`。
- 更新先从旧 data generation 创建新 data generation，所有迁移和新写入只发生在新目录；旧 data generation 保持字节不变。
- 切换时创建指向候选 activation 的临时符号链接，校验旧目标，`fsync` 后一次原子 `rename` 替换 `current`，再 `fsync` 父目录。runtime 与 data 不存在双指针中间态。
- 不在运行中的 generation 内覆盖文件，不使用“先删旧再移新”的两步替换，禁止 rename 替换非空数据目录。
- 回滚使用同一原子指针协议指回旧 activation；新 data generation 保留供导出/比较，不自动覆盖或删除。
- 提交前至少保留 current activation、previous activation、其 runtime/data generation 和本次 pre-update backup；清理前确认没有进程、打开文件或测试 staging 引用旧目录。

### 6.5 回滚决策矩阵

| 失败发生点 | 数据是否可能被新版本改写 | 自动动作 |
|---|---|---|
| `SWITCHING` 前 | 否；只写新 data generation | 保持 current=old；若旧进程已停则安全重启旧 activation |
| 指针已切换、新进程未启动 | 否 | 原子恢复 old activation 并启动旧版本 |
| 新进程已启动并写入新 data generation | 是，但旧 data generation 未变 | 原子切回 old activation；保留新 data generation 供导出/比较 |
| 新进程迁移不可逆或兼容性未知 | 新数据可能不可读，但旧数据未变 | 原子切回 old activation，显示新数据保留警告；只有指针/进程结果未知才 `RECOVERY_REQUIRED` |
| 新版本运行后出现新用户写入 | 是，但仅在新 data generation | 不覆盖任何数据；切回 old activation 并保留新 data generation |
| 旧/新进程退出状态、指针或备份恢复结果未知 | 未知 | `RECOVERY_REQUIRED`，不启动替代 Host，不清理任何目录 |

回滚后必须验证：旧版本 `--version`/`--help`、Web 303 Cookie 探测、Session 可读、Schedule/Workspace 可读、凭据权限正确、无进程残留。只有全部通过才能写 `COMMITTED(old)`。

## 7. 备份一致性与恢复

### 7.1 备份范围

| 数据 | 默认策略 |
|---|---|
| Manager 实例元数据、事务 journal、current/上一代指针 | 纳入；journal 中的秘密引用保持为引用 |
| Profile 的 `package.json`、`cordis.patch.yml`、`pnpm-workspace.yaml`、`pnpm-lock.yaml` | 纳入 |
| `$DSH_HOME/cordis.patch.yml`、`.env` | 纳入；`.env` 按敏感数据加密 |
| `$DSH_HOME/.credentials.yaml` | 纳入但只以密文保存；不得出现明文备份副本 |
| browser-session 签名密钥、其他 token/key 文件 | 纳入并加密；路径可存在于加密清单 |
| `sessions/`、`storages/`、`attachments/` | 纳入；必须确认写入进程组停止后一致复制 |
| `$DSH_AGENTS_HOME` | 默认不自动纳入；显示共享风险并由用户显式选择范围 |
| 日志、cache、npm/pnpm store、下载暂存区 | 默认排除 |
| runtime 字节 | 默认排除，但记录精确版本、SRI、lockfile 与 generation manifest |
| 与本次升级无关的用户文件 | 不纳入 |

备份 ID 使用随机 UUID，一经完成不可修改。备份目录 `0700`，文件 `0600`；外部索引只保存 backup ID、时间、大小、状态和 Keychain 引用，不保存敏感路径或内容哈希。

### 7.2 一致性协议

1. 持实例 writer lock、规范化共享根锁与 transaction lock，确认没有其他 Manager 写入者。
2. 确认所有使用目标 data generation 的已知 DSH 进程组已停止且无残留；MVP 没有任务准入层，不能以 `quiesced` 代替停写证据。
3. 枚举进程与打开文件，确认没有存活进程仍打开目标 Session、Profile、storage 或附件；无法确认时备份失败。
4. 在备份目标所在卷创建临时目录，使用不跟随符号链接的复制方式；拒绝越界 symlink、设备文件、FIFO 和异常权限。
5. 保留文件 mode、ACL、xattr、硬链接关系和空目录；对每个文件计算明文 SHA-256，清单本身加密。
6. 对敏感文件不使用可公开验证的裸哈希；清单使用备份密钥派生的 HMAC，避免低熵秘密被离线猜测。
7. 写入加密清单与完整性标记，`fsync` 文件和目录，最后以原子 rename 发布 backup，并写入 `COMPLETE` 标记。
8. 立即恢复到临时目录，解密并逐文件校验哈希、mode 和关键数据可读性；恢复演练失败则备份无效。
9. 只有 `COMPLETE` 且演练通过的备份才能进入 `SWITCHING`。临时备份从不视为可回滚点。

### 7.3 备份加密与密钥

- 默认对整个备份内容使用 AES-256-GCM 分块加密，每次备份生成独立 256 位 DEK；nonce 唯一，chunk 绑定序号与 backup ID。
- DEK 由 Manager Keychain 中的主密钥包装后保存，或直接作为受 ACL 保护的 Keychain item；备份内不得包含明文密钥。
- Keychain item 使用 `AfterFirstUnlockThisDeviceOnly` 或等价策略，禁止 iCloud 同步；自动回滚不弹密码框，但必须校验 Manager 代码签名 ACL。
- 提供单独的恢复密钥导出能力，需二次确认；主密钥与恢复密钥不得同时出现在日志或诊断包。
- Keychain 不可用、解包失败或 HMAC 不符时按备份损坏处理，不得切换或自动恢复。

### 7.4 Disk 空间

- 下载前计算：压缩包、解压 staging、安装 prefix、备份、日志与安全余量；备份前按实际文件大小重新计算。
- 使用 macOS 卷的 important usage available capacity，不以 `df` 的乐观值作为唯一依据；安全余量默认至少为卷可用空间的 10%，并设置下限，可由高级设置调整。
- 每个写阶段监控剩余空间；空间不足时在切换前失败，不自动删除当前 generation、backup 或用户数据。
- 备份写入期间 `ENOSPC` 会留下不完整临时目录；journal 标记 `backup_incomplete`，只有确认无进程引用后才可清理。
- 日志采用有界轮转并预留空间；不得因日志写满导致进程无法完成优雅退出。
- 提交后按保留策略清理旧缓存/旧 generation；活动事务期间禁止清理回滚点。

### 7.5 恢复协议

1. 用户选择 backup 后先预览版本、范围、加密状态、迁移风险和将丢失的升级后数据。
2. 停止当前写入者并验证无残留；恢复过程本身持同一实例锁和规范化共享根锁。
3. 解密、校验 HMAC 与文件哈希，先恢复到新 data generation，再构造候选 activation 并执行 smoke。
4. smoke 通过后仅以一次原子 rename 切换唯一 `current` activation；不得 rename 非空数据目录。任何一步结果不明即停止并进入 `RECOVERY_REQUIRED`。
5. 恢复后验证旧版本、健康探测、Session、Schedule/Workspace、附件和凭据权限。
6. 恢复报告列出已恢复文件、跳过文件、校验结果和保留的当前 data generation；不得静默丢弃冲突文件。

## 8. 凭据与秘密保护

### 8.1 Keychain 边界

Manager 自有秘密统一存入 Keychain：

- 每实例进程启动 token；
- 备份 DEK/包装密钥与恢复密钥引用；
- 用户显式配置的私有 Registry 镜像认证信息；
- 诊断导出密码等临时秘密。

要求：使用独立 service/account 命名，`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，不启用同步，ACL 仅允许当前签名版本的 Manager/helper。Keychain 读取失败时相关自动操作 fail-closed，不能回退到明文文件。

### 8.2 DSH 凭据

- DSH 继续拥有 `$DSH_HOME/.credentials.yaml`；Manager 不把内容解析进 UI 模型，不把它写入自有普通数据库。
- 读取或备份前验证目录 `0700`、文件 `0600`，拒绝 group/other 可读；使用 `O_NOFOLLOW`、`fstat`、`fchmod` 和原子写入避免 symlink/TOCTOU。
- 备份只保存密文；恢复时重新验证权限，权限错误不得自动“修复后继续更新”。
- Manager 启动 DSH 时不把凭据注入环境变量或命令行；继承环境采用允许列表，安装 helper 不得获得 DSH home 凭据路径。

### 8.3 Web token 与 Cookie

- DSH process token 只存在于当前 launch 的 Keychain item、Manager 内存就绪证据和认证请求中；Manager 捕获后立即脱敏原始日志，不持久化到 journal、进程记录或诊断包。
- 启动 token 通过就绪 URL 使用，URL 查询参数在日志、错误对象和 UI 复制内容中必须替换为固定占位符。
- Manager 不管理浏览器 Cookie；认证与会话由 DSH 官方 Web 和系统默认浏览器负责。
- Manager 崩溃后从 Keychain 读取当前 launch token，并结合 broker/child 完整身份 adopt 后重新探测；不得从原始启动日志恢复 token。进程退出后立即删除对应 Keychain item并轮换。

### 8.4 日志与诊断脱敏

- 所有日志经过统一结构化 logger，采用字段允许列表；禁止直接记录 argv、env、HTTP header、URL query、凭据 YAML 或 helper 原始 stdout。
- 默认脱敏 Cookie、Authorization、token、API key、grant、密码、私钥、URL userinfo 与高熵字符串；对嵌套 JSON、异常描述和多行输出递归处理。
- DSH 原始日志只写入受限诊断存储，目录 `0700`、文件 `0600`、有界轮转；普通 UI 日志展示脱敏视图。
- 诊断包生成前后自动扫描已知秘密格式和实际 token 值；任一命中即拒绝导出。
- 用户主动导出凭据文件时，必须与诊断包分离、加密并二次确认；不能因为用户点了“复制诊断”就附带凭据。
- 日志保留默认 7 天或限定总容量，以先到者为准；审计 journal 与更新记录按独立保留策略保存。

## 9. 异常处理、崩溃恢复与 Broker 生命周期

### 9.1 安装与网络异常

- 下载使用内容寻址临时文件和有界指数退避加抖动；网络中断只重试未完成的精确版本，不切换到其他 tag 或更低版本。
- Registry、Node、tarball 或 Manager feed 超时后保留 current 和上次成功证据；部分下载隔离，完整性失败即删除或隔离，不得复用为缓存命中。
- 只接受 HTTPS 官方来源；用户镜像只能加速，必须与官方 SRI 比对。TLS、重定向到非允许 host、SRI 或 family 校验失败均 fail-closed。
- 生命周期脚本由 npm 在隔离 prefix、cache、HOME 和 TMPDIR 中执行，环境变量允许列表化；不得传入 DSH 凭据、Manager Keychain 项或用户 npm 配置。
- 生命周期脚本与 DSH 插件是同用户受信任代码，临时 HOME/环境变量不是沙箱，不能阻止其访问用户 home 或 Manager 元数据。UI 必须在执行前披露脚本清单、同用户权限和风险。
- 安装脚本失败记录退出码、脚本名和脱敏输出；staging 不得发布为 generation，current 不变。安装后审计 generation、native signature inventory 与受保护 Manager 元数据哈希；发现外部变更时停止发布并报告，但不声称完全阻止同用户访问。

### 9.2 Manager 崩溃恢复

Manager 每次启动先进入 recovery reconciliation，再允许自动更新或自动启动实例：

1. 读取所有活动 transaction journal、generation manifest、backup 状态和进程记录。
2. 验证 bootId、Supervisor/child 身份、token 质询、current 指针和打开文件。
3. 对每个事务按最后已确认阶段分类：
   - 切换前：保留 current=old，标记可重试或清理无效 staging；不重复副作用。
   - 指针已切换但新进程未确认：检查新 generation 与进程证据；无法证明时 `RECOVERY_REQUIRED`。
   - 新进程健康且观察完成：补写提交记录；否则继续观察或回滚评估。
   - 备份/恢复结果不明：保留全部目录，禁止自动清理。
4. 对仍存活且身份完整的 DSH 进程执行 adopt，不重新启动第二个实例。
5. 对 PID 复用、token 丢失、路径变化或 Supervisor 已死亡的记录标记 `unknown`，不发送信号。
6. recovery 完成后写审计事件；未完成前 UI 显示“恢复中”，自动更新保持禁用。

崩溃点必须覆盖：journal intent 后、下载中、备份复制中、`COMPLETE` 前、rename 前、rename 后、新进程 spawn 后、健康观察中。每个点都不得出现两个可写 generation 或静默数据覆盖。

### 9.3 Supervisor 崩溃与进程残留

- Supervisor 崩溃不应自动杀死 DSH；Manager 根据完整进程身份采用 child，或保持 `unknown`。
- Supervisor 重启不能直接启动新 child；先检查旧 child/进程组是否仍存在。
- child leader 退出但后代残留时继续按已验证 PGID/SID 处理；不得因 leader 不在了就删除记录。
- `SIGKILL` 后仍有无法归属的残留，进入 `RECOVERY_REQUIRED`，保留 runtime 和日志，禁止清理缓存。

### 9.4 SMAppService 与 Manager 崩溃

- 生产仅使用 `SMAppService.mainApp`；它不提供 `KeepAlive`。Manager 崩溃后不承诺自动重启，DSH broker 继续运行并由用户下次打开或登录时 adopt。
- 用户明确退出并关闭“登录时启动”时，先注销 SMAppService，再按退出选择 detach 或停止实例；关闭窗口不等于退出。
- Manager 与 broker 进程组独立；broker 不因 Manager 崩溃而杀 DSH，DSH 只能由精确停止协议管理。
- MVP 不实现 watchdog、crash-loop safe mode 或 LaunchAgent。若未来增加自动重启，必须作为独立签名组件重新评审权限、节流和恢复语义。
- Manager 每次启动强制执行第 9.2 节 reconciliation；不得仅因上次状态为 `ready` 就直接显示就绪。
- 系统重启后 bootId 改变，旧进程记录全部失效；活动事务按持久化 journal 恢复，绝不沿用旧 PID/PGID。

## 10. 可观测性要求

### 10.1 结构化事件

所有关键事件使用统一 schema：

```json
{
  "schemaVersion": 1,
  "eventId": "<uuid>",
  "timestamp": "<rfc3339-utc>",
  "severity": "info|warn|error|critical",
  "component": "manager|supervisor|installer|launchagent",
  "instanceId": "<id-or-none>",
  "transactionId": "<id-or-none>",
  "launchId": "<id-or-none>",
  "generationId": "<id-or-none>",
  "backupId": "<id-or-none>",
  "phaseFrom": "<state-or-none>",
  "phaseTo": "<state-or-none>",
  "reasonCode": "<stable-machine-code>",
  "durationMs": 0,
  "evidence": {},
  "redactionVersion": 1
}
```

`evidence` 只允许白名单字段，例如 PID/PGID/startTime/path、字节数、重试次数、健康探测状态、备份哈希引用和自由文本错误码。禁止 token、Cookie、Authorization、凭据内容、完整环境变量和未脱敏 URL。

### 10.2 必需指标

- 进程：启动/停止次数与耗时、SIGTERM 超时次数、强制停止次数、残留进程数、身份验证失败数。
- 健康：各探测阶段成功率/延迟、`starting`/`degraded` 时长、303 Cookie 失败分类、启动超时数。
- 任务：MVP 只记录 `unknown` 比例、证据来源 `unsupported`、更新因任务未知 deferred 数；不得记录虚假 busy/idle 计数。
- 更新：各阶段耗时、重试数、回滚数、`RECOVERY_REQUIRED` 数、指针切换失败数。
- 备份：字节数、耗时、空间余量、完整性失败数、恢复演练成功率。
- 凭据：Keychain 失败数、权限拒绝数、脱敏拦截数、诊断导出拒绝数。
- 生命周期：broker detach/adopt 次数、控制认证失败数、Manager 下次启动 reconciliation 次数；不记录不存在的 LaunchAgent/crash-loop 指标。

指标标签只能使用有限枚举与 instance ID，不得把 token、路径查询参数或用户内容放入标签。

### 10.3 审计与用户可见证据

以下事件必须进入不可变审计 journal：进程启停、身份拒绝、broker detach/adopt、任务未知原因、更新阶段变更、备份完成、activation 指针切换、回滚、恢复、Keychain 失败、诊断导出和 SMAppService 状态变化。

UI 状态必须展示证据时间和下一步动作：

- 就绪：当前 launchId、就绪日志时间、最近一次 303 Cookie 成功时间。
- 忙碌/未知：任务来源、证据年龄、覆盖范围和拒绝更新原因。
- 更新中：事务 ID、当前阶段、已用时间、backup ID、旧/新 generation。
- 失败：发生了什么、影响、是否已回滚、保留的备份与诊断入口。
- 恢复中：不确定点、被保留的目录、允许用户执行的明确动作。

错误文案不得只显示“操作失败”；技术详情可折叠，但诊断复制默认脱敏。

## 11. 故障注入测试

### 11.1 测试框架要求

- 进程、网络、磁盘、Keychain、时钟和 rename 必须有可注入故障的测试适配器；生产二进制不得暴露绕过安全校验的开关。
- 使用可控 fake Supervisor/child 覆盖信号、PID 复用、残留和崩溃点；真实 DSH 用于版本、原生 smoke、认证和迁移兼容性验收。
- 每个用例必须断言：current 指针、进程残留、任务状态、备份有效性、journal 事件序列、秘密零泄露，而不只断言 UI 文案。
- 所有测试输出本身必须通过秘密扫描；测试代码与生产代码静态扫描不得出现 `pkill`、`killall` 或按名称批量杀进程。
- 时间相关测试使用可控制时钟验证 10 秒宽限、证据新鲜度和观察窗口，不通过缩短生产安全常量作弊。

### 11.2 进程、健康与任务场景

| ID | 注入场景 | 必须观察到的结果 |
|---|---|---|
| F01 | 旧 PID 已被无关进程复用，startTime 不同 | 标记 stale，零信号，记录 `identity_mismatch` |
| F02 | PID 相同、startTime 相同，但 `proc_pidpath` 不同 | 拒绝操作，不显示已停止 |
| F03 | PGID/SID 与记录不一致或进程组已复用 | 拒绝进程组信号，进入人工恢复 |
| F04 | Keychain token 错误、缺失或 Supervisor 质询失败 | 自动停止/更新拒绝，秘密不日志化 |
| F05 | Manager 在 spawn 后、正式进程记录前崩溃 | 通过启动回执采用或标记 unknown；不重复启动 |
| F06 | child 忽略 SIGTERM | 10 秒内保持 stopping；超时记 `stop_timeout`，不自动更新 |
| F07 | 用户明确强制停止，SIGKILL 后仍有后代 | 枚举并记录残留，进入 `RECOVERY_REQUIRED`，不清理 runtime |
| F08 | leader 退出但子进程仍留在进程组 | 不显示 stopped；只按已验证 PGID/SID 处理 |
| F09 | 目标端口被外部进程监听 | `port_conflict`，不杀占用者，不显示健康 |
| F10 | 两个实例同时申请同一固定端口 | 一个获分配，另一个明确失败；无跨实例信号 |
| F11 | 仅开放 TCP 或返回静态 200，无就绪日志 | 保持 starting/degraded，不得 ready |
| F12 | 伪造/格式错误的就绪日志或错误端口 | 不猜端口，记录解析原因，不 ready |
| F13 | 就绪探测返回 303 但无 Set-Cookie | 认证探测失败，不 ready |
| F14 | 就绪探测使用错误 token 返回 401 | 按认证失败处理；负向测试本身不得泄露 token |
| F15 | 探测发生重定向、代理或 TLS 错误 | 不跟随到非预期 host，不 ready |
| F16 | 网络短暂抖动后恢复 | 单次失败不变 failed；连续失败达阈值才 degraded |
| F17 | 运行中实例触发自动后台安装 | 最多推进到 `READY`；不停止、不备份、不切换、不激活 |
| F18 | 请求自动激活但任务状态未知 | 进入 `DEFERRED(task_unknown)`，不停止、不切换 |
| F19 | 用户确认“未知任务仍停止并更新”后出现新任务 | MVP 无准入锁；确认文案已明确可能中断，停止流程按显式确认执行并记录风险 |
| F20 | API/remote.mux 增强探测不可用 | 核心 ready 可保持，`apiCapability=.unavailable`；不影响显式停止流程 |
| F21 | 第三方 Desktop 任务状态不可见 | 不自动安装/激活，也不接管 Host |
| F22 | 用户确认后 dist-tag 指向新版本 | 事务仍使用确认时固定的精确版本/SRI；不悄悄改目标 |
| F23 | tarball 修改 1 字节或 SRI 缺失 | fail-closed，暂存物隔离，current 不变 |
| F24 | family 版本混装或 Node engines 不满足 | 拒绝安装/启动，指出动态元数据中的具体约束 |
| F25 | 生命周期脚本非零退出或原生组件缺失 | staging 不发布，记录退出码，旧版本继续可用 |
| F26 | Registry/Node/tarball 网络中断或 TLS 失败 | 有界重试；无不安全回退，current 与已安装版本不变 |
| F27 | 下载或 staging 期间磁盘满 | 在切换前失败，保留旧 generation，清理无效临时物 |
| F28 | 备份复制中磁盘满 | backup 不完整，禁止切换；旧进程按安全路径恢复 |
| F29 | 在 STOPPING/BACKING_UP/PREPARING_DATA/SMOKE 后崩溃 | 重启后 current=old，按 journal 恢复旧 activation 或重试 |
| F30 | rename current 后、result journal 前崩溃 | 通过指针与 manifest 对账，不盲目重复切换 |
| F31 | 重复提交同一阶段命令 | 返回已记录结果；无重复信号、备份或 rename |
| F32 | 新 generation smoke 失败 | current=old，测试进程清理，旧版本重启并验证 |
| F33 | 切换后新进程健康探测持续失败，迁移可逆 | 自动恢复 old 指针与备份，验证后 `COMMITTED(old)` |
| F34 | 切换后发生不可逆/未知迁移 | `RECOVERY_REQUIRED`，不自动覆盖数据，保留全部副本 |
| F35 | 新版本运行后产生新用户写入 | 禁止自动数据回滚，提示保留新数据或显式恢复备份 |
| F36 | backup 密文、HMAC 或文件哈希损坏 | 备份无效；未切换则中止，已切换则人工恢复 |
| F37 | 恢复过程中 rename 结果未知 | 立即停止，进入 `RECOVERY_REQUIRED`，不清理新旧数据 |
| F38 | `.credentials.yaml` 或目录权限过宽 | 拒绝读取/备份/更新，不静默修复后继续 |
| F39 | 日志、异常或诊断包含 token/Cookie/API key | 导出前扫描命中即拒绝；普通日志零命中 |
| F40 | Keychain 不可用或 ACL 拒绝 | 相关自动操作 fail-closed，不回退明文 |
| F41 | 备份/安装路径出现 symlink escape、绝对路径或设备文件 | 拒绝且不写出目标根；记录安全事件 |
| F42 | Manager 崩溃但 DSH 仍存活 | 重启后精确 adopt，不重复启动；证据过期则 unknown |
| F43 | Manager 反复手动/登录启动且 broker 已存在 | 每次 adopt 而非重复 spawn；控制协议不兼容时 `RECOVERY_REQUIRED`，不进入不存在的 safe mode |
| F44 | 系统重启发生在活动事务中 | 旧 PID/PGID 全部失效，按 journal 恢复；不发送旧信号 |
| F45 | 用户按 README 显式替换 Manager app（MVP 无自更新） | 仅 app 字节变化；DSH home、runtime/data generation、Profile、凭据哈希不变；下次启动 adopt 已有 broker |
| F46 | 存在陈旧 PID 文件但无对应进程 | 标记 stale，不发送信号；在锁保护下清理诊断记录 |
| F47 | 尝试在进程残留时清理 runtime/cache | 清理被拒绝，记录引用证据并进入恢复流程 |

## 12. 发布门禁

只有以下条件全部满足才能发布：

- F01–F47 在自动化故障注入环境通过，且每个 journal 边界都有崩溃恢复用例。
- 在真实 Apple Silicon macOS 上完成至少一次真实 DSH 安装、启动、停止、更新、回滚、备份恢复、Manager 崩溃后 broker adopt 与 SMAppService 登录验收。
- 静态扫描确认生产代码无 `pkill`、`killall`、按名称批量杀进程或硬编码当前 npm 映射。
- 日志与诊断包秘密扫描零命中；Keychain、文件权限、符号链接与备份加密测试通过。
- 所有更新都重新读取目标精确版本的升级指南；不可逆迁移有明确禁止自动回滚的门禁。
- 可观测性事件、指标、审计 journal 和 UI 证据字段已实现，故障时能回答“发生了什么、影响、下一步”。
- 签名、公证、Gatekeeper 与 DMG 校验按 `docs/DSH-AUDIT.md` 第 9 节执行。

## 13. 依据

- `PRODUCT.md`：产品目标、安全优先、真实状态、可恢复与动态渠道约束。
- `docs/DSH-AUDIT.md` 第 4–7 节：Node/安装隔离、认证与健康检查、多实例进程边界、更新与备份回滚基线。
- `docs/DSH-AUDIT.md` 第 10 节：风险登记、验收测试与发布门禁；本文以 F01–F47 扩展其故障注入覆盖。
