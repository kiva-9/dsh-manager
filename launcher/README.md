# DSH Manager · Go 启动器

这是官方 DSH Web 的桌面启动器，不是另一个 DSH。启动时显示完整管理窗口；关闭窗口只隐藏，不停止服务。左键单击托盘／菜单栏图标打开可操作的速览小窗，可直接查看状态、打开、重启、停止或检查更新；右键保留系统快捷菜单。macOS 默认以菜单栏应用运行，Dock 中不显示图标；主窗口是非激活面板，不抢焦点，也不占用台前调度（Stage Manager）的窗口位置；关闭主窗口后从菜单栏图标重新打开。

两个窗口由 Wails 提供，使用本地内嵌界面和同一套 Go 后端。官方 DSH WebUI 仍由系统默认浏览器打开，不在启动器内加载。

- **安装并打开**：从官方 npm 选择 `latest`、`next` 或 `alpha` 的精确版本，使用系统的 Node/npm 把程序装到用户的标准程序目录（macOS/Linux `~/.local/share/dsh`，Windows `%LOCALAPPDATA%\dsh`），并把当前选中的入口发布为 `dsh` 命令。终端和启动器始终执行同一份程序；只替换启动器自己或旧版 Manager 留下的链接，不覆盖其他程序安装的 `dsh`。
- **启动 / 重启 / 停止**：Web 固定在 `http://127.0.0.1:43827/`。重启不另开标签，服务就绪后刷新原来的地址即可。端口被占用时不结束占用进程、不更换端口。
- **更新 / 回退**：检查更新不停止服务。用户确认要切换后，启动器先准备目标版本、校验 CLI，再停止旧服务。目标正式就绪才记为当前版本。「历史版本」默认保留最近一个成功运行过的旧版本，数量可调为 1–10 个。
- **日志**：在主窗口点「日志」可切换查看并复制 DSH Web 进程输出与 Manager 操作记录。最近的日志保存在启动器配置目录的 `logs` 下。
- **数据**：不改写 `DSH_HOME`、`DSH_AGENTS_HOME` 或官方配置、凭据与授权。继续使用 Web Profile，官方 Desktop Profile 不受启动器管理。启动器自己的用户设置目录保存版本选择、历史、单实例锁及桌面窗口的 WebView 数据，不用于存放 DSH 数据。

## 开发构建

需要 Go 1.26 或更新版本；运行 DSH 另需兼容所选版本的 Node.js 和 npm。Windows 从用户 `PATH` 查找 Node；macOS 也识别 Apple Silicon 和 Intel 的常见 Homebrew 安装入口。默认工作目录是用户主目录；需要指定时可传 `-workspace`，也可直接在 WebUI 选择工作区。

在 `launcher` 目录运行：

```text
go test ./...
go vet ./...
```

Windows x64（运行界面需要系统 WebView2 Runtime）：

```powershell
go build -tags production -trimpath -ldflags '-H windowsgui' -o build/DSHManager.exe ./cmd/dsh-launcher
```

macOS Apple Silicon（需要 Xcode Command Line Tools，CGO 开启）：

```sh
bash scripts/package-macos.sh
```

候选包不用于正式分发：Windows 未做 Authenticode 签名，macOS 仅 ad-hoc 签名、未公证。两端打包、GitHub 更新签名和预发行草稿见[构建与发版](../docs/BUILD-RELEASE.md)。安装了带公钥的发布版后，可在主窗口的「启动器更新」区升级 Manager；「DSH Web 更新」仍只更新 npm 程序。

## 隔离验证

真实验证会从官方 npm 下载两个固定版本，使用临时的用户目录、npm 缓存、DSH 数据和工作区，不打开浏览器、不访问真实账户。运行前请确认本机 `43827` 未被使用。

```powershell
go run ./cmd/dsh-smoke --isolated
```

[固定端口与官方 Web 验证记录](../docs/WEB-LAUNCHER.md)。
