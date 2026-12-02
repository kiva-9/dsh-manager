# DSH Manager

[简体中文](README.md) · [Acceptance results](docs/ACCEPTANCE.md) · [Engineering audit](docs/ENGINEERING-AUDIT.md)

Use the macOS menu bar to install and run multiple local DeepSeek Harness Web instances on Apple Silicon. Each instance has its own profile, data directories and port. **Open Web** opens the current instance in your default browser.

This independent community project uses the official `@deepseek-ai/dsh` npm package. The Manager source is available under the [MIT license](LICENSE).

## Requirements

- macOS 14 or later on Apple Silicon
- Swift 6.2 / Command Line Tools or full Xcode
- Network access to npm Registry and nodejs.org on first install

Full Xcode is **not** required to build the app. The local CLT gate uses `swift build` plus `dsh-smoke selftest`; XCTest runs in CI or on a machine with full Xcode.

## Build and open the app

```sh
git clone https://github.com/kiva-9/dsh-manager.git
cd dsh-manager
sh Scripts/assemble-app.sh
open build/DSHManager.app

# To build and verify the DMG and ZIP
sh Scripts/package-release.sh
sh Scripts/verify-candidate.sh build/dist
```

Outputs:

- `build/DSHManager.app`
- `build/dist/DSHManager-1.0.0-arm64.dmg`
- `build/dist/DSHManager-1.0.0-arm64.zip`
- `build/dist/SHA256SUMS`
- `build/dist/sbom.cdx.json`
- `build/dist/provenance.json`

The default local package is ad-hoc signed. It is runnable on the build machine but is **not notarized**. Production signing and notarization are described below.

## Use

1. Open **DSH Manager**. You can reopen the management window from the menu bar with **打开管理窗口**.
2. Select **新建实例** (New Instance). Enter an instance name and a unique profile name. Manager creates separate `DSH_HOME` and `DSH_AGENTS_HOME` directories. DSH reserves the `desktop` profile for its own client.
3. Select a registry channel, click **重新解析精确版本** (Resolve Exact Version), and review the exact DSH version, Node requirements, and integrity hash. Resolve again whenever you change the channel.
4. Click **解析并安装实例** (Install Instance). If the installation requires npm lifecycle scripts, review the package names, commands and hashes before allowing them to run. These scripts and native extensions execute with your macOS account’s permissions.
5. Open the instance’s menu in the menu bar and choose **启动** (Start). Manager marks it ready when the current launch emits its ready URL and the authentication probe returns an HTTP 303 redirect with a cookie.
6. Choose **打开 Web** (Open Web) to enter DSH in your default browser.

To update a DSH instance, open **版本** (Versions), select the instance and prepare an exact release. Background preparation stops at `READY`. Save any work before confirming activation. Manager cannot query active DSH tasks. Activation stops the instance and switches to a new copy of its data. An explicit rollback restores the previous runtime and data together. The newer data remains available in its own generation. If recovery is required, keep the instance directory, backup and diagnostics.

In **维护 → 备份与恢复** (Maintenance → Backup and Restore), choose a stopped instance to create an encrypted backup. To restore, select its backup, check the version and scope, confirm the target has stopped, and approve the switch. Manager starts the restored data in a new generation and checks the running Web service. The previous data generation remains available.

## Core capabilities

- Dynamic npm Registry channels: Alpha, Next, Latest, and exact historical versions
- Isolated Node.js runtimes; no system Node or global npm dependency
- Multiple DSH versions and instances with independent homes, profiles, ports, and launch policy
- Precise process-group control, identity revalidation, graceful stop, detach/adopt, health checks, uptime, CPU, and memory
- Transactional updates: side-by-side install, backup, new data generation, smoke test, atomic activation switch, health observation, and rollback
- Encrypted backups, generation history, safe cleanup, and explicit restore
- Redacted real-time logs, search, filters, diagnostic export, and secret scanning
- Menu bar quick actions plus a full native management window
- Manager self-update from GitHub Releases or a JSON feed, separate from DSH runtime updates

## Manager self-update

To update the Manager app, open **设置** (Settings) and check for Manager updates. The default source is this project's GitHub Releases. Source commits alone do not supply an installable update. Fork maintainers can configure a repository or HTTPS feed at build time.

```sh
DSH_MANAGER_GITHUB_REPOSITORY=owner/repo sh Scripts/assemble-app.sh
# or
DSH_MANAGER_UPDATE_FEED_URL=https://example.com/dsh-manager-feed.json DSH_MANAGER_GITHUB_REPOSITORY= sh Scripts/assemble-app.sh
```

