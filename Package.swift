// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "yeelight-cli",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "YeelightCore", targets: ["YeelightCore"]),
        .executable(name: "yeelight", targets: ["yeelight"]),
        .executable(name: "YeelightBar", targets: ["YeelightBar"])
    ],
    targets: [
        .target(
            name: "YeelightCore",
            path: "Sources/YeelightCore"
        ),
        .executableTarget(
            name: "yeelight",
            dependencies: ["YeelightCore"],
            path: "Sources/yeelight"
        ),
        .executableTarget(
            name: "YeelightBar",
            dependencies: ["YeelightCore"],
            path: "Sources/YeelightBar"
        ),
        .testTarget(
            name: "YeelightCoreTests",
            dependencies: ["YeelightCore"],
            path: "Tests/YeelightCoreTests"
        )
    ]
)
