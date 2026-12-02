# DSH Manager 构建与发行方案

- 文档日期：2026-12-02
- 适用范围：macOS Apple Silicon 原生应用；当前交付目标只有 `arm64`。
- 文档状态：可执行方案，不代表 Manager 源码、签名证书、公证或 GitHub Actions 已经存在或已经验收。
- 基线：`PRODUCT.md` 与 `docs/DSH-AUDIT.md`。本文件只定义 Manager 自身的构建与发行，不重新定义 DSH 运行时安装事务。

## 1. 目标与非目标

### 1.1 目标

1. 在只有 Command Line Tools（CLT）和 macOS SDK 的 Apple M4 上完成构建、测试、手动 `.app` 组装、ad-hoc 签名和 DMG 制作。
2. 使用 Swift Package Manager（SwiftPM）管理 Swift 依赖，使用 SwiftUI/AppKit 构建原生主进程；不引入 Electron。
3. 产出可验证的 `arm64` release 包，并保留一条可升级到 Developer ID、Hardened Runtime、公证和 stapling 的发布路径。
4. PR、候选包和人工审批发布使用同一套构建逻辑、清单格式和门禁，避免不同流程产出不可比较的字节。
5. Manager 自更新与 DSH 运行时更新分离；更新 feed 不读取、不映射、不缓存 npm dist-tag。

### 1.2 非目标

- 不在本机生成 Mac App Store 包，不采用 App Sandbox 发行模型。
- 不承诺 x86_64、Intel Mac、Rosetta 或 universal binary 支持；x86_64 最多作为可选交叉编译检查。
- 不把 DSH npm 包、Node 或第三方原生 addon 打进 Manager 的 `.app`；如未来确需内置，必须作为独立、可审计的构建输入重新评审。
- 不在没有 Developer ID 证书和公证凭据时声称包已签名、已公证或可通过 Gatekeeper 无障碍分发。

## 2. 本机 CLT 约束与工具链

编写时已实测本机为 Apple M4、macOS 27.2.1、Swift 6.2，`xcode-select -p` 指向 `/Library/Developer/CommandLineTools`，macOS SDK 位于 CLT 的 `SDKs/MacOSX.sdk`。这些值是构建时的环境证据，不是应用内常量。

CLT-only 环境可以使用：

| 能力 | 工具 | 说明 |
|---|---|---|
| SwiftPM 构建/测试 | `swift build`、`swift test`、`swift package` | 不依赖 `xcodebuild` |
| SDK/工具定位 | `xcrun --sdk macosx --show-sdk-path`、`xcrun --find ...` | CI 中也应通过 `xcrun` 解析，不写死 SDK 路径 |
| 图标 | `sips`、`iconutil` | 从高质量 PNG 生成 `.icns` |
| plist | `plutil`、`/usr/libexec/PlistBuddy` | 手动生成并校验 `Info.plist` |
| 签名/验签 | `codesign`、`security`、`lipo`、`file` | ad-hoc 不需要证书 |
| 公证 | `xcrun notarytool`、`xcrun stapler` | 工具可用不等于已有凭据或已公证 |
| DMG | `hdiutil`、`ditto` | 生成只读压缩镜像和保留元数据的 ZIP |
| 哈希 | `shasum -a 256` | 发布清单必须使用 SHA-256 |

CLT-only 的边界：

- SwiftPM 生成的是裸 executable，不会自动生成 `.app`、`Info.plist` 或图标；第 5 节手动完成。
- 不使用 Asset Catalog、`actool` 或 Xcode build settings；所有发布元数据由脚本注入并校验。
- `swift test` 可运行 SwiftPM 单元/集成测试；依赖 Xcode 的 UI test target 不能在本机声称通过。UI 验收使用 AppKit snapshot harness、可访问性检查和人工 smoke，或转移到有完整 Xcode 的 CI。
- 不默认关闭 SwiftPM sandbox。若插件或依赖触发 sandbox 问题，应修复依赖或明确记录例外，而不是在发布脚本中全局加 `--disable-sandbox`。

## 3. 版本、渠道与动态解析规则

### 3.1 不允许硬编码的数据

以下数据必须在运行时或构建时从权威来源解析，不得硬编码当前 npm 映射，也不得写成源码常量、Info.plist 常量或 CI 映射表：

| 数据 | 权威来源 | 禁止做法 |
|---|---|---|
| DSH npm 渠道到精确版本的映射 | 运行时查询 npm Registry `dist-tags` | 写死 `latest/next/alpha -> x.y.z` |
| DSH 精确版本、engines、依赖、tarball、SRI | Registry packument 与完整 lockfile | 把审计报告中的版本值复制进二进制 |
| Node 版本与 ABI | 目标 DSH 的 `engines.node` 和 Node 官方发布元数据 | 假定系统 Node 或固定当前 Node 版本 |
| Manager 版本 | Git tag 或发布清单输入 | 在源码中维护当前版本号 |
| Manager 更新渠道 | 发布输入与更新 feed 配置 | 把 Manager 渠道映射到 npm/Desktop 渠道 |
| Runner、Action、构建工具版本 | 仓库变量、完整 commit SHA、工具输出 | 假设 `macos-latest` 一定是 arm64，或使用浮动 Action tag |

Manager 自更新使用独立 feed 或 GitHub Releases；npm 的 `latest`/`next`/`alpha` 与 Desktop 的 `stable`/`nightly` 是外部运行时渠道。四套命名即使同名也不得互相推导。Manager 更新渠道只由发布输入配置。

### 3.2 Manager 版本解析

- release 构建必须从受保护 Git tag 或发布服务输入获得 `MARKETING_VERSION`，并验证它是合法语义化版本。
- `BUILD_NUMBER`/`CURRENT_PROJECT_VERSION` 必须是单调递增的数字点分串，由发布服务或 CI 输入提供；不能只复用 marketing version。
- 本地临时包可以显式传入版本，但发布元数据必须标记 `sourceDirty`、`signingMode` 和 `notarizationStatus`，不能伪装成正式 release。
- 每次构建记录 `commit`、是否 dirty、workflow、run ID、run attempt、Swift/SDK 版本、部署目标、架构、`Package.resolved` 哈希和最终产物哈希。
- `swift-tools-version` 是 Package manifest 的语法最低版本，不属于 DSH 版本或更新渠道；它应与项目支持的工具链策略一致，并由 CI 记录实际编译器版本。

## 4. SwiftPM 工程形态

