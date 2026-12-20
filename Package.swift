// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OrcaGate",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GateCore", targets: ["GateCore"]),
        .executable(name: "OrcaGate", targets: ["OrcaGate"]),
    ],
    targets: [
        .target(name: "GateCore"),
        .executableTarget(name: "OrcaGate", dependencies: ["GateCore"]),
        .testTarget(
            name: "GateCoreTests",
            dependencies: ["GateCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
