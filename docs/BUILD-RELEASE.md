# 构建与发版

## 本地候选包

需要 Go 1.26 或更新版本。打包不需要调用 DSH/npm；运行官方 DSH 或执行隔离验证才需要 Node/npm。请在仓库根目录运行对应平台的脚本。

Windows 11 x64（打包 GUI，运行时需要 WebView2）：

```powershell
powershell -NoProfile -File launcher/scripts/package-windows.ps1
```

Apple Silicon Mac（需要 Xcode Command Line Tools 和 CGO）：

```sh
bash launcher/scripts/package-macos.sh
```

两端原生包写到 `launcher/build/`。Windows ZIP 包含 `DSHManager.exe`，macOS ZIP 包含 `DSH Manager.app`，均带依赖许可。默认本地包和普通 CI 候选不内置更新公钥，不允许应用内替换。

## 一次性配置 GitHub 更新签名

在仓库根目录运行以下命令，将密钥生成在 Git 仓库之外的新目录。不要把私钥提交、粘贴到聊天或打印到日志。

```powershell
go -C launcher run ./cmd/dsh-update keygen -dir "$HOME/.dsh-manager-update-keys"
```

- 将 `DSH_UPDATE_PUBLIC_KEY.txt` 中的 Base64 公钥放进 **仓库级 Actions Variable** `DSH_UPDATE_PUBLIC_KEY`。发布版会把这个公钥编译进程序。
- 将 `DSH_UPDATE_PRIVATE_KEY.txt` 中的 Base64 私钥种子放进 **`production` 环境的 Actions Secret** `DSH_UPDATE_PRIVATE_KEY`。它只在签名步骤使用，应离线备份。建议给 `production` 环境加默认分支限制和审核人。
- 一条升级路径必须继续使用同一个信任公钥；换钥匙后，旧客户端不会信任新签名。未内置公钥的旧包也不会自动信任仓库上的新公钥，需要手动安装首个带公钥的发布版。

## GitHub Actions

| 工作流 | 触发 | 结果 |
| --- | --- | --- |
| [Go launcher](../.github/workflows/go-launcher.yml) | PR、`main` 提交、被发版工作流调用 | 两端 runner 分别测试、静态检查和打包。上传 Windows x64 和 macOS ARM64 ZIP，不发布 Release。 |
| [Go launcher release candidate](../.github/workflows/release.yml) | 从默认分支手动执行 | 从同一提交重新构建，核对两个平台的来源和校验值，汇总候选包。可选生成带签名更新资产的预发行草稿。 |

只打包时保持 `create_draft` 关闭，无需签名配置，也不会创建 Release。要发给带更新公钥的用户，启用 `create_draft`，填写尚未使用的版本 tag（如 `v0.1.0-rc.1`）。工作流把 tag 和公钥嵌入两端原生包并核对构建来源；再在 `production` 环境签署 `dsh-manager-update.json`，附上从 Windows ZIP 原样提取的更新 EXE、macOS 应用 ZIP 和 SHA-256 清单。私钥不传给构建任务。

生成的是**预发行草稿**，客户端看不到草稿。维护者复核并公开发布后，已安装的签名更新版才会看到它。发布正式 tag 时，取消 GitHub Release 的预发行标记；正式版只接受比自己更新的正式发布，预发行版也可接收更高版本的预发行。

## 更新安装与平台签名

主窗口的「启动器更新」检查 GitHub Releases。下载并验证更新时不会停止当前 DSH；确认「安装并重启」后，若 DSH 正在运行，会先在安全停机后替换并重启 Manager。该操作不改变 DSH/npm 版本、不替换官方 Desktop，也不恢复用户数据。更新后可以按需再启动 DSH Web。

Ed25519 的更新签名与平台代码签名是两套机制。当前 Windows 包未做 Authenticode 签名，macOS 为 ad-hoc 签名、未做 Developer ID 签名或公证；不能把更新包验签当成 SmartScreen 或 Gatekeeper 认证。安装目录必须允许当前用户写入。验证失败时不会用未验证的版本替换现有应用。