目标工程使用 SwiftPM 多 target 和三个 executable product，而不是 Xcode project 或 Electron。以下是必须实现的 target 图（省略测试 target 的完整列表）：

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DSHManager",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DSHManagerCore", targets: ["DSHManagerCore"]),
        .library(name: "DSHManagerStorage", targets: ["DSHManagerStorage"]),
        .library(name: "DSHManagerRuntime", targets: ["DSHManagerRuntime"]),
        .library(name: "DSHManagerPlatform", targets: ["DSHManagerPlatform"]),
        .library(name: "DSHManagerUI", targets: ["DSHManagerUI"]),
        .executable(name: "DSHManager", targets: ["DSHManagerApp"]),
        .executable(name: "DSHNodeHelper", targets: ["DSHNodeHelper"]),
        .executable(name: "dsh-smoke", targets: ["dsh-smoke"])
    ],
    targets: [
        .target(name: "DSHManagerCore"),
        .target(name: "DSHManagerStorage", dependencies: ["DSHManagerCore"]),
        .target(name: "DSHManagerRuntime", dependencies: ["DSHManagerCore", "DSHManagerStorage", "CArchive"]),
        .target(name: "DSHManagerPlatform", dependencies: ["DSHManagerCore"]),
        .target(name: "DSHManagerUI", dependencies: ["DSHManagerCore"]),
        .executableTarget(name: "DSHManagerApp", dependencies: ["DSHManagerCore", "DSHManagerStorage", "DSHManagerRuntime", "DSHManagerPlatform", "DSHManagerUI"]),
        .executableTarget(name: "DSHNodeHelper", dependencies: ["DSHManagerCore"]),
        .executableTarget(name: "dsh-smoke", dependencies: ["DSHManagerCore", "DSHManagerStorage", "DSHManagerRuntime"]),
        .systemLibrary(name: "CArchive"),
        .testTarget(name: "DSHManagerCoreTests", dependencies: ["DSHManagerCore"]),
        .testTarget(name: "DSHManagerStorageTests", dependencies: ["DSHManagerStorage"]),
        .testTarget(name: "DSHManagerRuntimeTests", dependencies: ["DSHManagerRuntime"]),
        .testTarget(name: "DSHManagerAppTests", dependencies: ["DSHManagerApp"])
    ]
)
```

约束：

- `@main` 入口位于 `DSHManagerApp`，使用 SwiftUI `App`/Scene 与 AppKit `NSApplication`、`MenuBarExtra`、管理窗口和 Settings。
- 唯一应用形态是 `LSUIElement` Agent；`Info.plist` 必须设置 `LSUIElement=true`。关闭窗口不退出，菜单栏继续工作。
- `DSHNodeHelper` 是 MVP 必带独立 Mach-O，必须构建、复制到 `Contents/Helpers/`、单独签名并记录架构/hash；不能把它列为未来能力。
- 主进程不直接加载 DSH 插件或第三方原生 addon。`dsh-smoke` 是测试工具，不进入 `.app`。
- SwiftPM 依赖必须提交 `Package.resolved`。CI 先执行 `swift package resolve`，随后断言 lockfile 未变化。
- 如果 target 声明 resources，SwiftPM 会生成 resource bundle；组装 `.app` 时必须把实际生成的 bundle 复制到 `Contents/Resources`，并验证 `Bundle.module` 或 `Bundle.main` 能在打包后的位置解析。不能只在 `.build` 目录里运行成功。
- 部署目标由 `MACOSX_DEPLOYMENT_TARGET` 统一注入。基线为 macOS 14.0；若源码使用更新 API，必须提高基线并用 `@available` 明确兼容策略，不能靠本机最新 SDK 偶然编过。

## 5. 本机 arm64 release 构建

### 5.1 构建输入

发布脚本应要求以下输入，缺少时 fail-closed：

```sh
: "${MARKETING_VERSION:?set marketing version}"
: "${BUILD_NUMBER:?set monotonic build number}"
: "${BUNDLE_ID:?set stable bundle identifier}"
: "${MACOSX_DEPLOYMENT_TARGET:=14.0}"
: "${ICON_SOURCE:?set 1024px source PNG}"
: "${SIGNING_MODE:=adhoc}"       # adhoc | developer-id
```

校验规则：

- `MARKETING_VERSION` 符合语义化版本；`BUILD_NUMBER` 符合 `^[0-9]+(\.[0-9]+){0,2}$`。
- `BUNDLE_ID` 只允许反向 DNS 字符集，且在所有版本中保持稳定。
- release 构建要求干净工作树；local ad-hoc 可以容忍 dirty，但必须把 dirty 状态写入元数据。
- `ICON_SOURCE` 至少为 1024×1024、sRGB、无预置圆角的 PNG。

### 5.2 SwiftPM release 命令

```sh
TRIPLE="arm64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}"

swift package resolve
git diff --exit-code -- Package.swift Package.resolved

swift test --triple "$TRIPLE"
swift build -c release --triple "$TRIPLE" --product DSHManager
swift build -c release --triple "$TRIPLE" --product DSHNodeHelper
swift build -c release --triple "$TRIPLE" --product dsh-smoke

BIN_DIR="$(swift build -c release --triple "$TRIPLE" --product DSHManager --show-bin-path)"
BIN="$BIN_DIR/DSHManager"
HELPER="$BIN_DIR/DSHNodeHelper"
HARNESS="$BIN_DIR/dsh-smoke"

for binary in "$BIN" "$HELPER" "$HARNESS"; do
    test -x "$binary"
    lipo -verify_arch arm64 "$binary"
    test "$(lipo -archs "$binary")" = "arm64"
    file "$binary"
done
```

说明：

- 本机 M4 使用原生 arm64 编译，不依赖 Rosetta。
- `--triple` 同时约束架构和部署目标；不要用当前 SDK 默认目标替代发布目标。
- `swift test` 使用与发布相同的 arm64 triple。UI/Xcode-only 测试另列，不得混入“已通过”结论。
- 主 executable、`DSHNodeHelper` 和 `dsh-smoke` 每个 Mach-O 都执行 `lipo -verify_arch arm64`；helper 是 MVP 必需产物。

### 5.3 手动组装 `.app`

SwiftPM 不生成 `.app`。使用全新的临时 staging 目录，不覆盖已有发布目录：

```sh
WORK="$(mktemp -d "${TMPDIR:-/tmp}/dsh-manager-build.XXXXXX")"
APP="$WORK/DSHManager.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

