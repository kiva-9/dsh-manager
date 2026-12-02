import AppKit
import DSHManagerApp
import Vision

/// Launch the shipping SwiftUI scene and inspect only windows belonging to this process.
@main
private struct WindowCheck {
    @MainActor static func main() {
        guard let state = ProcessInfo.processInfo.environment["DSHMANAGER_STATE_ROOT"],
              !FileManager.default.fileExists(atPath: state) else { exit(2) }
        let started = Date()
        var requestedSheet = false
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if Date().timeIntervalSince(started) > 75 { finish(false, stage: requestedSheet ? "create-sheet" : "manager-window") }
                guard let window = NSApp.windows.first(where: {
                    $0.isVisible && $0.title == "DSH Manager" && $0.identifier?.rawValue.hasPrefix("manager-") == true
                }) else { return }
                if !requestedSheet {
                    guard recognizedText(in: window).contains(where: { $0.contains("新建实例") }),
                          let (menu, index) = findCreateItem(NSApp.mainMenu) else { return }
                    requestedSheet = true
                    menu.performActionForItem(at: index)
                    return
                }
                guard let sheet = window.attachedSheet,
                      recognizedText(in: sheet).contains(where: { $0.contains("新建隔离实例") }) else { return }
                finish(true, stage: "visible-manager-and-create-sheet")
            }
        }
        DSHManagerApp.main()
    }

    @MainActor static func findCreateItem(_ menu: NSMenu?) -> (NSMenu, Int)? {
        guard let menu else { return nil }
        for (index, item) in menu.items.enumerated() {
            if item.title == "新建实例" && item.isEnabled { return (menu, index) }
            if let found = findCreateItem(item.submenu) { return found }
        }
        return nil
    }

    @MainActor static func recognizedText(in window: NSWindow) -> [String] {
        guard let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return [] }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let pixels = image.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        guard (try? VNImageRequestHandler(cgImage: pixels).perform([request])) != nil else { return [] }
        return request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
    }

    static func finish(_ passed: Bool, stage: String) -> Never {
        let result: [String: Any] = ["status": passed ? "PASS" : "FAIL", "stage": stage,
                                     "scope": "own shipping SwiftUI scene and menu, fresh local state"]
        let json = try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
        exit(passed ? 0 : 1)
    }
}