The GitHub release must include one ZIP asset ending in `arm64.zip` and either its GitHub SHA-256 asset digest or a checksum file naming the ZIP. A custom feed uses the following format.

```json
{
  "version": "1.1.0",
  "build": "2",
  "url": "https://example.com/DSHManager-1.1.0-arm64.zip",
  "sha256": "<64 hex characters>",
  "sizeBytes": 12345678,
  "notes": "Release notes",
  "publishedAt": "2026-01-01T00:00:00Z"
}
```

Manager verifies the ZIP’s SHA-256 and its size when supplied, checks the app identity, version and signature, and backs up the installed app before an atomic replacement. The settings window offers to install and relaunch the new version. DSH installations, profiles and credentials are stored separately.

## State and data

Default Manager state root:

```text
~/Library/Application Support/com.dshmanager.app/State
```

Override for development:

```sh
DSHMANAGER_STATE_ROOT="$PWD/.local-state" build/DSHManager.app/Contents/MacOS/DSHManager
```

Instance data lives under Manager's versioned data-generation root. Manager does not write to the official Desktop `userData` or reserved `desktop` profile.

## Tests and acceptance

```sh
sh Scripts/run-tests.sh
.build/release/dsh-smoke selftest
.build/release/dsh-smoke self-update
.build/release/dsh-smoke registry --list
.build/release/dsh-smoke install --channel alpha --approve-scripts
.build/release/dsh-smoke live --root "$PWD/artifacts/acceptance/live-root" --keep-root --open-browser
sh Scripts/render-ui-snapshots.sh
```

`dsh-smoke` writes JSONL evidence. The live run downloads the official packages, executes the reviewed installation scripts and creates isolated instances. Reserve tens of GB for the installation trees and update backups. The `--open-browser` option opens one ready instance in the default browser. Keeping the test root retains transaction and process records for inspection.

After the live run, you can exercise the production backup and restore service using one of the installed generations. Pass a directory under `artifacts/acceptance/live-root/manager/generations/` that contains an `install-receipt.json` and a `prefix/` directory.

```sh
sh Scripts/run-native-restore.sh /path/to/installed/generation
sh Scripts/run-native-restore.sh /path/to/installed/generation --interrupt
```

The check copies the installation into a temporary state root, writes an encrypted backup using the system Keychain, and verifies that the restored and retained data differ as expected in both homes. The second command kills the test Manager immediately after the activation pointer switches. It opens a fresh Manager process and verifies the durable record, both generations and both backups after reconciliation. [Recorded restore evidence](docs/evidence/restore.jsonl)

## Production signing and notarization

```sh
SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" sh Scripts/sign-app.sh
APPLE_ID=you@example.com \
APPLE_APP_SPECIFIC_PASSWORD=... \
APPLE_TEAM_ID=TEAMID \
sh Scripts/notarize-app.sh
```

Do not commit certificates, Apple passwords, npm tokens, DSH tokens, or credentials.

## GitHub Actions

- `.github/workflows/pr.yml`: hosted ARM64 build, CLT gate, app bundle and test DMG
- `.github/workflows/candidate.yml`: protected candidate build with SBOM and provenance
- `.github/workflows/publish.yml`: manual approval, candidate verification, signing, notarization, and release publication

The workflows use ARM64 macOS runners and assert the architecture before building.

## Current boundaries

- Official DSH has no third-party task-query or admission API. Manager therefore treats task state as **unknown** and refuses to silently update a running instance.
- Automatic DSH installation stops at `READY`; activation requires an explicit stop and confirmation.
- Browser authentication and sessions belong to DSH and the default browser. Manager does not embed WebKit or manage browser cookies.
- Local ad-hoc packages are not notarized. Production release requires Developer ID credentials and a protected CI environment.

## Documentation

- Product baseline: [PRODUCT.md](PRODUCT.md)
- Design system: [DESIGN.md](DESIGN.md)
- Official behavior audit: [docs/DSH-AUDIT.md](docs/DSH-AUDIT.md)
- Architecture: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Reliability: [docs/RELIABILITY.md](docs/RELIABILITY.md)
- Build and release: [docs/BUILD-RELEASE.md](docs/BUILD-RELEASE.md)
- Test strategy: [docs/TEST-STRATEGY.md](docs/TEST-STRATEGY.md)