install -m 755 "$BIN" "$APP/Contents/MacOS/DSHManager"
install -m 755 "$HELPER" "$APP/Contents/Helpers/DSHNodeHelper"
install -m 644 Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
install -m 644 Resources/Entitlements/DSHManager.entitlements "$APP/Contents/Resources/DSHManager.entitlements"
install -m 644 Resources/Entitlements/DSHNodeHelper.entitlements "$APP/Contents/Resources/DSHNodeHelper.entitlements"
```

如果 SwiftPM 生成了 resource bundle，按实际名称复制并验证：

```sh
# 示例名称由 target/product 名决定；脚本必须断言实际 bundle 存在。
RESOURCE_BUNDLE="$BIN_DIR/DSHManager_DSHManager.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    ditto "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"
fi
```

最终目录形态：

```text
DSHManager.app/
└── Contents/
    ├── MacOS/DSHManager
    ├── Helpers/DSHNodeHelper
    ├── Resources/
    │   ├── DSHManager.icns
    │   ├── PrivacyInfo.xcprivacy
    │   ├── DSHManager.entitlements
    │   ├── DSHNodeHelper.entitlements
    │   ├── RuntimeManifest.schema.json
    │   └── bundle-manifest.json
    └── Info.plist
```

`Scripts/assemble-app.sh` 必须生成 `bundle-manifest.json`，列出必需条目、架构、mode、SHA-256、resource bundle 实际路径和签名占位；`Scripts/verify-bundle.sh` 在签名前后校验条目齐全、PrivacyInfo 可解析、entitlements 与预期集合一致、helper 为 arm64、图标存在且无额外 Mach-O。`dsh-smoke` 不复制进 `.app`。不能把另一架构的 Node、addon 或 shell 脚本当作可执行主程序。

### 5.4 生成 `Info.plist`

可用 CLT 自带的 `plutil` 与 `PlistBuddy` 直接生成，避免文本模板替换遗漏：

```sh
PLIST="$APP/Contents/Info.plist"
plutil -create xml1 "$PLIST"
PB="/usr/libexec/PlistBuddy"

"$PB" -c "Add :CFBundleDevelopmentRegion string en" "$PLIST"
"$PB" -c "Add :CFBundleExecutable string DSHManager" "$PLIST"
"$PB" -c "Add :CFBundleIdentifier string $BUNDLE_ID" "$PLIST"
"$PB" -c "Add :CFBundleInfoDictionaryVersion string 6.0" "$PLIST"
"$PB" -c "Add :CFBundleName string DSHManager" "$PLIST"
"$PB" -c "Add :CFBundleDisplayName string DSH Manager" "$PLIST"
"$PB" -c "Add :CFBundlePackageType string APPL" "$PLIST"
"$PB" -c "Add :CFBundleShortVersionString string $MARKETING_VERSION" "$PLIST"
"$PB" -c "Add :CFBundleVersion string $BUILD_NUMBER" "$PLIST"
"$PB" -c "Add :CFBundleIconFile string DSHManager.icns" "$PLIST"
"$PB" -c "Add :CFBundleSupportedPlatforms array" "$PLIST"
"$PB" -c "Add :CFBundleSupportedPlatforms:0 string MacOSX" "$PLIST"
"$PB" -c "Add :LSMinimumSystemVersion string $MACOSX_DEPLOYMENT_TARGET" "$PLIST"
"$PB" -c "Add :LSApplicationCategoryType string public.app-category.developer-tools" "$PLIST"
"$PB" -c "Add :NSPrincipalClass string NSApplication" "$PLIST"
"$PB" -c "Add :NSHighResolutionCapable bool true" "$PLIST"
"$PB" -c "Add :LSUIElement bool true" "$PLIST"

plutil -lint "$PLIST"
test "$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")" = "$MARKETING_VERSION"
test "$(plutil -extract CFBundleVersion raw -o - "$PLIST")" = "$BUILD_NUMBER"
test "$(plutil -extract LSMinimumSystemVersion raw -o - "$PLIST")" = "$MACOSX_DEPLOYMENT_TARGET"
```

以下是等价字段模板，供 review 和 diff 使用。所有版本、build、部署目标和 bundle ID 都从已验证的构建输入注入：

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>DSHManager</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>DSHManager</string>
  <key>CFBundleDisplayName</key><string>DSH Manager</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${MARKETING_VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>CFBundleIconFile</key><string>DSHManager.icns</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>LSMinimumSystemVersion</key><string>${MACOSX_DEPLOYMENT_TARGET}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSUIElement</key><true/>
</dict>
</plist>
```

要求：

- 用 `plutil -lint` 校验，并用 `plutil -p` 回读版本、build、bundle ID、部署目标，防止模板替换失败。
- Manager 是 `LSUIElement` Agent，同时提供菜单栏和完整管理窗口；关闭窗口不退出。
- `PrivacyInfo.xcprivacy` 必须存在、`plutil -lint` 通过，并列入 bundle manifest；缺失即组装失败。
- 主 app 与 helper entitlements 必须由受版本控制的资源生成，`plutil -lint` 通过，实际签名 entitlements 与文件哈希一致；不得只引用不存在的路径。
- 不添加麦克风、屏幕录制等产品不需要的权限说明；不添加宽松 ATS 例外。
- Manager 自更新当前使用 GitHub Releases 或 JSON feed + SHA-256，不依赖 Sparkle；Sparkle/EdDSA appcast 是可选后续增强。

### 5.5 手动生成 `.icns`

CLT 环境不需要 Xcode Asset Catalog。源图建议为 1024×1024 PNG，图标内容不预绘 macOS 窗口圆角：

```sh
ICONSET="$WORK/DSHManager.iconset"
mkdir -p "$ICONSET"

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_SOURCE" \
        --out "$ICONSET/icon_${size}x${size}.png"
    sips -z "$((size * 2))" "$((size * 2))" "$ICON_SOURCE" \
        --out "$ICONSET/icon_${size}x${size}@2x.png"
done

iconutil -c icns -o "$APP/Contents/Resources/DSHManager.icns" "$ICONSET"
test -s "$APP/Contents/Resources/DSHManager.icns"
```

验收时检查 `.app` 在 Finder 中显示图标、`CFBundleIconFile` 与文件名一致、`iconutil` 无缺失尺寸告警。

## 6. 签名与公证门禁

### 6.1 三种发行模式

