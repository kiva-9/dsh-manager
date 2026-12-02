# DSH Manager 审计报告

- 报告日期：2026-12-02
- 审计对象：`@deepseek-ai/dsh` npm 发布物、`deepseek-ai/deepseek-harness` 官方源码，以及未来 DSH Manager 的设计与交付边界。
- 文档状态：可作为 Manager MVP 的架构基线；不代表现有 Manager 实现已通过验收。
- 工作区结论：项目工作区当时仅有本地工作记录，没有 Manager 源码、`package.json`、`AGENTS.md` 或 Git 仓库。因此本报告区分“官方已核验事实”与“Manager 建议”，不把建议写成既有实现。

## 0. 证据基线与阅读约定

### 0.1 固定证据

官方源码固定在提交 `841f76d3c51966375ebed9b25512ebce4ac02079`，本地只读镜像为 `/tmp/dsh-audit-repo`。本文用 `[S:路径:行号]` 表示该提交下的源码证据，用 `[N:路径]` 表示 npm 审计临时证据。源码文件可通过以下 URL 模式复核：

```text
https://github.com/deepseek-ai/deepseek-harness/blob/841f76d3c51966375ebed9b25512ebce4ac02079/<路径>
```

npm 审计材料位于 `/tmp/dsh-npm-audit.XJSYLU`。Registry 快照时间为 `2026-12-02T04:02:42Z`；本文不把该快照中的版本值或 dist-tag 映射写成产品常量。Registry packument 的响应头显示 `Cache-Control: public, max-age=300`，并带有 ETag 与 Last-Modified。[N:registry.headers:2,10-12]

### 0.2 动态事实规则

以下内容必须在运行时重新获取，不得从本文或二进制中硬编码：

- npm dist-tag 到精确版本的映射；
- 每个精确版本的 `engines`、`dependencies`、`optionalDependencies`、`os/cpu`、tarball URL、SRI 与 shasum；
- Desktop 的 `stable` / `nightly` feed 内容；
- 升级指南、数据格式兼容性和平台可选依赖集合。

可复用命令：

```sh
npm view @deepseek-ai/dsh dist-tags --json
npm view @deepseek-ai/dsh@'<exact-version>' \
  version engines dist.tarball dist.integrity dist.shasum \
  dependencies optionalDependencies os cpu --json
```

### 0.3 证据强度

- **已核验**：可由固定提交源码、Registry 元数据或审计命令直接复核。
- **推导**：由已核验行为得出的 Manager 设计结论。
- **未验证**：需要真实安装、真实签名凭据、真实网络或运行中实例才能确认。

## 1. 执行摘要与关键决策

1. **版本模型**：把 `@deepseek-ai/dsh` 与 `@deepseek-ai/dsh-*` 视为同一 release family；安装始终固定精确版本，并校验 family 内部依赖精确等于顶层版本。vendor 与 native 是独立版本线。[S:scripts/release/families.ts:346-385,414-425]
2. **渠道模型**：npm dist-tag 只是可变指针，不是稳定性承诺；Desktop 的 `stable` / `nightly` 是另一套更新 feed 渠道，且与版本后缀独立。Manager 必须分开展示“npm 来源渠道”和“Desktop 更新渠道”。[S:scripts/release/families.ts:380-385] [S:apps/desktop/README.zh.md:319-321]
3. **运行时**：Manager 不使用系统 Node、全局 npm 或用户 shell 的包管理器状态；为每个 DSH 版本选择满足 `engines` 的隔离 Node，并记录 Node 版本/ABI。[S:package.json:8-10] [S:apps/cli/package.json:193-195]
4. **安装**：在临时 prefix、临时 cache/config 中生成完整 lockfile 并安装；仅接受 Registry 元数据中的官方 tarball URL；每个 tarball 按 SHA-512 SRI fail-closed 校验。[N:registry.json] [N:resolve-latest/package-lock.json]
5. **生命周期脚本**：顶层包 `scripts={}` 不等于完整依赖树无脚本。`node-pty`、`koffi`、`protobufjs`、`@deepseek-ai/dsh-subprocess-local` 等带有安装脚本；运行时安装不能全局使用 `--ignore-scripts`。[N:dependency-meta/koffi-3.1.1.json] [N:dependency-meta/node-pty-1.2.0-beta.15.json] [N:dependency-extracted/deepseek-ai__dsh-subprocess-local-0.2.2-rc.5/package/scripts/ensure-spawn-helper.mjs:1-16]
6. **隔离**：`DSH_HOME` 不是完整实例隔离；`DSH_AGENTS_HOME`、Profile、会话、凭据、存储、附件和计划任务有独立共享边界。完整隔离必须同时隔离两个 home，并禁止共享保留的 `desktop` profile。[S:packages/util/home-paths/src/index.ts:124-152] [S:apps/desktop/README.zh.md:126-132,148-152]
7. **健康检查**：官方 Web 没有专用健康端点。Manager 应以“Loader settlement + startup audit 后打印的就绪 URL”为权威就绪信号，再做不跟随重定向的 token 换 Cookie 探测；不得把 TCP 端口开放当作健康。[S:packages/bundle/web-app/src/index.ts:228-263] [S:packages/host/authentication-token/src/browser-auth.ts:321-365]
8. **进程安全**：Desktop 单实例锁按 Electron `userData` 而不是 `DSH_HOME`；Profile 锁是 PID 文件锁；Session 写锁才是内核级 `flock`/Windows semaphore。Manager 需要自己的跨进程写入锁，不能只依赖 PID 文件。[S:apps/desktop/src/main.ts:1692-1694] [S:apps/desktop/src/project-manager.ts:92-128] [S:packages/session/session-persistence-jsonl/src/lease.ts:1-27]
9. **更新**：Manager 必须实现“旁路安装 → 备份 → smoke → 原子切换 → 健康观察 → 提交”的事务状态机。官方 Desktop 只在安装交接前恢复旧 Host，不提供成功升级后的自动降级；feed 回滚也只恢复 YAML。[S:apps/desktop/README.zh.md:292-296] [S:apps/desktop/publishing/ci/README.zh.md:118-126]
10. **交付**：macOS Manager 建议采用原生 SwiftUI/AppKit 壳与受限 Node helper，而不是再套一层 Electron；DMG 必须 Developer ID 签名、Hardened Runtime、公证并 stapling，Actions 发布必须经过 Environment 审批和原机构建产物路由。[S:apps/desktop/packaging/README.zh.md:181-195] [S:.github/workflows/macos-package.yml:59-83,157-170]

## 2. 冲突裁决与不确定项

### 2.1 冲突裁决

| 冲突或表面矛盾 | 证据 | 裁决 |
|---|---|---|
| 发布脚本把 prerelease 写到 `next`，但 Registry 快照中 `latest` 也指向预发布 | [S:scripts/release/families.ts:380-385] [N:dist-tags.json] | `latest` 不能解释为稳定版；渠道标签不是 semver 稳定性保证。历史 dist-tag 操作无法从公开数据还原。 |
| 顶层 tarball 是纯 JS/TS/docs，但完整安装含原生模块 | [N:latest-files.txt] [N:resolve-latest/package-lock.json] | 只审计顶层包会漏报原生与生命周期风险；Manager 必须审计完整 lockfile。 |
| lockfile 解析使用 `--ignore-scripts`，运行时也需要原生组件 | [N:resolve-latest/package-lock.json] [N:dependency-meta/node-pty-1.2.0-beta.15.json] | `--ignore-scripts` 仅用于元数据解析；真正安装要在隔离目录中执行已审计的必要脚本。 |
| 同一 `DSH_HOME` 看似可启动多个实例 | [S:apps/desktop/README.zh.md:126-132] [S:packages/session/session-persistence-jsonl/src/lease.ts:1-27] | 多进程可共享部分产品数据，但不等于完整隔离；同一 Session 同时只有一个写者。 |
| Desktop 有单实例锁，但仍可能与其他 `userData` 的 Desktop 共用 profile | [S:apps/desktop/src/single-instance.ts:16-25] [S:apps/desktop/README.zh.md:129] | 单实例锁不覆盖所有 profile 冲突；Profile 准备/恢复另有 PID 文件锁。 |
| Web 有 HTTP 服务，但没有健康端点 | [S:packages/bundle/web-app/README.md:125-127] [S:packages/bundle/web-app/src/index.ts:228-263] | 使用就绪日志加认证探测；不要虚构 `/health`。 |
| npm 有 `latest/next/alpha`，Desktop 有 `stable/nightly` | [S:scripts/release/families.ts:380-385] [S:apps/desktop/README.zh.md:319-321] | 两套渠道命名、所有者和更新语义不同，Manager 数据模型必须分字段保存。 |
| 官方更新失败会恢复旧 Host，因此被认为“支持回滚” | [S:apps/desktop/README.zh.md:292-296] | 仅覆盖安装交接前失败；成功升级后客户端禁用自动降级，Manager 不能据此假设官方提供完整回滚。 |
| 审计 JSON 在日志章节中途截断 | 用户输入材料 | 第 4–7 节依据固定官方源码独立补齐；截断部分不被当作已审计事实。 |

