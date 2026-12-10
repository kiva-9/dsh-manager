# DSH Manager

[简体中文](README.md) · [Build and release](docs/BUILD-RELEASE.md) · [Validation](docs/ACCEPTANCE.md)

DSH Manager is a community-maintained desktop launcher for the official DeepSeek Harness Web (`dsh web`). It installs, starts, stops, updates, and rolls back DSH. The official Web UI opens in your default browser; the manager is not an official DeepSeek app and does not replace the Web UI.

![DSH Manager on Windows](docs/images/windows-main.png)

## Getting started

Find available builds under [GitHub Releases](https://github.com/kiva-9/dsh-manager/releases). Install a version of **Node.js and npm** that satisfies the selected DSH package's requirements.

- **Windows 11 x64**: Extract the ZIP and run `DSHManager.exe`. Microsoft Edge WebView2 Runtime is required.
- **macOS 14+ on Apple Silicon**: Extract the ZIP and move `DSH Manager.app` to Applications. Check the release notes for signing and notarization details before using a candidate build.

Open the main window to install DSH and select the `latest`, `alpha`, or `next` npm channel. Closing the main window only hides it. Left-click the tray or menu-bar icon for a compact window with status, launch, restart, stop, and update controls. On macOS the app runs as a menu-bar app with no Dock icon by default; its main window is a non-activating panel that does not participate in Stage Manager layout. Reopen the main window from the menu-bar icon.

The service listens on **`http://127.0.0.1:43827/`**. After a restart, refresh the original signed-in browser tab when the service is ready. If the port is unavailable, the manager leaves the existing listener alone and does not select a different port.

## Version changes and data

The manager prepares and verifies the exact target package before stopping its own Web process. It retains one previously running version by default. You can set the rollback history limit to 1–10 in the main window. A rollback switches the program version and continues using your current DSH data.

The managed Web instance uses the official Web profile and data paths. Official DSH Desktop keeps its own profile. The manager installs the selected version under the user's standard program directory and publishes it as the `dsh` command; it only replaces a launcher-owned or legacy Manager link and never overwrites another program's `dsh`. If you used a previous manager with an isolated data directory, exit it before starting this one. Existing legacy data is left in place and is not migrated automatically.

The main window has a separate **launcher updates** section for signed Manager updates from GitHub Releases. Builds without an embedded update public key require a one-time manual upgrade. This does not change the selected DSH npm version.

The Go implementation and developer instructions are in [launcher/](launcher/README.md).

[MIT](LICENSE)
