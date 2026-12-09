// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Homyak",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrathArt", targets: ["BrathArt"]),
        .library(name: "HomyakCore", targets: ["HomyakCore"]),
        .library(name: "BrathProtocol", targets: ["BrathProtocol"]),
        .library(name: "BrathCore", targets: ["BrathCore"]),
        .library(name: "ClipboardModule", targets: ["ClipboardModule"]),
        .library(name: "ScreenshotModule", targets: ["ScreenshotModule"]),
        .executable(name: "Homyak", targets: ["Homyak"]),
        .executable(name: "Brath", targets: ["Brath"]),
        .executable(name: "HomyakChecks", targets: ["HomyakChecks"]),
        .executable(name: "HomyakUpdater", targets: ["HomyakUpdater"])
    ],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .target(name: "BrathArt", linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Metal")]),
        .target(name: "HomyakCore"),
        .target(name: "BrathProtocol"),
        .target(name: "BrathCore", dependencies: ["BrathProtocol"]),
        .target(name: "BrathApp", dependencies: ["BrathCore", "BrathArt", "BrathProtocol"], path: "Sources/Brath", exclude: ["main.swift"]),
        .executableTarget(name: "Brath", dependencies: ["BrathApp"], path: "Sources/Brath", exclude: ["BrathDirector.swift", "NotchWindow.swift", "BrathPresence.swift", "StatusFallback.swift", "HostWatch.swift"], sources: ["main.swift"]),
        .target(name: "HomyakUpdateProtocol"),
        .target(name: "HomyakUpdates", dependencies: ["HomyakCore", "HomyakUpdateProtocol"]),
        .executableTarget(name: "HomyakUpdater", dependencies: ["HomyakUpdateProtocol", .product(name: "Sparkle", package: "Sparkle")], linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .target(name: "ScreenshotModule", dependencies: ["HomyakCore", "BrathProtocol"]),
        .target(name: "LayoutModule", dependencies: ["HomyakCore", "BrathProtocol"]),
        .target(name: "ClipboardModule", dependencies: ["HomyakCore", "BrathProtocol"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "HomyakSettingsUI", dependencies: ["HomyakCore", "ClipboardModule", "ScreenshotModule", "BrathProtocol"], path: "Sources/Homyak", exclude: ["AppDelegate.swift", "FrameRendering.swift", "SettingsFrameRendering.swift", "main.swift"], sources: ["SettingsView.swift", "SettingsHelp.swift", "BrathLauncher.swift", "WhatsNewView.swift"]),
        .executableTarget(name: "Homyak", dependencies: ["HomyakCore", "ClipboardModule", "ScreenshotModule", "LayoutModule", "HomyakSettingsUI", "HomyakUpdates", "BrathProtocol"], exclude: ["SettingsView.swift", "SettingsHelp.swift", "BrathLauncher.swift", "WhatsNewView.swift"]),
        .executableTarget(name: "HomyakChecks", dependencies: ["ClipboardModule", "HomyakCore", "ScreenshotModule", "LayoutModule", "HomyakSettingsUI", "HomyakUpdates", "HomyakUpdateProtocol", "BrathProtocol", "BrathCore", "BrathArt", "BrathApp"])
    ],
    swiftLanguageModes: [.v5]
)
