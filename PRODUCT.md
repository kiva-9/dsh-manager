# 产品范围

DSH Manager 面向已经在用或准备使用官方 DSH Web 的 Windows 与 macOS 用户。它用一个主窗口与一个托盘小窗，提供安装、打开、重启、停止、检查更新和程序回退，不重做 DSH 的工作区。

- **官方体验**：执行官方 `@deepseek-ai/dsh` 的 `web` 命令。沿用官方 Web Profile、DSH Home、Agents Home 和配置；官方 Desktop 可照常使用自己的 Profile。Manager 不拦截工具调用，不管理 Agent、模型、会话或凭据。
- **固定地址**：使用 `127.0.0.1:43827`。首次打开按官方 Web 登录流程交接浏览器。之后的重启、更新和回退不自动打开标签；在服务恢复后可刷新已有标签。
- **单一服务**：只管理当前 Manager 启动并持有句柄的 Web 进程。关闭主窗口只隐藏；退出 Manager 会先尝试停止该服务。端口冲突时不接管其他进程。
- **macOS 菜单栏**：默认隐藏 Dock 图标，主窗口以不抢焦点的面板运行，不参与台前调度（Stage Manager）的窗口布局；启动时仍显示主窗口，关闭后从菜单栏图标打开。Windows 保留任务栏图标。
- **版本选择**：从官方 npm 渠道取得精确版本，装到用户的标准程序目录（macOS/Linux `~/.local/share/dsh`，Windows `%LOCALAPPDATA%\dsh`），准备完成后才停旧进程。当前选中的入口发布为 `dsh` 命令，终端与 Manager 始终执行同一份程序；只接管自己或旧版 Manager 留下的链接，不覆盖其他程序安装的 `dsh`。默认保留一个实际成功运行过的旧版本，可在主窗口设置为 1–10 个。回退只切换程序。
- **日志**：主窗口可查看 DSH Web 进程输出和 Manager 操作日志。两种日志写入启动器的本地配置目录。
- **发行独立**：Manager 自身的 Windows/macOS 包由 GitHub 构建。带更新公钥的发行版可在「启动器更新」检查、下载和安装 GitHub 更新。在「DSH Web 更新」只切换官方 npm 程序，不更新 Manager 或官方 Desktop。

不做多实例调度、数据世代管理、自建 Agent 身份、自管 Node 仓库或重新实现官方 WebUI。当前实现不会迁移旧 Manager 的隔离目录、备份、偏好或版本记录。
