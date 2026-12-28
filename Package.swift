// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "yeelight-native",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "YeelightCore", targets: ["YeelightCore"]),
        .executable(name: "yeelight", targets: ["yeelight"]),
        .executable(name: "YeelightNative", targets: ["YeelightNative"])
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
            name: "YeelightNative",
            dependencies: ["YeelightCore"],
            path: "Sources/YeelightNative"
        ),
        .testTarget(
            name: "YeelightCoreTests",
            dependencies: ["YeelightCore"],
            path: "Tests/YeelightCoreTests"
        )
    ]
)
