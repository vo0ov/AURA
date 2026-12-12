// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AURA",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "AURA", targets: ["AURA"])],
    targets: [
        .executableTarget(
            name: "AURA",
            path: "Sources/Aura",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio")
            ]
        )
    ]
)
