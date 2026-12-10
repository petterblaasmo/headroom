// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Headroom",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "HeadroomApp", targets: ["HeadroomApp"]),
        .executable(name: "headroom", targets: ["headroom"]),
    ],
    targets: [
        .target(name: "HeadroomCore"),
        .target(name: "HeadroomUI", dependencies: ["HeadroomCore"]),
        .executableTarget(name: "HeadroomApp", dependencies: ["HeadroomCore", "HeadroomUI"]),
        // The CLI links only Foundation so hooks and MCP calls start fast.
        .executableTarget(name: "headroom", dependencies: ["HeadroomCore"], path: "Sources/headroom-cli"),
        .testTarget(name: "HeadroomCoreTests", dependencies: ["HeadroomCore"]),
        .testTarget(name: "HeadroomUITests", dependencies: ["HeadroomUI"]),
    ]
)
