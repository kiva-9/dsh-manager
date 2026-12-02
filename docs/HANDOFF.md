# 维护交接

## 项目入口

DSH Manager 管理 macOS 上的本地 DeepSeek Harness Web 实例。用户从菜单栏或原生管理窗口操作，Web 页面由系统默认浏览器打开。构建、安装、数据位置和自更新配置见[中文指南](../README.md)。已验证的行为及其测试范围见[验收记录](ACCEPTANCE.md)，维护优先级见[工程审计](ENGINEERING-AUDIT.md)。

## 本机复查

在 Apple Silicon Mac 的仓库根目录执行。真实验收会联网、执行官方 npm 生命周期脚本并创建测试数据。使用专用目录可保留 JSONL 和诊断结果供复核。

```sh
swift build -c release --arch arm64 -Xswiftc -warnings-as-errors
sh Scripts/run-tests.sh
mkdir -p artifacts/acceptance
.build/release/dsh-smoke live \
  --root "$PWD/artifacts/acceptance/live-root" --keep-root \
  --helper "$PWD/.build/release/DSHNodeHelper" --open-browser \
  --out artifacts/acceptance/live-acceptance.jsonl
sh Scripts/assemble-app.sh
swift Scripts/check-native-window.swift "$PWD/build/DSHManager.app/Contents/MacOS/DSHManager"
sh Scripts/run-native-onboarding.sh --window-only
sh Scripts/package-release.sh
sh Scripts/verify-candidate.sh build/dist
```

运行真实验收期间应保持该次使用的 helper 二进制稳定。Manager 会检查启动时记录的进程身份；在并行开发环境可把同一构建的 helper 复制到专用目录后传给 `--helper`。身份不符时保留现场，仅在重新核对身份后操作对应实例。

使用 `sh Scripts/run-native-onboarding.sh` 可另从空目录跑原生应用的创建、更新与回滚。使用 `sh Scripts/run-native-restore.sh /path/to/runtime/generation` 可对已安装的官方运行时制作隔离副本，验证真实备份恢复。追加 `--interrupt` 可在观察到新指针后强制退出验收进程，并由新进程核对恢复结果。

## 上游变动时优先复核

1. 使用官方 Registry 重新解析渠道，核对精确版本、Node engines、平台依赖、SRI 和实际安装树的脚本。保留 npm 的依赖解析和安装语义。
2. 检查目标包的 CLI 帮助。自定义 Web Profile 首次初始化在新的私有目录完成，再以独占方式发布；已有 Profile 必须保留。
3. 验证当批就绪日志、缺失或错误 token 的拒绝响应、正确凭据的重定向与 Cookie。确认管理窗口可打开同一启动批次的官方入口。
4. 使用两个独立实例复查停止、脱离与接管、端口冲突、更新、显式回滚和切换失败恢复。检查当前 activation 和两个数据目录的实际内容。
5. 正式发布前核对 Apple 签名、公证、装订、候选来源与最终校验和。源码公开、本机 ad-hoc 安装包和经过公证的正式发行各有独立证据。

`artifacts/`、`build/` 和本机测试状态不进入 Git。公开缺陷报告时请使用脱敏诊断摘要。历史架构与实现计划记录了设计目标；判断运行状态应查看当前实现、验收记录和工作流结果。
