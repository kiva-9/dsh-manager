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
        .executable(name: "dsh-smoke", targets: ["dsh-smoke"]),
        .executable(name: "ui-snapshot", targets: ["ui-snapshot"]),
    ],
    targets: [
        .systemLibrary(name: "CArchive"),
        .target(name: "DSHManagerCore"),
        .target(name: "DSHManagerStorage", dependencies: ["DSHManagerCore"]),
        .target(name: "DSHManagerRuntime", dependencies: ["DSHManagerCore", "DSHManagerStorage", "CArchive"], linkerSettings: [.linkedLibrary("archive")]),
        .target(name: "DSHManagerPlatform", dependencies: ["DSHManagerCore", "CArchive"]),
        .target(name: "DSHManagerUI", dependencies: ["DSHManagerCore"]),
        .executableTarget(name: "DSHManagerApp", dependencies: ["DSHManagerCore", "DSHManagerStorage", "DSHManagerRuntime", "DSHManagerPlatform", "DSHManagerUI"], linkerSettings: [.linkedLibrary("archive")]),
        .executableTarget(name: "DSHNodeHelper", dependencies: ["DSHManagerCore", "DSHManagerStorage"]),
        .executableTarget(name: "dsh-smoke", dependencies: ["DSHManagerCore", "DSHManagerStorage", "DSHManagerRuntime", "DSHManagerPlatform"], linkerSettings: [.linkedLibrary("archive")]),
        .executableTarget(name: "ui-snapshot", dependencies: ["DSHManagerUI", "DSHManagerCore"], path: "Tools/ui-snapshot"),
        .testTarget(name: "DSHManagerCoreTests", dependencies: ["DSHManagerCore"]),
        .testTarget(name: "DSHManagerStorageTests", dependencies: ["DSHManagerStorage", "DSHManagerCore"]),
        .testTarget(name: "DSHManagerRuntimeTests", dependencies: ["DSHManagerRuntime", "DSHManagerCore", "DSHManagerStorage"], linkerSettings: [.linkedLibrary("archive")]),
        .testTarget(name: "DSHManagerAppTests", dependencies: ["DSHManagerApp", "DSHManagerCore", "DSHManagerStorage", "DSHManagerRuntime", "DSHManagerPlatform", "DSHManagerUI"]),
    ],
    swiftLanguageModes: [.v6]
)
