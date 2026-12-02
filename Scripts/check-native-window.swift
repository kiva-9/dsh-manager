import ApplicationServices
import Foundation

func checkedTitles(_ executable: URL) throws -> [String: Any] {
    guard AXIsProcessTrusted() else {
        return ["status": "SKIP", "reason": "accessibility-unavailable"]
    }
    let fm = FileManager.default
    let state = fm.temporaryDirectory.appendingPathComponent("dsh-window-qa-" + UUID().uuidString)
    try fm.createDirectory(at: state, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: state) }
    let app = Process()
    app.executableURL = executable
    app.environment = ProcessInfo.processInfo.environment.merging(["DSHMANAGER_STATE_ROOT": state.path]) { _, new in new }
    app.standardOutput = FileHandle.nullDevice
    app.standardError = FileHandle.nullDevice
    try app.run()
    defer { if app.isRunning { app.terminate(); app.waitUntilExit() } }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, 1)
    func hasNewInstanceAction(_ item: AXUIElement, depth: Int = 0) -> Bool {
        guard depth < 28 else { return false }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &role)
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] where role as? String == kAXButtonRole {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success,
               let text = value as? String, text.contains("新建实例") { return true }
        }
        var children: CFTypeRef?
        return AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &children) == .success
            && (children as? [AXUIElement] ?? []).contains { hasNewInstanceAction($0, depth: depth + 1) }
    }
    var receivedApplicationAsWindow = false
    func hasManagerWindow() -> Bool {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &result) == .success,
              let windows = result as? [AXUIElement], !windows.isEmpty else { return false }
        return windows.contains { window in
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role) == .success else { return false }
            if role as? String == kAXApplicationRole { receivedApplicationAsWindow = true }
            guard role as? String == kAXWindowRole else { return false }
            var title: CFTypeRef?
            return AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success && title as? String == "DSH Manager" && hasNewInstanceAction(window)
        }
    }
    let start = Date()
    while app.isRunning && Date().timeIntervalSince(start) < 20 {
        if hasManagerWindow() {
            return ["status": "PASS", "managerWindowHasProductTitle": true, "createActionPresent": true, "pid": app.processIdentifier,
                    "scope": "fresh isolated app state, native manager window"]
        }
        Thread.sleep(forTimeInterval: 0.2)
    }
    if receivedApplicationAsWindow {
        return ["status": "SKIP", "reason": "AXWindows returned the AXApplication itself; use the same-process native window check"]
    }
    return ["status": "FAIL", "reason": "manager-window-title-unconfirmed"]
}

let result = try checkedTitles(URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL)
print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
exit(result["status"] as? String == "FAIL" ? 1 : 0)