### 2.2 不确定项

- dist-tag 是动态数据；本文只证明其可变性，不固定当前映射。
- 只检查了部分 npm attestation 端点，均未获得可用的 provenance；未验证 `dist.signatures` 的完整密码学签名链。[N:npm-attestation-dsh.json] [N:npm-attestation-dsh-alpha.json]
- npm 审计未执行包内 install/postinstall，也未启动真实 DSH；原生模块动态加载仍需 Manager 验收测试覆盖。
- 完整 lockfile 在 macOS arm64、特定 Node/npm 下解析；其他平台、架构或 Node 版本可能得到不同可选依赖集合。
- 官方源码可能在本报告日期之后变化；所有行为以固定提交为证据，Manager 升级前必须重新读取目标版本的升级指南。
- 官方 Desktop 没有面向第三方 Manager 的公开任务检查/安装控制 API；Manager 对非自有 Desktop 实例只能做有限观察，不能安全地代替其 Host 做任务准入。
- 本次没有可用的 Apple 签名证书、公证凭据或真实 Manager 工程，因此构建、签名、DMG 与 Actions 方案尚未端到端执行。
- macOS UI 方向来自源码结构和平台规范，未对既有 Manager 界面做截图评审，因为当前工作区没有 UI 实现。

## 3. 官方 npm 动态渠道与版本模型

### 3.1 已核验事实

- Registry 提供 `dist-tags`、每个精确版本的 tarball URL、SHA-512 SRI、SHA-1、发布时间、engines、bin、依赖与 publishConfig。审计快照中所有已发布版本都带 prerelease 后缀，证明 `latest` 不保证稳定。[N:registry.json]
- 官方发布脚本对 `alpha` / `canary` 使用同名 dist-tag，其他 prerelease 使用 `next`，稳定版省略显式 tag 从而使用 npm 默认 `latest`。[S:scripts/release/families.ts:380-385]
- `release-publish.yml` 只由 `workflow_dispatch` 触发；默认校验 `dsh-v*` tag。`pack` job 构建并验证安装，`publish` job 在 `npm-publish` Environment 中上传同一批 tarball。[S:.github/workflows/release-publish.yml:1-5,39-77,133-182]
- 发布脚本先查 Registry：同版本同 integrity 跳过，同版本不同 integrity 失败；临时错误有界重试。[S:scripts/release/publish.ts:139-167,199-220]
- DSH family 覆盖 `packages/*/*` 与 `apps/*`，成员必须共享同一版本；打包后 `@deepseek-ai/dsh-*` 内部依赖必须精确等于顶层版本。vendor 与 native 是独立序列。[S:scripts/release/families.ts:346-385,414-425]
- 顶层 tarball 主要包含 JS/maps/types、src、docs 与 LICENSE，不含平台二进制；完整依赖树才包含 `node-addon-system`、`sharp`、`node-pty`、`ripgrep`、`koffi` 等平台组件。[N:latest-files.txt] [N:resolve-latest/package-lock.json]

### 3.2 Manager 版本模型

Manager 应把“用户选择”与“可复现安装”分开：

```text
SourceChannel = npm dist-tag 的用户可见名称
ResolvedRelease = {
  channel, resolvedVersion, semverPrerelease,
  tarballUrl, integrity, shasum,
  lockfileHash, engines, os, cpu,
  familyVersion, optionalDependencySet,
  lifecycleScriptSet, resolvedAt, registryEtag
}
Instance.installedRelease 只保存 ResolvedRelease，不保存可变 tag 作为安装身份。
```

执行规则：

1. 用户选择渠道后，Manager 立即查询 Registry 并展示将安装的精确版本、预发布标识、Node 要求和变化摘要。
2. 确认后写入 `resolvedVersion`；后续下载、缓存、安装、回滚均使用该精确版本。
3. 安装前验证所有 `@deepseek-ai/dsh` / `@deepseek-ai/dsh-*` 依赖与顶层版本一致；不一致即拒绝。
4. 同一渠道指向新版本时，只标记“有更新”，不自动改动已安装实例。
5. 渠道切换不得自动降级；跨 rc/alpha/稳定线必须显式确认并重新评估数据兼容性。
6. Registry 元数据缓存使用 ETag/Last-Modified 条件请求；dist-tag 查询采用短 TTL 或 `no-cache`，安装身份一旦解析即固定。[N:registry.headers:10-12]

### 3.3 版本解析伪代码

```ts
const tags = await registry.distTags(packageName)
const exact = tags[requestedChannel]
if (!exact) fail('channel has no resolved version')

const packument = await registry.packument(packageName, { etag })
const manifest = packument.versions[exact]
assert(manifest?.dist?.integrity, 'missing SRI')
assert(satisfies(nodeVersion, manifest.engines.node), 'incompatible Node')

const lock = await resolveLockfile({
  packageSpec: `${packageName}@${exact}`,
  registry: officialRegistry,
  isolatedCache: true,
  runLifecycleScripts: false,
})
validateFamilyVersions(lock, exact)
validatePlatformSet(lock, process.platform, process.arch)
persistResolvedRelease(instance, { ...manifest, lockfileHash: sha256(lock) })
```

## 4. Node、安装来源与缓存策略

### 4.1 Node 运行时

官方 CLI 的 Node 要求随版本变化；审计样本曾出现不同的 Node 24/26 semver 范围，当前源码要求也必须从目标包 `engines` 读取，不能假定系统 Node 可用。[N:latest/package/package.json:183-185] [N:alpha/package/package.json:189-191] [S:apps/cli/package.json:193-195]

Manager 决策：

- Manager 原生进程与 DSH 子进程分离；DSH 只能由 Manager 捆绑的 Node helper 启动。
- Node 与 DSH 解耦版本化：`runtimes/node/<node-version>-<abi>-<os>-<arch>/`。
- 每个 DSH release 记录实际使用的 Node 版本、ABI、下载 URL、SHA-256 与签名/公证状态。
- 若两个已安装 DSH 版本需要不兼容的 Node，则并存两个 Node；不要为了省磁盘强行共享。
- 启动前用目标 DSH 的 `engines.node` 做 semver 校验；不满足时阻止启动并给出升级/切换入口。
- 不读取或修改用户全局 npm 配置；包操作使用临时 `NPM_CONFIG_USERCONFIG`、`NPM_CONFIG_GLOBALCONFIG`、cache 与 prefix。

### 4.2 安装来源与完整性

允许的来源：

- `https://registry.npmjs.org/` 的官方 packument 与 `dist.tarball`；
- Manager 自己的签名更新 feed；
- 用户显式添加且单独确认的镜像源；镜像只能加速，必须与官方 SRI 比对。

安装流水线：

