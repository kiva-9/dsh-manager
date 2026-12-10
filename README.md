# DSH Manager

[English](README.en.md) · [构建与发版](docs/BUILD-RELEASE.md) · [验收记录](docs/ACCEPTANCE.md)

DSH Manager 是官方 DeepSeek Harness Web（`dsh web`）的轻量桌面启动器。它负责安装、打开、启停、更新和回退；真正的 WebUI 仍在系统默认浏览器里运行。本项目由社区独立维护，不是 DeepSeek 官方应用。

![Windows 上的 DSH Manager 主窗口](docs/images/windows-main.png)

## 下载和使用

在 [GitHub Releases](https://github.com/kiva-9/dsh-manager/releases) 查看可用版本。运行 DSH 需要系统安装符合所选版本要求的 **Node.js 和 npm**。首次安装需要访问官方 npm Registry。

| 平台 | 运行方式 |
| --- | --- |
| Windows 11 x64 | 解压 ZIP，运行 `DSHManager.exe`。需要 Microsoft Edge WebView2 Runtime。 |
| macOS 14+，Apple Silicon | 解压 ZIP，将 `DSH Manager.app` 放入「应用程序」。当前为开发候选包，签名与公证状态见发行说明。 |

1. 启动应用，在主窗口选择 npm 渠道，点击「安装并打开 DSH Web」。以后可点「启动 DSH Web」或「打开 DSH Web」。
2. 关闭主窗口只会隐藏，不会停止服务。左键点击托盘或菜单栏图标，直接在小窗查看状态、启停和更新。需要管理历史版本时，从小窗打开主窗口。macOS 默认不显示 Dock 图标，主窗口以不抢焦点的面板运行，也不占用台前调度（Stage Manager）的窗口位置；关闭主窗口后从菜单栏图标重新打开。
3. 默认地址固定为 **`http://127.0.0.1:43827/`**，只监听本机。重启不自动开标签；服务恢复后刷新已登录的原标签即可。端口有冲突时，不改端口、不结束其他进程。

<img src="docs/images/windows-tray.png" alt="Windows 托盘速览：状态、版本、地址、服务操作与更新" width="368">

## 更新与回退

「检查更新」读取 `latest`、`alpha` 或 `next` 的官方 npm 版本，不会中断 DSH。应用更新或选择历史版本时，启动器先准备目标程序、校验版本，再停止它自己启动的 Web 进程。新版本确认就绪后才会写入版本选择。「历史版本」默认保留最近一个成功运行过的旧版本，数量可调为 1–10 个。

**回退只换 DSH 程序，不恢复旧数据。** DSH Web 仍使用官方数据路径与 Web Profile，官方 Desktop 按原设计使用自己的 Profile。Manager 把官方包装在用户的标准程序目录（macOS/Linux 为 `~/.local/share/dsh`，Windows 为 `%LOCALAPPDATA%\dsh`），并把当前选中的版本发布为 `dsh` 命令（通常是 `~/.local/bin/dsh`），终端与 Manager 始终执行同一份程序；它只接管自己或旧版 Manager 留下的链接，不覆盖其他程序安装的 `dsh`，也不处理官方账户、会话、Agent 或工具权限。

主窗口另有「启动器更新」，通过 GitHub Releases 检查、下载和安装带签名的 Manager 更新。旧包若未内置更新公钥，需要手动安装一次带公钥的版本；之后不必手动替换每个新版。详见[构建与发版](docs/BUILD-RELEASE.md)。

从旧版换过来时，请先退出旧启动器。曾由旧版独立管理的数据不会自动迁移，安装或卸载新版不会清理旧目录。

## 开发

唯一当前实现位于 [launcher/](launcher/README.md)：Go 后端与内嵌 Wails 双窗口界面。参见[架构](docs/ARCHITECTURE.md)、[构建与发版](docs/BUILD-RELEASE.md)和[本机验收记录](docs/ACCEPTANCE.md)。应用自己的发布与 DSH 的 npm 更新相互独立。

[MIT](LICENSE)
