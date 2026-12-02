import AppKit
import DSHManagerCore
import DSHManagerUI
import SwiftUI

@MainActor
@main
struct UISnapshotTool {
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let instance = uiTestInstance()
        let projection = uiTestProjection(instance.id)
        let environment = UIFakeEnvironment(instances: [instance], projections: [projection])
        let model = AppViewModel(services: environment.services)
        await model.load()
        model.instanceList.select(instance.id)
        await model.instanceDetail.load(instanceID: instance.id)

        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "artifacts/acceptance/visual", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for route in ManagerRoute.allCases {
            await model.select(route)
            for scheme in [ColorScheme.light, .dark] {
                let appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                app.appearance = appearance
                let view = ManagerRootView(model: model)
                    .frame(width: 1280, height: 800)
                    .environment(\.colorScheme, scheme)
                    .preferredColorScheme(scheme)
                let hosting = NSHostingView(rootView: view)
                hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
                hosting.appearance = appearance
                let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = appearance
                window.contentView = hosting
                window.orderBack(nil)
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                let url = output.appendingPathComponent("\(route.rawValue)-\(scheme == .light ? "light" : "dark").png")
                try data.write(to: url, options: .atomic)
                print(url.path)
                window.orderOut(nil)
            }
        }
    }
}