1. 在临时目录解析完整 lockfile，使用 `--ignore-scripts` 防止解析阶段执行代码。
2. 校验 lockfile 中每个包 URL、SRI、family 版本、平台约束与生命周期脚本清单。
3. 下载到内容寻址暂存区，逐个复核 SHA-512 SRI；失败即删除并中止。
4. 安全解包：只允许 `package/` 前缀，拒绝绝对路径、`..`、链接逃逸、设备文件与异常权限。
5. 在隔离 prefix 中执行必要生命周期脚本；保留 `bin`、`spawn-helper`、`rg` 等可执行位。
6. 运行 `dsh --version`、`dsh --help`、Web 启动/停止与原生 smoke；通过后原子发布该 release 目录。

Registry SRI 校验示例：

```sh
node -e '
  const fs = require("node:fs");
  const crypto = require("node:crypto");
  const [tgz, expected] = process.argv.slice(1);
  const actual = "sha512-" + crypto.createHash("sha512")
    .update(fs.readFileSync(tgz)).digest("base64");
  if (actual !== expected) throw new Error("SRI mismatch");
  console.log("SRI verified");
' "$TGZ" "$EXPECTED_SRI"
```

### 4.3 缓存策略

缓存分层：

- **Registry 元数据缓存**：packument、ETag、Last-Modified；短 TTL。
- **内容寻址 tarball 缓存**：键为 SRI；不可变。
- **安装产物缓存**：键至少包含 exact version、完整 lockfile hash、Node 版本/ABI、os/arch、平台可选依赖集合、生命周期脚本策略。
- **备份缓存**：独立目录与保留策略，不复用安装缓存。

缓存键示例：

```text
dsh-install-v1 |
  name=@deepseek-ai/dsh |
  version=<exact> |
  lock=<sha256> |
  node=<version>-<abi> |
  platform=<os>-<arch> |
  optional=<sorted-set-hash> |
  scripts=<sorted-script-set-hash>
```

禁止：

- 以 `latest`、`next`、`alpha`、`stable`、`nightly` 作为已安装产物缓存键；
- 跨 arm64/x64 复用带原生模块的安装目录；
- 缓存命中后跳过 SRI、family 或 Node 校验；
- 把含凭据的 `$DSH_HOME` 与公开 tarball 缓存混放。

缓存清理应按“最后使用时间 + 保留当前版本 + 保留回滚版本”执行；删除前必须确认没有运行中的进程引用该目录。

## 5. CLI、DSH_HOME、Profile、认证、Web 与健康检查真实行为

### 5.1 CLI 命令与退出语义

- 启动器只解析自身参数，第一个不认识的 token 开始属于应用参数。启动器参数包括 `-V/--version`、`--profile`、`--from-default-profile`、可重复 `--patch`、`--dump-config`、`--dump-default-config`、`--dump-config-schema`。[S:apps/cli/src/args.ts:156-219]
- `dsh <name>` 是 `--profile <name>` 的简写；首位 `plugin` 保留给插件管理，剩余参数原样交给 pnpm。[S:apps/cli/src/args.ts:197-219]
- `desktop` profile 名称大小写不敏感地保留给 Electron；普通 npm CLI 不允许启动或 dump 它。[S:apps/cli/src/args.ts:93-97]
- Web 参数包括 `--host`、`--port`、`--public-url`、可重复 `--trusted-host`、成对 TLS 参数与 `--no-open`；headless 有任务位置参数、`--json`、`--session-id`、权限/审批策略与 `--add-dir`。[S:docs/cli-help.md:110-125,147-148,183-199]
- 帮助与版本退出 0；参数错误、StartupError、未捕获异常退出 1；headless 只有最终 completed 才退出 0；plugin 保留 pnpm 退出码。[S:apps/cli/src/bin.ts:31-70] [S:packages/bundle/headless/src/index.ts:279-285,423-428]
- SIGTERM 普通停止退出 0，SIGINT 退出 130；首次信号触发最长 5 秒优雅 disposal，第二次信号立即强制退出。没有 SIGHUP 重启语义。[S:apps/cli/src/process-shutdown.ts:4,52-75] [S:apps/cli/src/profile-boot.ts:303-320]

Manager 必须保存子进程的原始退出码、信号、启动参数分类和停止原因，不能把所有非零退出都显示为“崩溃”。

### 5.2 DSH_HOME 与共享 Agent 配置根

- `DSH_HOME` 优先级：显式配置 > 非空环境变量 > `~/.dsh`；空或纯空白值视为未设置，支持 `~` 展开并解析为绝对路径。[S:packages/util/home-paths/src/index.ts:70-80,101-109,124-136]
- `DSH_AGENTS_HOME` 独立解析，默认 `~/.agents`，刻意位于 `DSH_HOME` 之外，供其他 Agent 工具共享。[S:packages/util/home-paths/src/index.ts:139-152]
- 完整实例隔离必须同时隔离 `DSH_HOME` 与 `DSH_AGENTS_HOME`；只设置 `DSH_HOME` 会继续共享 Agent 配置。

常见数据落点：

| 数据 | 默认位置 | 证据 |
|---|---|---|
| Profile | `$DSH_HOME/profiles/<name>/` | [S:packages/boot/app-boot/src/profile.ts:39-43] |
| Session | `$DSH_HOME/sessions/<project-key>/<encoded-id>/session.v4.jsonl.zstd` | [S:packages/bundle/base/cordis.patch.yml:142-145] |
| 共享 JSON storage | `$DSH_HOME/storages` | [S:packages/workspace/workspace/src/spec.ts:76-84] |
| Schedule | `$DSH_HOME/storages/schedule.json` | [S:packages/schedule/schedule/src/storage.ts:135-138] |
| Workspace | `$DSH_HOME/storages/workspace.json` | [S:packages/workspace/workspace/src/spec.ts:76-84] |
| 凭据 | `$DSH_HOME/.credentials.yaml` | [S:packages/credentials/credentials-local/src/index.ts:1-34] |
| 附件 | `$DSH_HOME/attachments/v1` | [S:packages/attachment/attachment-local/src/index.ts:189-194] |
| 启动诊断 | `$DSH_HOME/logs/startup-<timestamp>-<uuid>.log` | [S:apps/cli/src/bin.ts:31-70] |

### 5.3 Profile、配置与环境层

- Profile 至少包含 `package.json`、`cordis.patch.yml`、`pnpm-workspace.yaml`；启动会重写空 `cordis.yml` 作为 Loader include 根。[S:packages/boot/app-boot/src/profile.ts:39-43,194-200]
- 有效组合顺序：bundle patches → profile `cordis.patch.yml` → `$DSH_HOME/cordis.patch.yml` → `--patch` overlays → telemetry opt-out；patch 替换目标行完整 config，不深合并。[S:apps/cli/src/profile-boot.ts:210-234]
- `web/headless/sdk/sdk-minimal/acp` 可首次自动初始化；其他缺失 profile 要求先通过插件管理创建。[S:apps/cli/src/profile-boot.ts:107-175]
- `--from-default-profile` 是破坏性重置：旧目录先移到 staging，成功后删除旧 package、node_modules 与用户 patch；成功重置不保留插件或本地修改。[S:apps/cli/src/profile-boot.ts:107-175] [S:docs/upgrade-guide/v0.2.1-alpha.2/from-default-profile-replaces-target/guide.md:12-20]
- 启动环境优先级为继承 `process.env` > 调用目录 `.env` > `$DSH_HOME/.env`；文件不能覆盖已继承变量，bootstrap 名称受限制。[S:packages/boot/app-boot/src/index.ts:138-172,211-280]
- Web Settings 直接编辑当前 Profile 的 `cordis.patch.yml`，使用 Profile `package.json` 文件锁与 HMR 串行化，写入 mode `0600`。[S:packages/boot/config-editor/src/index.ts:209-215,248-281]
- 旧 `$DSH_HOME/settings.yaml` 会在 Loader settlement 后改名为 `settings.yaml.imported`，再迁移可接受 section；失败 section 留在 renamed 文件并记录警告。[S:packages/settings/settings/src/index.ts:238-257,289-296,378-422]

