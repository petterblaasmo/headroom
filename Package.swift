// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Headroom",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "headroom", targets: ["headroom"]),
    ],
    targets: [
        .target(name: "HeadroomCore"),
        // The CLI links only Foundation so hooks and MCP calls start fast.
        .executableTarget(name: "headroom", dependencies: ["HeadroomCore"], path: "Sources/headroom-cli"),
        .testTarget(name: "HeadroomCoreTests", dependencies: ["HeadroomCore"]),
    ]
)