| 模式 | App 签名 | Hardened Runtime | 公证/stapling | `spctl` | 允许用途 |
|---|---|---|---|---|---|
| `adhoc` | ad-hoc | 否 | 否 | 不作为通过门禁 | 本机 Apple Silicon 可运行包、PR/候选包 |
| `candidate` | ad-hoc 或 Developer ID | 可选 | 否 | 否 | 内部验证，明确标记候选 |
| `production` | Developer ID Application | 必须 | 必须 app 与 DMG 均公证并 staple | 必须通过 | 公开发布、更新 feed |

没有签名证书时，本地交付只能是 `adhoc` 可运行包。ad-hoc 签名满足 Apple Silicon 的基本代码签名要求，但不代表 Gatekeeper 信任；通过浏览器下载的带 quarantine 文件仍可能被拦截。发布说明必须写明“ad-hoc signed for local Apple Silicon use; not Developer ID signed or notarized”，不能声称已公证。

### 6.2 ad-hoc 本地签名

MVP 必带 helper，因此至少逐个签名：

```sh
codesign --force --sign - --options runtime \
    --entitlements Resources/Entitlements/DSHNodeHelper.entitlements \
    "$APP/Contents/Helpers/DSHNodeHelper"
codesign --force --sign - --options runtime \
    --entitlements Resources/Entitlements/DSHManager.entitlements \
    "$APP/Contents/MacOS/DSHManager"
codesign --force --sign - --options runtime "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"
plutil -lint "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
lipo -verify_arch arm64 "$APP/Contents/MacOS/DSHManager"
lipo -verify_arch arm64 "$APP/Contents/Helpers/DSHNodeHelper"
```

所有嵌套 Mach-O/bundle 必须按“最内层 Mach-O → 嵌套 bundle → 主 app”的顺序逐个签名。不要用 `codesign --deep --sign` 作为生产签名策略；`--deep` 只用于最终递归验签辅助。

ad-hoc 模式的本地门禁是：构建、测试、plist/图标、架构、`codesign --verify`、ZIP/DMG 完整性和启动 smoke 全部通过。`spctl --assess` 对 ad-hoc 包预期可能拒绝，不能把该拒绝描述为签名成功，也不能用删除 quarantine 的方式绕过用户安全意识。

### 6.3 Developer ID 与 Hardened Runtime

production 模式必须先确认身份：

```sh
security find-identity -v -p codesigning
: "${DEVELOPER_ID:?set exact Developer ID Application identity}"
```

签名原则：

1. 先枚举 app 内所有嵌套 Mach-O/bundle，逐一签名并记录路径、架构和哈希。
2. 主 app 使用最小 entitlements；Manager 不使用 App Sandbox。
3. `com.apple.security.cs.allow-jit` 只给确需 V8 JIT 的 Node helper/Node。
4. `com.apple.security.cs.allow-unsigned-executable-memory` 仅在 x86_64 Node 实测需要时使用；当前 arm64 产品不默认添加。
5. `com.apple.security.cs.disable-library-validation` 只给必须加载未签名第三方 addon 的 helper，且需安全评审；主 app 不添加。
6. 不复制 Electron 的全部 entitlements；每项权限都要有运行时需求和测试证据。

helper 和主 app 必须使用各自的最小 entitlements 单独签名：

```sh
codesign --force \
    --options runtime \
    --timestamp \
    --sign "$DEVELOPER_ID" \
    --entitlements Resources/Entitlements/DSHNodeHelper.entitlements \
    "$APP/Contents/Helpers/DSHNodeHelper"
codesign --force \
    --options runtime \
    --timestamp \
    --sign "$DEVELOPER_ID" \
    --entitlements Resources/Entitlements/DSHManager.entitlements \
    "$APP/Contents/MacOS/DSHManager"
codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP"
```

动态 Node/DSH 原生组件按第 6.5 节独立处理，不混入 Manager app 签名。签名后执行：

```sh
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --requirements=1 --verbose=4 "$APP"
lipo -verify_arch arm64 "$APP/Contents/MacOS/DSHManager"
lipo -verify_arch arm64 "$APP/Contents/Helpers/DSHNodeHelper"
```

### 6.4 公证顺序

production 模式采用“app 先公证并 staple，再制作 DMG；DMG 再单独公证并 staple”的顺序：

```sh
ZIP="$WORK/DSH-Manager-${MARKETING_VERSION}-${BUILD_NUMBER}-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

xcrun notarytool submit "$ZIP" \
    --key "$NOTARY_API_KEY_PATH" \
    --issuer "$NOTARY_API_ISSUER" \
    --key-id "$NOTARY_API_KEY_ID" \
    --wait

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute -vv "$APP"
```

然后从已 staple 的 app 制作 DMG，签名并公证 DMG：

```sh
codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
xcrun notarytool submit "$DMG" \
    --key "$NOTARY_API_KEY_PATH" \
    --issuer "$NOTARY_API_ISSUER" \
    --key-id "$NOTARY_API_KEY_ID" \
    --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
```

也可以使用 `notarytool keychain-profile` 保存临时 profile，避免在命令行重复传 issuer/key ID；profile 同样只存在于临时 keychain。API key 文件权限必须为 `0600`，作业结束删除。

门禁：

- `notarytool submit --wait` 必须返回 accepted；不要只看进程退出码，应解析 JSON 中的 `status=Accepted`。rejected、invalid 或超时都阻止发布。
- app 和 DMG 都必须 `stapler validate` 成功。
- `spctl --assess --type execute -vv` 必须通过。
- `codesign --verify --deep --strict`、`hdiutil verify`、SHA-256 复核必须通过。
- 公证 submission ID、status、签名 identity、Team ID 和时间写入 provenance，不写入私钥或 API key。

### 6.5 动态 DSH 原生组件签名清单

DSH、Node 和原生 addon 不进入 Manager `.app`，但它们是真实运行交付的一部分，必须有独立安装门禁：

- 安装后枚举 generation prefix 中所有 Mach-O、dylib、`.node`、`spawn-helper`、`rg` 和其他可执行文件，记录相对路径、架构、SHA-256、原签名状态和 CDHash。
- 有效签名保留并记录；无签名文件按最小 entitlements ad-hoc 签名；无效签名、架构不符或脚本执行后出现未审计 Mach-O 时 quarantine/fail-closed。
- 脚本执行前后各枚举一次，diff 写入 `native-code-signatures.json`；安装 receipt 和 UI 安装报告显示真实状态。
- Node 官方下载至少校验 HTTPS + 官方 SHA-256，并明确记录 `httpsAndSha256Only`；不得声称验证了未验证的发布签名。
- 在干净 macOS 账户运行 PTY、Session flock、ripgrep、sharp、spawn-helper 和 Web 认证 smoke；不能只用开发者本机已授权环境。

