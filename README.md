# DSH Manager

[English](README.en.md) · [本机验收记录](docs/ACCEPTANCE.md)

在 Apple Silicon Mac 的菜单栏运行 DeepSeek Harness Web。首次打开后选择官方 npm 渠道并安装，以后点「打开 DSH」即可在默认浏览器中继续工作。更新和回退共用同一套会话、配置、插件与凭据。DSH Manager 由社区独立维护，源码采用 MIT 许可。

![菜单栏中的运行状态、当前版本和打开按钮（示例数据）](docs/images/menu-light.png)

## 安装和使用

1. 将 DMG 中的 **DSHManager.app** 拖入「应用程序」并打开。支持 macOS 14 及以上的 Apple Silicon Mac。首次安装 DSH 需要访问 npm Registry 和 nodejs.org。
2. 点击菜单栏的 DSH 图标。首次安装默认选择 **alpha**。也可选择菜单实际列出的其他渠道，再点「安装 DSH」。Manager 会按官方包要求准备 Node 并启动 DSH。
3. 点击「打开 DSH」。官方 Web 页面在系统默认浏览器中打开。关掉浏览器或管理窗口后，后台服务继续运行。再次打开 Manager 时会核验并接管原进程。
4. 在「设置」打开「登录时启动 DSH Manager」和「Manager 启动时运行 DSH」，即可在登录后使用。若 macOS 要求批准，按界面提示打开系统登录项。同一次开机期间手动停止的服务会保持停止。

## 更新、回退和数据恢复

Manager 定期查询所选渠道，后台准备新程序。要应用更新，请先在 Web 页面保存工作，再确认停机。官方 DSH 暂未提供可靠的任务状态查询。Manager 停止写入并备份两个数据目录后切换程序，验证新服务的身份及认证响应。遇到无法确认的状态，请查看菜单中的「日志」和恢复提示。

「历史版本」默认保留当前程序和最近三个历史程序，数量可在设置中调整。「切换」会保留之后的工作，包括安装新版之后写入的数据。旧程序读取新数据的兼容性可能未知。确需恢复旧内容时，在「设置 → 数据备份」选择相应时间及版本的备份，阅读覆盖提示后确认。每次恢复前还会保存当前内容。备份由本机钥匙串中的密钥加密，恢复需要可访问该密钥。新备份通过完整验证后，Manager 默认保留这个环境最近三份有效备份。操作尚需的恢复检查点会额外保留；显式恢复完成后再清理。

## 从 1.x 升级

第一次运行 2.0 时，Manager 检查旧受管目录。能确认唯一来源时复制该环境的数据并尽可能复用原程序。发现多个可能来源时，按名称、路径及最近使用时间选择。复制会保留原 Profile、原目录和其他候选。若旧服务仍在运行，请先保存工作、停止旧服务并退出旧版 Manager，再打开 2.0。原有 1.x 备份可随原目录保留，通过 1.x 处理。

默认状态目录为 `~/Library/Application Support/com.dshmanager.app/State`。两个固定数据目录分别为 `environment/dsh-home` 和 `environment/agents-home`。官方 Desktop 使用自己的数据位置。Manager 自身更新在设置中单独检查，从 GitHub Release 或构建者配置的 feed 获取。替换 Manager 前需要先停止 DSH。

## 从源码构建

需要 Swift 6.2 或更高版本。在仓库根目录执行以下命令。

```sh
sh Scripts/run-tests.sh
sh Scripts/assemble-app.sh
sh Scripts/package-release.sh
sh Scripts/verify-candidate.sh build/dist
```

生成的应用位于 `build/DSHManager.app`，镜像位于 `build/dist/DSHManager-2.0.0-arm64.dmg`。本机默认使用 ad-hoc 签名。正式签名、公证与 GitHub 发布需要配置对应凭据。构建方式、隔离实测命令与发行流程见[构建说明](docs/BUILD-RELEASE.md)。
