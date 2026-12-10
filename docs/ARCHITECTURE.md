# 架构

## 模块

| 位置 | 职责 |
| --- | --- |
| [`launcher/cmd/dsh-launcher`](../launcher/cmd/dsh-launcher) | 用户状态目录、单实例租约、默认浏览器交接和启动入口 |
| [`launcher/internal/desktop`](../launcher/internal/desktop) | Wails 主窗口与托盘速览；内嵌前端不运行官方 WebUI，也不提供对外 HTTP 端口 |
| [`launcher/internal/launch`](../launcher/internal/launch) | 串行化服务操作、版本选择和历史；两个窗口读取同一个快照 |
| [`launcher/internal/official`](../launcher/internal/official) | 读取官方 npm 渠道、准备精确包、验证 CLI，启动并停止官方 Web |
| [`launcher/cmd/dsh-smoke`](../launcher/cmd/dsh-smoke) | 用临时数据和两个固定官方版本验证完整的程序切换链路 |

## 边界

- **UI 与 DSH 分开。** 两个 Wails 窗口只加载启动器内嵌资源，通过 Go 桥接发送操作。默认浏览器负责官方 WebUI、认证、会话和 Agent 工作。Manager 只在内存中使用官方启动入口，不把令牌写入状态或日志，也不处理官方 Desktop 的 Profile。
- **macOS 菜单栏。** 使用 `Accessory` 激活策略并在 `Info.plist` 设置 `LSUIElement`，默认不显示 Dock 图标；主窗口使用非激活 `NSPanel` 并设置 `CanJoinAllApplications`，不抢焦点、不参与台前调度（Stage Manager）的窗口布局。启动时仍显示主窗口，关闭后从菜单栏图标重新打开；速览窗口是托盘的临时面板。Windows 保留任务栏图标。
- **使用官方环境。** Manager 使用系统的 Node/npm，npm 缓存由 npm 管理。执行官方 CLI 时保留用户的 DSH 环境变量；默认工作目录是用户主目录，可通过 `-workspace` 指定。Manager 不创建私有 DSH Home，也不执行 `npm install -g`；它把官方包安装到用户的标准程序目录（macOS/Linux `~/.local/share/dsh`，Windows `%LOCALAPPDATA%\dsh`），并把当前选中的入口发布为 `dsh` 命令（通常是 `~/.local/bin/dsh`），终端与 Manager 始终执行同一份程序。只替换 Manager 自己发布或旧版 Manager 留下的链接；遇到其他程序安装的 `dsh` 会报告冲突，不覆盖。
- **只控制自己的进程。** 当前实例持有自身启动的 Node 进程句柄和私有控制管道。停止请求进入官方 CLI 的中断处理，不按端口查杀、不接管上次或外部运行的进程。退出超时不会继续启动另一个实例。受管服务固定监听 `127.0.0.1:43827`。
- **状态独立。** 启动器的用户配置目录为 Windows `%APPDATA%\DSH Manager Launcher`，macOS `~/Library/Application Support/DSH Manager Launcher`。`selection.json` 记录渠道、当前成功版本、可回退版本和保留数量。`manager.lock` 保证单一启动器。Windows 在同一根下隔离 WebView2 用户数据。
- **日志。** 启动器将 DSH Web 的 stdout/stderr 和 Manager 的操作及错误分别写入配置目录下的 `logs/dsh.log` 与 `logs/manager.log`。每个来源有一个轮转备份，主窗口读取最近的日志。写入前会屏蔽浏览器启动入口及常见凭据字段。

## 更新与回退

1. 从 `registry.npmjs.org` 读取 dist-tag 并选择精确版本。用 `npm exec` 准备官方包，禁用安装钩子，校验包标识与 CLI 报告的版本。不依赖用户 PATH 中另一个 `dsh` 命令。
2. 目标准备完成后才停止旧服务。停机失败时不切换。启动目标后核对回环就绪地址及官方认证响应，再确认这一版本。
3. 目标未就绪时保留原版本选择。确认失败的进程已退出后，尝试用切换前运行的程序恢复服务，并报告恢复结果。历史回退也走同一流程，旧程序能否读取较新的数据取决于官方版本兼容性。
4. 目标已就绪但写入选择失败时，服务继续运行，窗口提示待保存的版本，并允许重试写入。
5. 重启、更新和回退不主动打开浏览器。同一地址和 DSH 数据保持时，浏览器可用原 Cookie 刷新；Cookie 过期或被清除后，用户点「打开 DSH Web」重新走官方认证入口。

## 启动器自身更新

[`appupdate`](../launcher/internal/appupdate) 从固定 GitHub 仓库查找已发布版本，用编译进应用的 Ed25519 公钥核对清单中的仓库、版本、平台、资产大小和签名。它和 DSH 的 npm 版本记录分开。未配置公钥的开发包只能手动下载；正式渠道不接收预发行，也不允许降级。

下载阶段由 Wails 再校验所选文件的 SHA-256 和签名，暂存于安装目录旁边；已发布版本、签名或资产变化时不会继续安装。用户确认重启后，先检查仍是同一已发布更新，再停止本工具管理的 DSH。Wails 替换助手在 Manager 退出后替换程序并重新打开。助手模式在本地单实例锁之前处理，不会和仍运行的 Manager 抢锁。
