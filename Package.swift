// swift-tools-version: 6.0
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let package = Package(
    name: "Quarry",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "quarry", targets: ["quarry"])],
    targets: [
        .systemLibrary(name: "CQuarry"),
        .target(
            name: "QuarryKit", dependencies: ["CQuarry"],
            linkerSettings: [
                .unsafeFlags(["-L", root.appendingPathComponent("target/release").path]),
                .linkedLibrary("quarry_ffi")
            ]
        ),
        .target(name: "QuarryMetal", dependencies: ["QuarryKit"], resources: [.copy("Shaders.metal")]),
        .executableTarget(name: "quarry", dependencies: ["QuarryKit", "QuarryMetal"]),
        .testTarget(name: "QuarryTests", dependencies: ["QuarryKit", "QuarryMetal"])
    ]
)
