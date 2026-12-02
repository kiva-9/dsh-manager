# 构建、验收与发行

## 本机

使用 Apple Silicon Mac、macOS 14 或更高版本及 Swift 6.2 工具链。完整 Xcode 可运行全部 Swift Testing / XCTest。仅安装 Command Line Tools 也可构建 app，运行 helper 进程测试、Manager 自更新夹具和 SwiftUI 渲染。

```sh
sh Scripts/run-tests.sh
sh Scripts/assemble-app.sh
sh Scripts/package-release.sh
sh Scripts/verify-candidate.sh build/dist
```

输出包括 ARM64 app、DMG、ZIP、SHA256SUMS、SBOM 和构建来源。默认 Manager 版本为 2.0.0。需要时可设置 `MARKETING_VERSION`、`BUILD_NUMBER`、`GIT_COMMIT` 和 `SOURCE_DIRTY`。本机未配置签名身份时使用 ad-hoc 签名。

真实 npm 场景每次创建新的私有临时根，使用测试钥匙串实现和真实 helper。成功后清理测试服务和目录。检查默认浏览器接收动作时，会在系统默认浏览器打开一次本次测试的官方页面。

```sh
.build/release/dsh-smoke live --open-browser
.build/release/dsh-smoke self-update
```

手工调试可运行 `DSHMANAGER_STATE_ROOT="$PWD/.local-state" build/DSHManager.app/Contents/MacOS/DSHManager`。隔离根模式避免为真实应用更改系统登录项或发通知。

## GitHub Actions

| 工作流 | 触发与产物 |
| --- | --- |
| PR | Pull request 触发。Apple Silicon runner 编译、运行测试及渲染，组装并上传测试 app 与安装包。 |
| Candidate | main 收到提交或手动启动。构建、测试、打包并核对候选包，保存候选安装包和证据。 |
| Publish | 手工指定版本、tag 和已通过的候选 run/artifact。验证候选来源及提交，使用 production 环境签名和公证，再发布 GitHub Release。 |

Publish 需要 `SIGNING_IDENTITY`、`BUILD_CERTIFICATE_BASE64`、`BUILD_CERTIFICATE_PASSWORD`、`APPLE_ID`、`APPLE_APP_SPECIFIC_PASSWORD` 和 `APPLE_TEAM_ID`。这些值由 Actions secrets 提供。PR 和候选工作流可以使用 ad-hoc 签名独立执行。

Manager 自更新默认查询本仓库 Release，供下载的是 ARM64 ZIP 及对应校验信息。定制构建可设置 `DSH_MANAGER_GITHUB_REPOSITORY` 或 `DSH_MANAGER_UPDATE_FEED_URL`。切换 DSH 的 npm 渠道不会改变 Manager 的更新来源。