## 7. ZIP、DMG 与本地交付

### 7.1 ZIP

ZIP 用于手动分发和后续独立更新器，必须包含已签名、已按模式公证的 `.app`，并保留 executable bit、resource fork 和扩展属性；MVP 不自动安装 ZIP：

```sh
ZIP="$WORK/DSH-Manager-${MARKETING_VERSION}-${BUILD_NUMBER}-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
unzip -l "$ZIP"
```

ZIP 根目录应只有 `DSHManager.app/`，不能多包一层临时目录。

### 7.2 DMG

DMG 使用只读压缩格式，提供标准“拖到 Applications”布局：

```sh
DMG_STAGE="$WORK/dmg-stage"
mkdir -p "$DMG_STAGE"
ditto "$APP" "$DMG_STAGE/DSHManager.app"
ln -s /Applications "$DMG_STAGE/Applications"

DMG="$WORK/DSH-Manager-${MARKETING_VERSION}-${BUILD_NUMBER}-arm64.dmg"
hdiutil create \
    -volname "DSH Manager" \
    -srcfolder "$DMG_STAGE" \
    -format UDZO \
    "$DMG"

hdiutil verify "$DMG"
```

注意：

- DMG 文件名包含产品名、完整版本、build 和 `arm64`，版本来自构建输入。
- ad-hoc 本地包可以不做 Developer ID DMG 签名，但必须标记 `adhoc`；production DMG 必须按第 6 节签名、公证并 staple。
- 当前 macOS 的 `hdiutil create` 可能打印弃用警告但仍可工作；替换为 `diskutil image create` 前必须验证源目录、只读性、压缩和 `hdiutil verify` 等价性。
- ZIP 与 DMG 必须来自同一个已签名 app；禁止分别组装两份字节不同的 app。

### 7.3 本地 ad-hoc 交付结论

本机无证书时的最小可交付集合：

```text
DSH-Manager-<version>-<build>-arm64.dmg
DSH-Manager-<version>-<build>-arm64.zip
SHA256SUMS
build-metadata.json
```

`build-metadata.json` 必须包含：

```json
{
  "product": "DSH Manager",
  "marketingVersion": "<resolved>",
  "buildNumber": "<resolved>",
  "channel": "<resolved-manager-channel>",
  "commit": "<sha>",
  "sourceDirty": false,
  "architecture": "arm64",
  "deploymentTarget": "<resolved>",
  "signingMode": "adhoc",
  "hardenedRuntime": false,
  "notarizationStatus": "not_requested"
}
```

该集合只能描述为“本机 Apple Silicon ad-hoc 可运行包”。若要公开发布，必须走 production 门禁；不得把本地 ad-hoc 产物上传到正式更新 feed。

## 8. GitHub Actions 工作流

### 8.1 共同安全基线

所有工作流遵守：

- 默认 `permissions: contents: read`；只有发布作业按需提升 `contents: write`、`id-token: write`、`attestations: write`。
- 所有第三方 `uses:` 固定完整 commit SHA，不使用 `@main`、`@vN` 等浮动引用。
- checkout 设置 `persist-credentials: false`。
- PR 工作流不访问签名、公证、更新 feed 或对象存储 secret；不使用 `pull_request_target` 执行不可信 PR 代码。
- 构建输入、脚本和 workflow 变更都要 review；secret 只注入受保护环境或受保护分支的作业。
- 每个产物记录源码 commit、workflow run ID、attempt、工具链、lockfile 哈希和 artifact 哈希。
- 上传候选包前生成 GitHub artifact attestation；发布作业重新校验候选包来源和哈希。

### 8.2 PR 工作流：无发布凭据

触发：`pull_request`。

职责：

1. 在 Apple Silicon macOS runner 上解析 `Package.resolved`，断言 lockfile 未变化。
2. 执行 `swift test`、release arm64 构建、plist/图标校验、ad-hoc 签名和 DMG 结构检查。
3. 生成测试报告、依赖图、SBOM 输入、`SHA256SUMS` 和 build metadata。
4. 上传标记为 `pr-<sha>` 的测试 DMG/ZIP 与报告，保留期较短。
5. 不签名 Developer ID、不公证、不发布 Release、不写更新 feed。

骨架：

```yaml
on: pull_request
permissions:
  contents: read

jobs:
  build:
    # fork PR 只能使用临时 GitHub-hosted runner；同仓库 PR 才可使用自管 runner。
    runs-on: ${{ github.event.pull_request.head.repo.full_name == github.repository && vars.MACOS_ARM64_SELF_HOSTED_RUNNER || vars.MACOS_ARM64_HOSTED_RUNNER }}
    steps:
      - uses: actions/checkout@<full-commit-sha>
        with:
          persist-credentials: false
      - name: Assert Apple Silicon
        run: test "$(uname -m)" = arm64
      - name: Resolve and verify lockfile
        run: |
          swift package resolve
          git diff --exit-code -- Package.swift Package.resolved
      - name: Test and package ad-hoc candidate
        run: ./scripts/package-release.sh --signing-mode adhoc --channel pr
      - uses: actions/upload-artifact@<full-commit-sha>
        with:
          name: pr-${{ github.sha }}
          retention-days: 7
```

`./scripts/package-release.sh` 是未来需要实现的唯一打包入口；本文件不创建该脚本。PR 的 `channel=pr` 只用于元数据和临时目录，不进入正式 appcast。

### 8.3 主分支候选包工作流

触发：受保护主分支 push，或手动 `workflow_dispatch`。

职责：

1. 从干净 checkout 构建 release arm64 app。
2. 默认产出 ad-hoc 候选包，避免主分支长期接触签名私钥。
3. 生成候选 `.app`、DMG、ZIP、SBOM、依赖图、provenance 输入和 `SHA256SUMS`。
4. 上传 GitHub artifact，并生成 artifact attestation。
5. 候选元数据绑定 commit、run ID、attempt、`Package.resolved` 哈希和 SBOM 哈希；候选包明确标记 `candidate`。

候选包不是公开下载包，不写 `stable`/`beta` feed。若组织要求候选包也签名，只能在受保护 runner 上使用受保护环境凭据，并且仍不得跳过发布审批。

### 8.4 审批发布工作流

触发：`workflow_dispatch`，输入候选 run/artifact、Manager 渠道和发布 tag。

门禁：

