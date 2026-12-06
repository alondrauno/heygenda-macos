// swift-tools-version:6.0
// HeyGendaKit: the shared core (models, rules, storage, sync, cloud) and shared SwiftUI of the Apple clients.
// Canonical copy: heygenda-macos/HeyGendaKit. Mirrored unchanged into heygenda-ios/HeyGendaKit (scripts/sync-kit.sh).
import PackageDescription

let package = Package(
    name: "HeyGendaKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeyGendaKit", targets: ["HeyGendaKit"]),
        .library(name: "HeyGendaUI", targets: ["HeyGendaUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.5.0"),
    ],
    targets: [
        .target(
            name: "HeyGendaKit",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "HeyGendaUI",
            dependencies: ["HeyGendaKit"],
            resources: [.copy("Resources/notes-editor"), .copy("Resources/Images")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The app model of the shared UI (optional modules: lifecycle, saving before Notes is turned off, start failures).
        .testTarget(
            name: "HeyGendaAppModelTests",
            dependencies: ["HeyGendaKit", "HeyGendaUI"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "HeyGendaKitTests",
            dependencies: ["HeyGendaKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