Manager 不应另造一套 Settings 数据库；应读取、备份并原子编辑官方 patch 文件，或通过官方 API 修改。

### 5.4 认证与凭据

- 通用凭据文件为 `$DSH_HOME/.credentials.yaml`，version 1；解析优先级为 managed file > 继承环境 > 调用目录 `.env` > `$DSH_HOME/.env`。文件不会被物化到 `process.env`。[S:packages/credentials/credentials-local/src/index.ts:1-34,60-93,114-145]
- POSIX 上凭据文件若存在 group/other 权限会在读取前拒绝；写入使用 `0600`、目录 `0700`，并有跨进程 writer lock。[S:packages/credentials/credentials-local/src/index.ts:167-229]
- DeepSeek 账号 grant 位于 `records` 的 `deepseek-account-platform/default`；device id 位于 `deepseek-account-platform/device`。[S:packages/account/deepseek-account/src/index.ts:33-36,192-200]
- 浏览器账号授权使用 loopback HTTP callback、PKCE 与一次性 state；推理 token 只发往配置的 inference origin。[S:packages/account/deepseek-account/src/index.ts:481-496,734-827]
- Web 进程启动 token 随机生成且只在内存中；浏览器会话签名密钥持久化在 `client-connection/browser-session`。[S:packages/host/authentication-token/src/browser-auth.ts:237-253] [S:packages/host/authentication-token/src/index.ts:51-79]

Manager 安全要求：

- 启动 token、Cookie、API key、grant 不写入普通日志、命令行参数或备份清单正文。
- Manager 自有副本可存入 Keychain；备份 `.credentials.yaml` 时必须保持 `0600` 并加密或明确提示用户保护。
- 日志默认脱敏；用户主动复制诊断时才允许附带单独导出的凭据文件，且需二次确认。

### 5.5 Web 启动、监听与认证入口

- 正式 Web 只能通过 `dsh web` / `dsh --profile web` 或等价源码脚本启动；bare Vite serve 被拒绝，因为缺少 `window.__DSH_BOOT__`。[S:docs/development.md:192-203] [S:apps/web/vite.config.ts:12-14,47-54]
- 默认监听 `127.0.0.1:3080`；`--port 0` 由 OS 分配；`--host` 只接受具体本地 IP 字面量，拒绝通配地址。[S:packages/bundle/web-app/cordis.patch.yml:196-205] [S:packages/bundle/web-app/src/startup.ts:59-70,91-123]
- TLS cert/key 必须成对，读取一次，无效即失败且不回退 HTTP。[S:packages/bundle/web-app/src/startup.ts:91-123]
- `GET /?token=<process-token>` 返回 303，设置签名 Cookie 并跳转 `./`；无效 token 返回 401。[S:packages/host/authentication-token/src/browser-auth.ts:321-365]
- API 客户端用 `GET /connect?token=...&interactions=answer|none` 换 v2 Cookie，302 到 `./api/remote.mux`；同一 API Peer 只允许一个 remote.mux socket。[S:packages/host/authentication-token/src/browser-auth.ts:375-409] [S:packages/client/connection/src/index.ts:122-135]
- shipped Web 不提供 CORS 放行；Host/Origin fence 会拒绝跨站请求，`Sec-Fetch-Site: cross-site` 与 `Origin: null` 也被拒绝。[S:packages/client/connection/src/api-request-trust.ts:121-151]

### 5.6 健康检查真实边界

官方没有专用 `/health`、`/healthz` 或 `/readyz`。权威就绪信号是 Loader settlement 与 required startup audit 通过后打印的 `dsh web: URL` 行；浏览器打开也发生在就绪后。[S:packages/bundle/web-app/src/index.ts:228-263] [S:packages/bundle/web-app/README.md:125-127]

Manager 推荐探测顺序：

1. 子进程仍存活，且未记录 fatal/startup failure；
2. 已捕获就绪 URL；解析失败则判为 degraded，不猜端口；
3. 对就绪 URL 发起不跟随重定向的认证探测，期望 303 + `Set-Cookie`，且不记录 token；
4. 可选建立最短生命周期 API 连接，确认 `/api` 或 remote.mux 可认证；
5. 连续失败才进入 failed；单次网络抖动保持 starting/degraded 并重试。

不得用以下条件单独判定健康：端口可连接、静态资源 200、进程存在、浏览器窗口打开。

## 6. 多实例与进程安全边界

### 6.1 官方锁与隔离矩阵

| 范围 | 官方机制 | 保护内容 | 不保护内容 | 证据 |
|---|---|---|---|---|
| Desktop 应用实例 | Electron `requestSingleInstanceLock()`，按 `userData` | 同 userData 的 Desktop 壳 | 不同 userData、CLI、Web、profile 文件 | [S:apps/desktop/src/single-instance.ts:16-25] |
| Desktop profile 准备/恢复 | `$DSH_HOME/profiles/desktop/lock`，内容为 PID | 准备与恢复互斥 | 内核级锁、PID 复用安全、所有 profile 写入 | [S:apps/desktop/src/project-manager.ts:92-128] |
| Profile 配置编辑 | Profile `package.json` 文件锁 + HMR 串行化 | 配置 patch 写入 | 任意第三方进程、所有 profile 操作 | [S:packages/boot/config-editor/src/index.ts:209-215] |
| Session 持久化 | POSIX `flock(session.lock)` / Windows named semaphore | 同一 Session 单写者 | 整个 DSH_HOME、不同 Session、Schedule/Workspace | [S:packages/session/session-persistence-jsonl/src/lease.ts:1-27] |
| 凭据 | 文件权限 + writer lock | 凭据文件读写 | 所有 DSH 状态 | [S:packages/credentials/credentials-local/src/index.ts:167-229] |
| 插件市场缓存 | 进程内串行 + 文件锁/清理 | 同一缓存仓库操作 | 全局实例互斥 | [S:packages/boot/plugin-market/src/repository-cache.ts:275-292] |

### 6.2 Manager 必须建立的边界

1. **一个实例一个写入者**：Manager 为每个 `(DSH_HOME, DSH_AGENTS_HOME, profile, runtime generation)` 建立内核文件锁；锁文件保留稳定 inode，进程退出由内核释放。
2. **PID 文件只作诊断**：记录 PID、进程启动时间、boot ID 与可执行文件身份；不得用 PID 单独证明锁归属。
3. **进程组管理**：启动时创建独立进程组；停止时先 SIGTERM，等待官方 5 秒优雅期，再按用户策略升级；禁止 `pkill dsh` 或按名称批量杀死。
4. **保留 profile 不可接管**：Manager 不启动、重置或安装官方 `desktop` profile；只能启动/观察 Desktop App，并明确其 Host 任务状态不可第三方查询。
5. **共享目录警告**：两个实例使用同一 `DSH_HOME` 或 `DSH_AGENTS_HOME` 时，UI 显示共享范围与冲突风险，不把“不同 profile”宣传为完全隔离。
6. **Session 锁不可绕过**：Manager 不直接编辑 `session.v4.jsonl.zstd`，不删除 `session.lock`，不在写入句柄存活时复制为“一致备份”。
7. **Schedule 边界**：官方退出检查只统计本次运行中已加载 Session 的 armed reminders；未加载 Session 既不计入，也不会在应用关闭时继续运行。[S:apps/desktop-host/src/quit-inspection.ts:16-38]

### 6.3 进程状态模型

```text
stopped → starting → ready → busy → ready
                 └→ degraded → ready | failed
ready | busy | degraded → stopping → stopped
any non-stopped → failed（仅记录真实退出/启动失败）
```