- 只允许受保护分支或受保护 tag 触发；tag 指向的 commit 必须与候选包 commit 一致。
- 发布作业使用 `environment: production`，配置 required reviewers。
- `concurrency` 使用固定发布组，`cancel-in-progress: false`，防止签名/公证中途取消。
- 下载候选 artifact 后校验 attestation、`SHA256SUMS`、源码 SHA、架构和 SBOM 哈希。
- 在临时 keychain 中导入 Developer ID，重新签名候选 app；重新签名会改变最终字节，因此最终 DMG/ZIP 必须重新计算哈希。
- 执行 Hardened Runtime、app 公证/stapling、DMG 制作、DMG 公证/stapling 和全部验签门禁。
- 生成最终 SBOM/provenance/release manifest，上传 Release 资产，并发布到对应 Manager 更新渠道。
- 任一步失败都不更新 feed、不创建公开 Release；保留日志、submission ID 和候选包标识供审计。

简化骨架：

```yaml
on:
  workflow_dispatch:
    inputs:
      candidate_run:
        required: true
        type: string
      channel:
        required: true
        type: choice
        options: [stable, beta]

permissions:
  contents: read

jobs:
  publish:
    runs-on: ${{ vars.MACOS_ARM64_RUNNER }}
    environment: production
    permissions:
      contents: write
      actions: read
      id-token: write
      attestations: write
    concurrency:
      group: production-release
      cancel-in-progress: false
    steps:
      - uses: actions/download-artifact@<full-commit-sha>
        with:
          run-id: ${{ inputs.candidate_run }}
          github-token: ${{ secrets.GITHUB_TOKEN }}
      - name: Verify candidate provenance and hashes
        run: ./scripts/verify-candidate.sh
      - name: Sign, notarize, package and publish
        run: ./scripts/publish-release.sh --channel "${{ inputs.channel }}"
        env:
          SIGNING_MODE: developer-id
          REQUIRE_NOTARIZATION: "1"
```

上面的 `stable`/`beta` 是 Manager 发布渠道输入，不是 DSH npm 渠道映射。渠道目录和版本必须由发布输入解析；不得从 `latest` 或 `nightly` 推导 Manager 版本。

## 9. macOS ARM64 runner 与交叉编译策略

### 9.1 Runner 选择

- 权威 release 和测试必须运行在原生 Apple Silicon macOS runner 上。
- PR 使用 `vars.MACOS_ARM64_HOSTED_RUNNER`；同仓库 PR 可额外使用 `vars.MACOS_ARM64_SELF_HOSTED_RUNNER`，fork PR 必须留在 hosted runner。生产发布使用受保护的 `vars.MACOS_ARM64_RUNNER`。
- 不假设 `macos-latest` 的架构；每个 macOS job 第一步执行 `test "$(uname -m)" = arm64`，失败即停止。
- self-hosted runner 必须是干净、临时或可重置环境，尤其不能缓存签名 keychain、notary profile、对象存储凭据或后续 Sparkle 私钥。
- runner 标签和镜像会变化，仓库管理员应定期核对 GitHub 官方 runner 文档并更新变量；workflow 中不写死当前 label。

### 9.2 本机与 CI 的统一构建 triple

```sh
TRIPLE="arm64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}"
swift build -c release --triple "$TRIPLE" --product DSHManager
```

验收：

```sh
test "$(uname -m)" = arm64
test "$(lipo -archs "$BIN")" = "arm64"
lipo -verify_arch arm64 "$BIN"
```

### 9.3 可选 x86_64 交叉编译检查

当前产品不交付 x86_64。若需要提前发现 Intel 编译回归，可在 macOS SDK 上做 compile-only 检查：

```sh
X64_TRIPLE="x86_64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}"
swift build -c release --triple "$X64_TRIPLE" --product DSHManager
X64_BIN_DIR="$(swift build -c release --triple "$X64_TRIPLE" --product DSHManager --show-bin-path)"
X64_BIN="$X64_BIN_DIR/DSHManager"
lipo -verify_arch x86_64 "$X64_BIN"
test "$(lipo -archs "$X64_BIN")" = "x86_64"
```

限制：

- 交叉编译结果不能替代 arm64 原生测试，也不能直接称为 release。
- 不在 arm64 runner 上声称已运行 x86_64 测试；需要原生 Intel runner 或明确验证 Rosetta 环境。
- 不使用 `lipo` 合并 arm64/x86_64 生成 universal `.app`，除非产品范围正式改变，并且 helper、Node、addon、签名和 DMG 都有双架构策略。
- 不在一个 `.app` 中混入另一架构的运行时或原生模块。

## 10. Manager 自更新

Manager 自更新不引入第三方 Swift 依赖，当前实现支持两种发布源：

- GitHub Releases：读取最新 release、ZIP 资产与 SHA-256 校验值；
- JSON feed：由发布流程生成版本、URL、SHA-256、大小与说明。

必须满足：

- 更新单元只有 `DSHManager.app`，不得修改 `$DSH_HOME`、`$DSH_AGENTS_HOME`、runtime/data generation、Profile、Session、附件或凭据。
- 更新 ZIP 应来自已签名且按 production 模式公证/staple 的 app。
- 下载后校验大小与 SHA-256，解压后验证 bundle identity 和可执行文件。
- 替换前将当前 app 移到独立备份目录；替换失败恢复旧 app。
- 更新事务使用独立版本、目录和状态，不复用 DSH UpdatePhase。
- 版本化资产不可变；feed 回滚只阻止后续升级，不自动降级。
- 不得读取 npm dist-tag 作为 Manager 更新来源，也不得把 Manager 渠道映射到 npm/Desktop 渠道。
- 未配置更新源时明确显示“未配置”，不伪造检查成功。

## 11. SBOM、SHA-256 与构建 provenance

### 11.1 SwiftPM 依赖证据

CLT 可直接导出依赖图和工程描述：

```sh
mkdir -p "$DIST"
swift package show-dependencies --format json \
    --output-path "$DIST/swiftpm-dependencies.json"
swift package describe --type json > "$DIST/swiftpm-package.json"
cp Package.resolved "$DIST/Package.resolved"
shasum -a 256 Package.swift Package.resolved \
    > "$DIST/swiftpm-inputs.sha256"
```

这些是 SBOM 输入，不等于完整 SBOM。production release 必须再生成 CycloneDX JSON 或 SPDX 文档，生成器版本/摘要必须在 CI 中固定并记录。

### 11.2 SBOM 范围

Manager SBOM 至少包含：

