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

产物在 `launcher/build/`：`DSH-Manager-windows-x64.zip`、`DSH-Manager-macos-arm64.zip`。Windows ZIP 包含 `DSHManager.exe`，macOS ZIP 包含 `DSH Manager.app`；两者均带依赖许可。每台机器只构建本机平台的原生包。

## GitHub Actions

| 工作流 | 触发 | 产物或动作 |
| --- | --- | --- |
| [Go launcher](../.github/workflows/go-launcher.yml) | PR、`main` 的提交、被发版工作流调用 | Windows x64 与 Apple Silicon runner 分别测试、静态检查和打包，上传 `dsh-manager-candidate-windows-x64` 与 `dsh-manager-candidate-macos-arm64`。不创建 Release。 |
| [Go launcher release candidate](../.github/workflows/release.yml) | 从默认分支手动执行 | 从本次分派的同一个提交构建两个平台，在 `dsh-manager-release-candidate` 中汇总 ZIP、`SHA256SUMS.txt` 和 `build-provenance.json`。可选择创建预发行草稿。 |

默认只打包：在 Actions → Go launcher release candidate → Run workflow 运行，保持 `create_draft` 关闭。无需生成 tag，也不会创建或发布 Release。

确实需要创建草稿时，启用 `create_draft` 并指定一个尚未使用的预发行 tag（例如 `v0.1.0-rc.1`）。工作流拒绝重用既有 tag 或 Release。草稿步骤使用 `production` 环境；可为该环境设置默认分支限制和审核人。核对草稿的提交、文件名和校验值后，再由维护者决定是否公开发布。分支上的改动需要进入默认分支，才能按这个流程发版。

## 签名和更新边界

候选包面向开发验证：Windows 当前未做 Authenticode 签名，macOS 仅 ad-hoc 签名、未做 Developer ID 签名或 Apple 公证。SHA-256 用于核对文件完整性，不代表平台或发行者签名。没有完成的平台信任检查不能写成已通过。

Manager 的版本通过 GitHub Releases 分发；Manager 自身的应用内更新尚未接入。应用中的「检查更新」只检查官方 DSH 的 npm 渠道，不更新 Manager 或官方 Desktop。