- `busy` 表示有运行中 agent、子代理、审批等待、排队消息或 running/stopping job。[S:apps/desktop-host/src/update-tasks.ts:8-21]
- `degraded` 表示进程存活但认证探测、插件或原生组件异常；不能显示为健康。
- `failed` 必须附带退出码、信号、最近一次 startup diagnostic 路径与可复制诊断，而不是只显示“启动失败”。

## 7. 更新、任务保护、备份与回滚状态机

### 7.1 官方 Desktop 的真实更新边界

- 更新确认会检查运行中 agent（含子代理和审批等待）、排队消息、running/stopping job；仅有 API 请求不算任务。[S:apps/desktop-host/src/update-tasks.ts:8-21]
- 用户批准后，Host 拒绝新请求，等待已接收请求结束，再重新检查任务；任务状态未知、出现未授权新任务或收尾失败都会阻止安装。[S:apps/desktop/src/main.ts:740-793] [S:apps/desktop-host/src/update-tasks.ts:28-60]
- 若任务收尾失败但 Host 已退出，安装被拒绝，壳恢复当前版本 Host；安装器启动失败也走同一恢复路径。未确认进程退出时绝不启动替代 Host。[S:apps/desktop/README.zh.md:292-296]
- 普通退出额外检查已加载 Session 的 armed schedule reminders；查询失败或超过两秒按有任务处理。[S:apps/desktop-host/src/quit-inspection.ts:16-38] [S:apps/desktop/README.zh.md:80-84]
- Desktop 自动更新渠道在解锁前固定为 `stable`；`stable` / `nightly` 由发布者独立选择，可包含 alpha/RC，版本后缀不决定渠道，也不允许自动降级。[S:apps/desktop/README.zh.md:317-325]
- 官方 feed 回滚脚本只恢复 YAML，不上传二进制、不改 tag；已安装更高版本的客户端不会降级。修复需发布更高版本。[S:apps/desktop/publishing/ci/README.zh.md:118-126]

结论：官方提供“安装交接前的安全中止与旧 Host 恢复”，不提供“成功升级后的事务化数据回滚”。Manager 必须自己实现后者。

### 7.2 Manager 更新状态机

```text
IDLE
  → CHECKING
  → UPDATE_AVAILABLE
  → DOWNLOADING
  → VERIFYING
  → READY
  → PREFLIGHT
  → BACKING_UP
  → STAGING_INSTALL
  → SMOKE_TESTING
  → SWITCHING
  → RESTARTING
  → HEALTH_OBSERVING
  → COMMITTED

任何阶段 → RETRYABLE_ERROR → CHECKING / READY（保留已下载物）
PREFLIGHT → DEFERRED（任务运行中、空间不足、权限不足、兼容性未知）
BACKING_UP / STAGING_INSTALL / SMOKE_TESTING → ROLLING_BACK → COMMITTED(旧版本)
SWITCHING / RESTARTING / HEALTH_OBSERVING → ROLLING_BACK → COMMITTED(旧版本) 或 RECOVERY_REQUIRED
```

| 状态 | 进入条件 | 必须记录 | 失败处理 |
|---|---|---|---|
| `CHECKING` | 用户或定时触发 | 请求渠道、Registry ETag、解析时间 | 保留旧版本，显示错误与上次成功检查时间 |
| `UPDATE_AVAILABLE` | 解析到精确版本 | 精确版本、SRI、Node 要求、升级指南摘要 | 不自动下载安装 |
| `DOWNLOADING` | 用户确认目标 | 来源 URL、SRI、字节数 | 可重试；不得复用其他版本缓存 |
| `VERIFYING` | 下载完成 | SHA-512、shasum、family/平台校验 | 删除暂存物，fail-closed |
| `READY` | 完整性通过 | lockfile hash、脚本清单、目标目录 | 可取消；不改变 current |
| `PREFLIGHT` | 用户请求安装 | 任务状态、磁盘空间、权限、数据兼容性 | 任务忙则 `DEFERRED`；未知则拒绝 |
| `BACKING_UP` | 前置检查通过 | 备份 ID、范围、哈希、权限、一致性证据 | 不切换；保留旧运行时 |
| `STAGING_INSTALL` | 备份完成 | 临时 prefix、脚本输出、Node 身份 | 清理暂存目录；不触碰 current |
| `SMOKE_TESTING` | 安装完成 | version/help、Web 认证探测、原生 smoke | 回滚或保留诊断 |
| `SWITCHING` | smoke 通过 | 旧/新 generation、原子指针操作 | 恢复旧指针与旧数据快照 |
| `RESTARTING` | 指针切换完成 | PID、进程组、退出码、信号 | 未确认旧进程退出不得启动新进程 |
| `HEALTH_OBSERVING` | 新进程启动 | 就绪日志、认证探测、错误窗口 | 超时自动回滚；用户可保留新版本导出诊断 |
| `COMMITTED` | 健康观察通过 | 最终版本、备份保留策略、审计事件 | 清理旧 generation；保留至少一个回滚点 |

### 7.3 任务保护规则

- 默认拒绝在 `busy` 时更新；UI 显示将中断的任务数量与类别。
- 用户明确选择“停止任务并更新”后，Manager 先锁定新请求/新任务准入，再复查任务；状态变化则重新确认。
- 对自有 Web Host，Manager 必须实现同等准入锁；不能仅凭界面看起来空闲。
- 对非自有 Desktop，无法通过官方 API 获得任务状态时，Manager 只能要求用户完全退出 Desktop，或禁用自动更新。
- 更新过程中不得删除 Session、Schedule、Workspace、附件或凭据。
- 数据格式升级前必须读取目标包 `docs/upgrade-guide/README.md` 及具体版本指南；存在不可逆迁移时强制备份并显示“回滚需恢复数据”。[S:scripts/release/families.ts:388-405]

### 7.4 备份范围与一致性

默认备份：

- Manager 实例元数据、lockfile、当前/上一代 runtime 指针；
- `$DSH_HOME/profiles/<name>/package.json`、`cordis.patch.yml`、`pnpm-workspace.yaml`、`pnpm-lock.yaml`；
- `$DSH_HOME/cordis.patch.yml`、`.env`（如存在，单独加密）；
- `$DSH_HOME/.credentials.yaml`（加密或 `0600` 并明确警告）；
- `$DSH_HOME/sessions`、`storages`、`attachments`；
- 与本次升级相关的 `$DSH_AGENTS_HOME` 变更；该根默认与其他工具共享，必须让用户选择是否纳入。

默认排除：

- `cache/`、日志、npm/pnpm store、下载暂存区；
- 可重新安装的 runtime 字节；但保留其版本、SRI 与 lockfile 元数据；
- 与本次 DSH 升级无关的用户文件。

一致性要求：

1. 备份前停止所有使用目标数据根的 DSH 写入者，或获得官方内核锁；
2. 不直接复制正在写入的 Session；`session.lock` 存在不等于备份一致；
3. 生成文件清单、大小、mode、SHA-256 与备份时间；
4. 备份目录 `0700`、文件 `0600`；完成后做一次恢复演练读取；
5. 磁盘不足时在备份阶段失败，不进入切换。

### 7.5 回滚策略

- **运行时回滚**：恢复旧 generation 与原子指针。
- **数据回滚**：仅当目标版本没有写入不可逆数据，或用户明确同意丢弃升级后数据时执行。
- **未知状态**：切换、重命名、备份恢复结果不明时进入 `RECOVERY_REQUIRED`，保留所有目录与日志，不自动删除。
- **禁止自动降级**：Manager 自身更新与 DSH 更新都不自动安装更低版本；回滚是显式恢复动作。
- **回滚后验证**：旧版本 version/help、认证探测、Session 可读、Schedule/Workspace 可读、凭据权限正确。

## 8. macOS 原生 UI 信息架构与设计方向

### 8.1 产品定位

DSH Manager 是“本地运行时控制台”，不是 DSH 聊天客户端，也不是官方 Desktop 的复刻。用户的核心任务是：看清实例状态、启动/停止、处理更新、保护任务、备份恢复、诊断问题。