- Manager 自身版本、commit、bundle ID、架构和构建时间。
- 所有直接和传递 SwiftPM 依赖、解析版本、来源、许可证和可用哈希。
- 实际参与构建的 Swift、SDK、SwiftPM、脚本工具和生成器版本。
- `DSHNodeHelper` 必须列入 Manager SBOM；Node 和 DSH 运行时按各自安装 lockfile/receipt 单独记录，不冒充 app 内组件。
- 不能把用户运行时才安装的 DSH npm 树冒充为 Manager app 的 SBOM；DSH 运行时使用其安装 lockfile 和 per-release 依赖清单单独记录。

本机若没有经批准的 SBOM 生成器，只能产出依赖图和哈希，必须在元数据中标记 `sbomStatus=incomplete`，并阻止进入 production。

### 11.3 SHA-256

所有公开资产在最终签名/公证后计算 SHA-256，清单使用相对文件名：

```sh
(
    cd "$DIST"
    shasum -a 256 \
        "DSH-Manager-${MARKETING_VERSION}-${BUILD_NUMBER}-arm64.dmg" \
        "DSH-Manager-${MARKETING_VERSION}-${BUILD_NUMBER}-arm64.zip" \
        SBOM.cdx.json \
        provenance.json \
        release-manifest.json \
        > SHA256SUMS
    shasum -a 256 -c SHA256SUMS
)
```

规则：

- `SHA256SUMS` 不覆盖自身；最终上传前重新计算并复核。
- 候选包哈希与最终包哈希分别记录；重新签名后不得沿用候选哈希。
- 更新 feed 的 enclosure 长度和 SHA-256 必须与最终 ZIP 一致。
- 任何资产在计算哈希后被修改，都必须重新验签、重新公证（如适用）、重新生成清单。

### 11.4 Provenance

provenance 至少记录：

- 源码 commit/tag、工作树是否干净、workflow、run ID、run attempt。
- 构建命令、runner 架构、部署目标、Swift/SDK/SwiftPM 版本。
- `Package.resolved` 哈希、SwiftPM 依赖图哈希、SBOM 哈希。
- 签名模式、Developer ID identity/Team ID（production）、Hardened Runtime、entitlements 文件哈希。
- app 与 DMG 的 notary submission ID、accepted 状态和 staple 验证结果。
- 最终 DMG、ZIP、SBOM、release manifest 的 SHA-256；appcast 仅在后续自更新能力启用时加入。
- 不得包含证书私钥、API key、Sparkle 私钥、token、Cookie 或凭据文件内容。

GitHub Actions 应对最终 DMG、ZIP、SBOM 和 release manifest 生成 artifact attestation，并把 attestation 与 provenance 关联。

## 12. Release 资产

公开 production 资产：

```text
DSH-Manager-<version>-<build>-arm64.dmg
DSH-Manager-<version>-<build>-arm64.zip
SHA256SUMS
SBOM.cdx.json
provenance.json
release-manifest.json
```

更新宿主另外发布：

```text
updates/<channel>/appcast.xml
updates/<channel>/DSH-Manager-<version>-<build>-arm64.zip
updates/<channel>/SHA256SUMS
updates/<channel>/release-manifest.json
```

候选/PR 资产可以包含 `.app`、测试 DMG/ZIP、测试报告和依赖图，但必须标记 `pr`/`candidate`，不得进入正式下载目录。公开 Release 不上传未签名调试包、未公证 production 包、密钥、证书、临时 keychain 或包含用户数据的诊断文件。

## 13. Secrets 与 CI 安全

### 13.1 Secret 清单

| 名称 | 用途 | 可用作业 |
|---|---|---|
| `APPLE_DEVELOPER_ID_CERTIFICATE_P12_BASE64` | 导入 Developer ID Application 证书 | 仅 production 发布 |
| `APPLE_DEVELOPER_ID_CERTIFICATE_PASSWORD` | 解密 P12 | 仅 production 发布 |
| `APPLE_KEYCHAIN_PASSWORD` | 临时 keychain | 仅 production 发布 |
| `APPLE_NOTARY_API_KEY_P8_BASE64` 或临时 keychain profile | App Store Connect API 公证 | 仅 production 发布 |
| `APPLE_NOTARY_API_ISSUER`、`APPLE_NOTARY_API_KEY_ID` | notarytool 参数 | 仅 production 发布 |
| `SPARKLE_PRIVATE_KEY` 或私钥文件 secret | appcast EdDSA 签名 | 仅 production 发布 |
| 对象存储短期凭据 | 上传更新资产 | 优先 OIDC，仅 production 发布 |

`UPDATE_BASE_URL`、bundle ID、runner label、部署目标等非秘密配置使用 repository/environment variables。`GITHUB_TOKEN` 使用 Actions 自动提供的 token，不另存为 secret。Manager 自身构建发行不需要 npm token；DSH npm 凭据不属于发布工作流。

### 13.2 处理规则

- PR 和候选构建不接收上述 secret；不可信 fork 永远不能在 self-hosted runner 上运行。
- production environment 启用 required reviewers、分支/tag 限制和部署保护规则。
- 签名证书、P12、notary API key（以及后续 Sparkle 私钥）解码到临时文件，权限 `0600`；trap 在创建任何秘密前安装，脚本退出时删除。
- 临时 keychain 只导入本次所需身份；作业结束删除，不缓存、不上传、不写入 artifact。
- 禁止 `set -x`、`printenv`、`echo $SECRET` 和把 secret 放进命令行日志；使用 masked env，并限制可执行文件生命周期。
- 优先用 OIDC 换取对象存储短期凭据；无法使用 OIDC 时，secret 仍只能存在受保护环境。
- 所有 action 固定完整 commit SHA，checkout 使用 `persist-credentials: false`。
- 发布作业失败时保留脱敏日志、候选包标识和 notary submission ID，不保留私钥材料。
- 不在 Manager 日志、诊断包、release notes 或 SBOM 中写入 token、Cookie、API key、证书私钥或用户凭据。

临时 keychain 必须通过 `Tools/ci-keychain`（Swift/Security.framework 工具）读取 file descriptor 或受保护 stdin 中的密码，调用 `SecKeychainCreate`/`SecKeychainItemImport`；不得把密码放进 `security` 命令行参数。Shell 只传路径和非秘密参数：

