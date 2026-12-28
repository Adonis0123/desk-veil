// swift-tools-version: 6.0
import PackageDescription

// WHY: Command Line Tools ship neither XCTest nor the Testing macro plugin, so tests are a plain executable.
let package = Package(
    name: "DeskVeil",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "DeskVeil", targets: ["DeskVeil"]),
        .executable(name: "desk-veil", targets: ["desk-veil"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMinor(from: "2.10.0")),
    ],
    targets: [
        .target(name: "VeilCore"),
        .target(name: "VeilProtocol", dependencies: ["VeilCore"]),
        .target(name: "VeilHardware", dependencies: ["VeilCore", "VeilProtocol"]),
        .target(name: "VeilMac", dependencies: ["VeilCore", "VeilProtocol", "VeilHardware"]),
        .executableTarget(
            name: "DeskVeil",
            dependencies: [
                "VeilCore", "VeilProtocol", "VeilHardware", "VeilMac",
                .product(name: "Sparkle", package: "Sparkle"),
            ]
        ),
        .executableTarget(name: "desk-veil", dependencies: ["VeilCore", "VeilProtocol", "VeilHardware"]),
        .executableTarget(
            name: "VeilCoreTests",
            dependencies: ["VeilCore", "VeilProtocol"],
            path: "Tests/VeilCoreTests"
        ),
    ]
)