模式应为 **Operate**：扫描效率、一致性、原生预期和可恢复性优先于表现力。官方 Desktop 已经承担聊天与工作区；Manager 应保持克制，避免争夺用户注意力。[S:apps/desktop/README.zh.md:40-46,76-96]

### 8.2 信息架构

顶级导航控制在 5 项以内：

1. **总览**：所有实例健康、活动任务、待处理更新、备份状态、存储使用。
2. **实例**：Web / CLI / Desktop 实例、Profile、运行时版本、日志与启动/停止。
3. **活动**：运行中任务、后台 jobs、排队消息、已加载计划的只读视图。
4. **维护**：更新、备份与恢复、缓存清理、迁移与修复。
5. **诊断与设置**：日志、诊断包、路径、Node/缓存策略、关于与隐私。

每个实例详情采用 `NavigationSplitView` 的“列表 + 详情 + 可选 inspector”：

```text
工具栏：全局连接状态 / 搜索 / 主操作（启动、停止、检查更新）
左侧：实例列表（状态点、名称、Profile、版本、活动任务数）
中部：概览、运行日志、配置、插件、会话与任务
右侧 inspector：运行时身份、路径、锁、端口、SRI、最近错误
```

### 8.3 关键流程

- **首次运行**：检测已有 `~/.dsh` 与 `~/.agents` → 显示共享风险 → 选择实例名称/Profile → 安装隔离 Node 与精确 DSH → 通过系统浏览器完成认证 → 显示就绪状态。
- **启动实例**：选择实例 → 显示将使用的 Node/DSH/Profile → 启动 → 实时显示 startup 阶段 → 就绪后提供“打开 Web”和“复制诊断摘要”。
- **更新实例**：展示精确目标版本与迁移摘要 → 检查任务 → 备份 → 旁路安装 → smoke → 原子切换 → 健康观察 → 提交或回滚。
- **退出/停止**：显示 running agent、queued message、job 与 loaded schedule 警告；未知状态按有任务处理。
- **恢复**：选择备份 → 预览将恢复的版本与数据范围 → 二次确认 → 停止写入者 → 恢复 → 健康检查 → 显示恢复报告。

### 8.4 视觉与交互方向

- 使用 macOS 原生 material、SF Symbols、系统字体与语义色；不使用官方鲸鱼 Logo，不暗示 DeepSeek 官方背书。官方品牌规范允许描述“基于 DeepSeek Harness 构建”，但应避免把完整商标作为项目名。[S:BRAND_GUIDELINES.zh.md:5-10]
- 侧栏使用第二层中性表面；内容区保持高对比与低装饰。品牌色只用于主操作、选中项和状态。
- 浅色/深色分别定义 semantic tokens；所有状态同时覆盖 default、hover、focus、active、disabled、loading、error、warning、success。
- 危险操作使用原生 sheet/dialog，并在正文说明影响；不在主界面堆叠模态框。
- 动效仅表达状态变化，150–250ms；更新进度使用真实字节进度，未知进度使用不确定进度，不伪造百分比。
- 支持 Reduced Motion；VoiceOver 标签包含实例名、状态与动作；键盘可完成全部主要流程；主控件触达区域至少 44×44 pt。

### 8.5 状态与文案要求

- 状态名统一为：已停止、启动中、就绪、忙碌、降级、更新中、失败、恢复中。
- “就绪”必须包含认证探测通过；“降级”必须给出原因与重试动作。
- 更新确认必须显示完整精确版本，包括预发布后缀，并明确是否中断任务、是否迁移数据、是否可回滚。
- 错误文案采用“发生了什么 → 影响 → 下一步”，技术详情默认折叠；诊断复制默认脱敏。
- 不显示原始 token、Cookie、API key 或完整凭据文件内容。

## 9. 构建、签名、DMG 与 GitHub Actions 方案

### 9.1 Manager 应用结构

建议采用原生 macOS 应用而非 Electron：

```text
DSHManager.app
├── Contents/MacOS/DSHManager          # SwiftUI/AppKit 主进程
├── Contents/Helpers/dsh-node-helper   # 受限 Node 启动 helper
├── Contents/Resources/runtime/...     # 可选内置 Node；DSH release 按需安装
├── Contents/Resources/CHANGELOG...
└── Contents/Info.plist
```

理由：

- Manager 主要处理进程、文件、更新与诊断，原生壳体积更小、平台一致性更好；
- 官方 Desktop 已是 Electron，Manager 再套 Electron 会重复运行时且放大签名/公证面；
- DSH 子进程由 helper 以普通用户身份运行，Manager 主进程不直接加载第三方插件或原生 addon。

MVP 采用 Developer ID 直接分发，不进入 Mac App Store，因此不使用 App Sandbox；主进程仍按最小权限设计，所有文件访问通过用户选择/授权路径。若未来上架 App Store，需要重新设计 sandbox、security-scoped bookmarks 与子进程权限，不能直接复用本方案。

### 9.2 构建流程

1. `pnpm`/Swift Package 依赖锁定；Manager 自身依赖与 DSH 运行时依赖分离。
2. 构建 arm64 与 x64 两个目标；不在一个 `.app` 中混入另一架构的 Node/原生模块。
3. 组装 Node helper 与内置运行时；生成 `runtime.json`，记录版本、ABI、平台、文件清单与 SHA-256。
4. 运行单元测试、UI snapshot、进程管理集成测试、签名前 smoke。
5. 由内到外签名所有 Mach-O：helper → Node → 嵌套 helper → 主 app。
6. 严格验签后创建更新 ZIP 与 DMG。
7. 公证、stapling、Gatekeeper 评估、DMG 校验。
8. 生成 SBOM、构建 provenance、SHA-256 清单与发布记录。

官方 Desktop 的打包证据可复用为设计参考：目标目录隔离、运行时完整性、ASAR/unpacked 权限检查、签名缓存、并行 App/DMG 公证、发布完成记录。[S:apps/desktop/packaging/README.zh.md:102-104,181-195,247-259]

### 9.3 签名与公证

必需配置：

- Developer ID Application 证书与私钥；
- Hardened Runtime；
- 精确 Team ID 与签名 identity；
- 最小 entitlements；
- App Store Connect API key 或 notarization profile；
- 临时 keychain，作业结束删除。

entitlements 决策：

| entitlement | 用途 | 建议 |
|---|---|---|
| `com.apple.security.cs.allow-jit` | Node V8 JIT | 仅 Node helper/Node 二进制启用 |
| `com.apple.security.cs.allow-unsigned-executable-memory` | Node x64/JIT 兼容 | 仅 x64 Node，按实测启用 |
| `com.apple.security.cs.disable-library-validation` | 加载第三方原生 addon | 仅 helper 启用；主 app 不启用 |
| `com.apple.security.device.audio-input` | 麦克风 | Manager 不需要，不添加 |

官方 Desktop 的主 app entitlements 包含 JIT、unsigned executable memory、disable library validation 与麦克风；其 Node 运行时按架构使用不同 entitlement 文件。[S:apps/desktop/scripts/macos-entitlements.plist:1-13] [S:apps/desktop/scripts/macos-runtime.ts:78-89]

验签门禁：

```sh
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --requirements=1 --verbose=4 "$APP"
spctl --assess --type execute -vv "$APP"
xcrun stapler validate "$APP"
hdiutil verify "$DMG"
shasum -a 256 "$DMG"
```

公证顺序：

1. 签名 app；
2. 创建 ZIP，`notarytool submit --wait`；
3. `stapler staple` app；
4. 用已 staple 的 app 创建 DMG；
5. 签名 DMG，单独公证并 staple DMG；
6. 重新执行 `spctl`、`stapler validate` 与 `hdiutil verify`。

### 9.4 DMG 方案

- 只读 DMG，标准“拖到 Applications”布局；
- 文件名包含产品名、完整版本、架构与 `arm64`/`x64`；
- 生成后计算 SHA-256，并随发布说明提供；
- 不把未签名/未公证调试包放入正式下载目录；
- 更新 ZIP 与 DMG 来自同一已签名 app，避免字节分叉。