```sh
set -euo pipefail
KEYCHAIN_PATH="$RUNNER_TEMP/dsh-manager-signing.keychain-db"
CERTIFICATE_P12_PATH="$RUNNER_TEMP/developer-id.p12"
NOTARY_API_KEY_PATH="$RUNNER_TEMP/notary-api-key.p8"

cleanup() {
    Tools/ci-keychain restore-search-list || true
    Tools/ci-keychain delete --path "$KEYCHAIN_PATH" || true
    rm -f "$CERTIFICATE_P12_PATH" "$NOTARY_API_KEY_PATH"
}
# trap 必须在创建任何秘密文件或 keychain 之前安装。
trap cleanup EXIT HUP INT TERM

printf '%s' "$APPLE_DEVELOPER_ID_CERTIFICATE_P12_BASE64" | base64 --decode > "$CERTIFICATE_P12_PATH"
chmod 600 "$CERTIFICATE_P12_PATH"
Tools/ci-keychain create --path "$KEYCHAIN_PATH" --password-fd 3 \
    3<<< "$APPLE_KEYCHAIN_PASSWORD"
Tools/ci-keychain import --path "$KEYCHAIN_PATH" --pkcs12 "$CERTIFICATE_P12_PATH" \
    --password-fd 3 --trust-codesign 3<<< "$APPLE_DEVELOPER_ID_CERTIFICATE_PASSWORD"
Tools/ci-keychain use-for-signing --path "$KEYCHAIN_PATH"
security find-identity -v -p codesigning "$KEYCHAIN_PATH"
```

当前 production workflow 使用固定 commit 的 `apple-actions/import-codesign-certs` 导入临时身份；若改为自建 `ci-keychain`，必须实现原 search list 保存/恢复、空列表处理、导入失败清理、密码文件描述符关闭和秘密值零日志。Manager 自更新当前不使用 Sparkle 私钥。

## 14. 发布门禁清单

### 14.1 所有包

- 源码 commit/tag 与元数据一致；production 要求干净工作树。
- `Package.resolved` 已提交且 `swift package resolve` 后无变化。
- SwiftPM 单元/集成测试通过；Xcode-only UI 测试单独标记，不冒充本机通过。
- release arm64 构建成功，`DSHManager`、`DSHNodeHelper` 及所有嵌套 Mach-O 均为 arm64；`dsh-smoke` 独立构建且不进入 app。
- `Info.plist` 通过 `plutil -lint`，版本/build/bundle ID/部署目标/`LSUIElement` 回读正确。
- `PrivacyInfo.xcprivacy`、主 app/helper entitlements、resource bundle、图标、RuntimeManifest schema 与 `bundle-manifest.json` 齐全且通过组装校验。
- `.icns` 存在且 Finder 显示正常。
- `codesign --verify --strict` 通过；production 使用 Developer ID + Hardened Runtime。
- 动态 DSH 安装的 native signature inventory、脚本前后 diff 和干净账户原生 smoke 通过。
- ZIP 根目录正确，DMG 可挂载，`hdiutil verify` 通过。
- `SHA256SUMS` 生成并复核；所有公开资产均在哈希计算后未被修改。
- SBOM 完整；production 不接受 `sbomStatus=incomplete`。
- 构建元数据、provenance 和 release manifest 不含 secret。

### 14.2 Production 额外门禁

- GitHub production environment 人工审批通过。
- 候选源 artifact 的 attestation、commit、run ID、attempt 和确定性文件清单 hash 复核通过；重新签名后的最终 ZIP/DMG 单独计算 hash 并生成最终 attestation，不要求二者字节 hash 相等。
- Developer ID identity/Team ID 与发布配置一致。
- app 与 DMG 均 notary accepted，且 `stapler validate` 通过。
- `spctl --assess --type execute -vv` 通过。
- MVP 不发布 appcast；README 的显式 app 替换步骤在干净环境验证，且不修改 DSH 数据。

- 在干净 macOS 用户或干净虚拟机中完成首次下载、Gatekeeper、拖拽安装、启动和 DSH 安装/更新 smoke。
- 发布说明明确签名/公证状态；ad-hoc 包不得进入 production。

### 14.3 明确禁止的声明

- 没有 Developer ID 证书时，不得写“已签名发布”，只能写“ad-hoc signed”。
- 没有 notary accepted 和 staple 验证时，不得写“已公证”或“Gatekeeper 无忧”。
- 只做交叉编译时，不得写“x86_64 已验证”。
- 只导出 SwiftPM 依赖图时，不得写“SBOM 已完成”。
- 只在本机启动时，不得写“已完成真实签名/公证环境验收”。

## 15. 实施顺序

1. **P0：本机可运行包**：实现完整 SwiftPM target 图、`DSHManager`/`DSHNodeHelper`/`dsh-smoke`、统一打包脚本、手工 `.app`/plist/icns/PrivacyInfo/entitlements/bundle manifest、arm64 release、ad-hoc 验签、ZIP/DMG、SHA-256 和启动 smoke。
2. **P0：可重复构建**：提交 `Package.resolved`，记录工具链和构建元数据，增加 lockfile、plist、PrivacyInfo、entitlements、helper、架构、图标和哈希门禁。
3. **P1：CI**：实现 PR 与主分支候选工作流，fork PR 仅 hosted runner，跨 run artifact 声明 `actions: read`，Apple Silicon 架构断言、artifact attestation、SBOM 生成和候选源清单验证。
4. **P1：production 签名**：在受保护环境实现 `Tools/ci-keychain`，接入 Developer ID、Hardened Runtime、notarytool、stapler 和审批发布。
5. **P1：正式分发**：生成 DMG/ZIP、SBOM、provenance、最终 SHA-256、release manifest，完成干净 macOS Gatekeeper 验收。
6. **P2：自更新增强**：当前已实现 GitHub Releases/JSON feed + SHA-256；Sparkle 2 或 EdDSA appcast 作为可选增强。

## 16. 参考

- Apple：Notarizing macOS software before distribution
  <https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution>
- Apple：Hardened Runtime
  <https://developer.apple.com/documentation/security/hardened-runtime>
- Apple：Code signing
  <https://developer.apple.com/documentation/security/code-signing>
- Swift Package Manager
  <https://www.swift.org/documentation/package-manager/>
- GitHub：GitHub-hosted runners
  <https://docs.github.com/en/actions/reference/runners/github-hosted-runners>
- GitHub：Security hardening for GitHub Actions
  <https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions>
- GitHub：OIDC in GitHub Actions
  <https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/security-hardening-with-openid-connect>
- Sparkle documentation
  <https://sparkle-project.org/documentation/>
- Sparkle appcast
  <https://sparkle-project.org/documentation/appcast/>
- CycloneDX
  <https://cyclonedx.org/>
