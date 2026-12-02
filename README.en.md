# DSH Manager

[中文](README.md) · [Acceptance results](docs/ACCEPTANCE.md)

Run DeepSeek Harness Web from the macOS menu bar. Install from an official npm channel, then choose **Open DSH** to continue in your default browser. Program updates and rollbacks use the same conversations, settings, plug-ins and credentials. This community-maintained project is licensed under MIT.

![Menu bar showing a running service and the Open DSH action, with sample data](docs/images/menu-dark.png)

## Getting started

1. Drag **DSHManager.app** from the disk image into Applications and open it on an Apple Silicon Mac running macOS 14 or later. First-time installation needs access to the npm registry and nodejs.org.
2. Click the menu bar icon. The initial channel is **alpha**. Choose another official tag from the list if desired, then install DSH. Manager reads the package's Node requirements, provisions a compatible runtime and starts the service.
3. Choose **Open DSH**. The official Web interface handles authentication in the default browser. Closing the browser or a Manager window leaves DSH running. Manager verifies and reconnects to the background process when reopened.
4. In Settings, enable launching Manager at login and starting DSH when Manager opens. macOS may request approval in Login Items. An explicit stop is remembered for the current boot.

## Updating and rolling back

Manager periodically checks the chosen channel and prepares updates in the background. Save your work in the browser before confirming a stop, restart or update. DSH does not expose a reliable task-activity signal. Once writes have stopped, Manager backs up both data directories, switches the program and verifies that the new process serves its authenticated Web interface.

Version History retains the current program and three historical versions by default. You can change the count in Settings. Switching to an earlier program keeps work written after the upgrade. Data compatibility with an older program may be unknown. To recover earlier contents, choose a backup by date and program version under **Settings → Data backups**, then confirm the replacement. Manager also takes a snapshot of the current contents before the restore. Recovery needs access to the corresponding encryption key in the local macOS Keychain. After a new backup passes full verification, Manager retains the three most recent valid backups for this environment, plus any checkpoint still needed for recovery. An explicit restore finishes before its source can be retired.

## Existing 1.x installations

Manager examines the old managed directories on first launch. It copies an unambiguous data source, preserves its internal profile and reuses a verified installation where possible. If several sources could be in use, choose one using its name, path and last-use date. All original data directories and other candidates are preserved. Save work, stop the old service and quit the 1.x Manager before opening 2.0. Original 1.x backups remain with the old installation.

The default state root is `~/Library/Application Support/com.dshmanager.app/State`. The fixed data paths beneath it are `environment/dsh-home` and `environment/agents-home`. The official Desktop app uses its own storage. Manager app updates are checked separately in Settings via GitHub Releases or a configured feed. Stop DSH before replacing the Manager app bundle.

## Building

Use Swift 6.2 or later on macOS.

```sh
sh Scripts/run-tests.sh
sh Scripts/assemble-app.sh
sh Scripts/package-release.sh
sh Scripts/verify-candidate.sh build/dist
```

Outputs include `build/DSHManager.app` and `build/dist/DSHManager-2.0.0-arm64.dmg`. Local builds use ad-hoc signing by default. Public distribution through the release workflow requires Developer ID and Apple notarization credentials. See the [build and verification guide](docs/BUILD-RELEASE.md).