参考命令：

```sh
hdiutil create -volname 'DSH Manager' \
  -srcfolder "$STAGE_ROOT" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
xcrun notarytool submit "$DMG" \
  --key "$API_KEY_PATH" --issuer "$API_ISSUER" --wait
xcrun stapler staple "$DMG"
```

### 9.5 GitHub Actions 工作流拆分

#### PR 工作流：无发布凭据

- Ubuntu：Swift/Node helper 单元测试、lockfile 校验、Secret 扫描、依赖审计。
- macOS arm64：构建、ad-hoc 签名、单元/UI snapshot、DMG 结构检查。
- macOS x64：交叉构建或 Rosetta 检查。
- 产物：测试 DMG、测试报告、SBOM；保留期短，明确标记 `debug`。

#### 主分支工作流：构建候选包

- 固定 Xcode、macOS SDK、Swift、Node 版本；
- 两个架构并行构建；
- 若签名凭据只放在受保护 runner，则主分支只产出未签名候选包，发布工作流再签名；
- 产物绑定 commit SHA、workflow run ID、attempt、lockfile hash 与 SBOM hash。

#### 发布工作流：人工审批

- `workflow_dispatch`，仅允许受保护分支/tag；
- `environment: production`，required reviewers；
- `permissions: contents: read`，仅发布 job 提升为所需权限；
- `concurrency.cancel-in-progress: false`，防止中断签名/公证；
- 所有 action 固定完整 commit SHA，`persist-credentials: false`；
- 优先使用 OIDC 获取对象存储短期凭据；无法使用 OIDC 时使用受保护 secret；
- 签名 keychain 与 API key 只在作业内生成，结束删除；
- 发布 job 重新校验候选包 hash、源码 SHA、架构、签名与公证状态；
- 上传 DMG、更新 ZIP、appcast、SHA-256、SBOM、provenance；
- 发布记录写入不可变审计目录，失败时保留日志与提交 ID。

官方发布流程已验证的模式包括：原打包机器路由、test/production 分离 Environment、发布前重新校验签名/公证、渠道锁、YAML 与二进制分阶段写入、失败恢复记录。[S:.github/workflows/desktop-publish.yml:43-70,122-193] [S:apps/desktop/publishing/ci/README.zh.md:68-116]

### 9.6 Manager 自更新

- Manager 自身更新与 DSH 运行时更新使用独立状态机和独立版本号。
- 推荐 Sparkle 2 + EdDSA 签名 appcast；`stable` / `beta` 渠道与 npm、Desktop 渠道无关。
- 自动更新只替换 `DSHManager.app`，不修改 `$DSH_HOME`、DSH runtime、Profile 或凭据。
- DSH 更新由 Manager 事务状态机处理；两者不得互相覆盖。
- 禁用自动降级；feed 回滚只阻止后续升级，已安装更高版本需显式恢复。

## 10. 风险与验收测试矩阵

### 10.1 风险登记

| ID | 风险 | 等级 | 影响 | 缓解与验收证据 |
|---|---|---|---|---|
| R01 | 把 dist-tag 当稳定版或可复现版本 | P0 | 安装到意外预发布，数据不兼容 | 只保存精确版本；UI 显示 semver prerelease；测试 tag 变化不改 installed identity |
| R02 | DSH family 混装 | P0 | 启动失败、插件 ABI 冲突 | 校验所有 `@deepseek-ai/dsh-*` 精确版本；构造混装 lockfile 必须拒绝 |
| R03 | Node engines 不满足 | P0 | CLI 无法启动或原生模块崩溃 | 启动/升级前 semver 校验；测试边界版本与 Node 25 排除范围 |
| R04 | tarball 被篡改或路径穿越 | P0 | 任意文件写入、供应链攻击 | SHA-512 SRI、安全解包、链接逃逸测试；SRI 错误必须 fail-closed |
| R05 | 忽略生命周期脚本导致原生组件缺失 | P0 | PTY、flock、sharp、ripgrep 不可用 | 隔离安装并执行审计脚本；原生 smoke 必须通过 |
| R06 | 错误共享 DSH_HOME / DSH_AGENTS_HOME | P0 | 会话、凭据、计划任务串扰 | 实例创建时显示共享范围；隔离测试验证两个 home 独立 |
| R07 | 多进程写同一 Session 或 Profile | P0 | 日志损坏、配置回滚 | 使用内核锁；双进程竞争测试只能一个写者成功 |
| R08 | 更新中断运行任务 | P0 | 丢失工作、审批等待被打断 | 任务检查 + 准入锁 + 重新确认；busy 状态默认拒绝更新 |
| R09 | 数据迁移不可逆却回滚旧运行时 | P0 | 新数据无法被旧版本读取 | 读取升级指南；不可逆迁移强制备份并标记数据回滚风险 |
| R10 | token/凭据泄露到日志或诊断 | P0 | 账号接管 | 默认脱敏、Keychain、日志扫描；测试 token 不出现在 stdout/诊断文件 |
| R11 | 端口开放被误判为健康 | P1 | Manager 显示就绪但 API 不可用 | 就绪日志 + 303 Cookie 探测 + API 认证；伪造静态 200 必须失败 |
| R12 | 混淆 npm 渠道与 Desktop 渠道 | P1 | 更新源选择错误 | 数据模型分字段；UI 分开展示；测试同名渠道不互相映射 |
| R13 | 缓存跨平台/Node/脚本策略污染 | P1 | 原生模块崩溃 | 完整缓存键；缓存命中仍校验 SRI/family/平台 |
| R14 | 接管官方 desktop profile | P0 | 破坏官方 Desktop 插件与锁 | 禁止 Manager 启动/重置该 profile；测试必须拒绝 |
| R15 | 签名/公证不完整 | P0 | Gatekeeper 阻止、无法分发 | `codesign`、`spctl`、`stapler`、`hdiutil` 全部门禁 |
| R16 | 自动降级或 feed 回滚误用 | P1 | 数据兼容性破坏 | 禁用自动降级；回滚显式确认并验证数据快照 |
| R17 | 备份空间不足或复制不一致 | P0 | 无法回滚、备份不可用 | 备份前空间检查、停止写入者、哈希清单、恢复演练 |
| R18 | 停止进程时误杀其他实例 | P0 | 用户任务中断 | 记录 PID/进程组/启动时间；禁止按名称批量 kill |
| R19 | 切换结果未知后自动清理 | P0 | 丢失唯一可恢复副本 | `RECOVERY_REQUIRED` 保留所有 generation 与日志 |
| R20 | 官方源码/Registry 后续变化 | P1 | 审计结论过期 | 每次升级重新解析元数据、指南与平台依赖；记录审计基线 |
| R21 | 第三方 Desktop 状态不可见 | P1 | Manager 错误声称可安全更新 | 无官方 API 时禁用自动更新，要求退出 Desktop |
| R22 | Manager 自更新覆盖 DSH 数据 | P0 | 用户数据损坏 | 自更新只替换 app；集成测试验证 `$DSH_HOME` hash 不变 |

### 10.2 验收测试矩阵

以下测试均为 Manager 验收要求；本次仅完成报告，未执行这些测试。

| 测试 ID | 场景 | 操作/命令 | 通过标准 |
|---|---|---|---|
| T01 | 动态渠道解析 | `npm view @deepseek-ai/dsh dist-tags --json` | 解析结果带时间戳；installed identity 不随 tag 变化 |
| T02 | 精确版本元数据 | `npm view @deepseek-ai/dsh@'<exact>' engines dist --json` | 缺失 SRI/engines 时拒绝安装 |
| T03 | SRI 校验 | 对下载 tgz 计算 SHA-512 并与 `dist.integrity` 比对 | 匹配继续；篡改 1 字节即失败 |
| T04 | family 一致性 | 构造一个 `@deepseek-ai/dsh-*` 版本不同的 lockfile | Manager 拒绝并指出包名/版本 |
| T05 | Node 边界 | 使用目标 engines 下限、下限前一个版本、被排除主版本 | 仅满足 semver 的运行时允许启动 |
| T06 | 干净安装 | 空 home、空 cache、无系统 Node | 安装、`dsh --version`、`dsh --help` 成功 |
| T07 | 原生 smoke | 启动 Web，执行 PTY、flock、ripgrep、sharp 相关最小操作 | 无 `ERR_DLOPEN_FAILED`、spawn-helper 可执行 |
| T08 | 生命周期脚本 | 审计脚本清单与 lockfile 对比 | 所有必要脚本在隔离目录执行，输出可追溯 |
| T09 | 缓存隔离 | 同版本跨 arm64/x64、Node ABI、脚本策略取缓存 | 缓存键不同；不命中错误产物 |
| T10 | 安全解包 | 构造 `../`、绝对路径、symlink escape、异常 mode | 全部拒绝且不写入暂存目录外 |
| T11 | Profile 初始化 | 首次启动 web profile | 生成官方文件；不覆盖已有 patch |
| T12 | 破坏性重置 | `--from-default-profile` | UI 二次确认；成功重置不保留旧插件；失败可恢复 |
| T13 | 环境优先级 | 设置继承变量、cwd `.env`、`$DSH_HOME/.env` | 与源码优先级一致；bootstrap 变量不被文件覆盖 |
| T14 | 凭据权限 | 将 `.credentials.yaml` 设为 group/other 可读 | 启动/读取按官方行为拒绝；修复为 0600 后恢复 |
| T15 | Web 认证 | 无 token、错误 token、正确 token 请求 `/` | 分别 401、401、303 + Cookie；日志无 token |
| T16 | CORS/Origin fence | 跨站 Origin、`Origin: null`、陌生 Host | 403/拒绝，无 `Access-Control-Allow-*` 放行 |
| T17 | 健康检查 | 静态 200、端口开放但无就绪日志、正常就绪 | 前两者不得显示健康；第三者显示就绪 |
| T18 | 多实例 Session 锁 | 两进程同时写同一 Session | 一个成功，一个 `SessionAlreadyOwnedError` |
| T19 | Profile 锁竞争 | 两进程同时编辑 patch | 串行成功或明确冲突；无丢失写入 |
| T20 | Desktop 保留 profile | Manager 尝试启动/重置 `desktop` | 明确拒绝并解释官方所有权 |
| T21 | busy 更新保护 | 创建 running agent、queued message、running job、schedule reminder | 分别触发中断警告；默认不更新 |
| T22 | 更新准入竞态 | 确认后立即创建新任务 | 重新检查发现任务变化，要求再次确认 |
| T23 | 停止超时 | 子进程忽略 SIGTERM | 5 秒后按策略升级；记录退出码/信号 |
| T24 | 升级成功 | 旧版本 → 新版本 | 备份、旁路安装、smoke、原子切换、健康观察、提交完整 |
| T25 | 安装失败回滚 | 在 staging/smoke 阶段注入失败 | current 保持旧版本，数据不变，诊断完整 |
| T26 | 切换后健康失败 | 新版本启动但认证探测失败 | 自动恢复旧 generation；进入 committed 旧版本 |
| T27 | 备份恢复 | 从备份恢复 Profile/Session/凭据 | 哈希一致、权限正确、旧版本可读 |
| T28 | 空间不足 | 模拟备份/下载空间不足 | 在切换前失败，不破坏 current |
| T29 | 渠道独立性 | npm `latest/next/alpha` 与 Desktop `stable/nightly` 同名/不同名 | UI 与数据模型不互相映射 |
| T30 | 自更新隔离 | 安装 Manager 新版本 | 仅 app 变化，DSH runtime 与 home 哈希不变 |
| T31 | 签名门禁 | 对最终 app/DMG 执行验签 | `codesign`、`spctl`、`stapler`、`hdiutil` 全部通过 |
| T32 | Gatekeeper 实机 | 干净 macOS 用户首次打开下载 DMG | 无“未知开发者”阻断；拖拽安装后可启动 |
| T33 | Actions 审批 | 未审批/已审批/候选包被替换 | 前两者阻止发布；第三者因 hash 不符拒绝 |
| T34 | 日志泄密扫描 | 搜索 token、Cookie、API key、凭据内容 | 默认日志与诊断包零命中 |
| T35 | Reduced Motion/VoiceOver | 系统设置后走启动、更新、恢复流程 | 无必要动画；全部主流程可被 VoiceOver 完成 |

### 10.3 发布门禁

Manager 只有在以下条件全部满足时才能发布：

- T01–T20 全部通过；
- T21–T30 全部通过；
- T31–T33 在真实签名/公证环境通过；
- T34 自动扫描通过；
- T35 人工验收通过；
- 升级指南、数据兼容性与回滚说明已审查；
- SBOM、SHA-256、构建 commit、workflow run/attempt 与签名身份已记录。

## 11. 可执行实施顺序

### P0：正确性与安全基线

1. 建立 `ResolvedRelease`、实例元数据与内核文件锁。
2. 实现 Registry 动态解析、SRI、family、Node 与平台校验。
3. 实现隔离安装、安全解包、生命周期脚本审计与原生 smoke。
4. 实现 Web 就绪解析和认证探测。
5. 实现进程组停止、任务保护与忙状态默认拒绝更新。
6. 实现备份、原子 generation 切换与失败回滚。

### P1：可用产品

1. 原生 macOS 总览、实例、活动、维护、诊断与设置五个主页面。
2. 首次运行、启动、更新、恢复四条端到端流程。
3. 日志脱敏、诊断导出、Keychain 集成。
4. arm64/x64 构建、Developer ID 签名、公证、DMG 与手动下载发布。
5. GitHub Actions PR/候选包/审批发布三条工作流。

### P2：增强能力

1. Manager 自更新与 EdDSA appcast。
2. APFS snapshot/克隆备份优化。
3. 多实例批量操作与存储配额管理。
4. 更完整的官方 Desktop 只读观察集成。
5. 自动化升级兼容性知识库与回归语料。

## 12. Sources

### 官方源码与 Registry

- DeepSeek Harness 仓库：<https://github.com/deepseek-ai/deepseek-harness>
- 固定审计提交：<https://github.com/deepseek-ai/deepseek-harness/tree/841f76d3c51966375ebed9b25512ebce4ac02079>
- npm Registry packument：<https://registry.npmjs.org/@deepseek-ai%2fdsh>
- npm dist-tags：<https://registry.npmjs.org/-/package/@deepseek-ai/dsh/dist-tags>
- npm 发布工作流：<https://github.com/deepseek-ai/deepseek-harness/blob/841f76d3c51966375ebed9b25512ebce4ac02079/.github/workflows/release-publish.yml>
- Desktop 打包文档：<https://github.com/deepseek-ai/deepseek-harness/blob/841f76d3c51966375ebed9b25512ebce4ac02079/apps/desktop/packaging/README.zh.md>
- Desktop 发布 CI 文档：<https://github.com/deepseek-ai/deepseek-harness/blob/841f76d3c51966375ebed9b25512ebce4ac02079/apps/desktop/publishing/ci/README.zh.md>

### 平台与交付规范

- Apple macOS Human Interface Guidelines：<https://developer.apple.com/design/human-interface-guidelines/macOS>
- Apple 公证 macOS 软件：<https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution>
- Apple Hardened Runtime：<https://developer.apple.com/documentation/security/hardened-runtime>
- Electron 代码签名与打包：<https://www.electronjs.org/zh/docs/latest/tutorial/%E6%89%93%E5%8C%85%E6%95%99%E7%A8%8B>
- GitHub Actions 安全加固：<https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions>
- GitHub Actions OIDC：<https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/security-hardening-with-openid-connect>
