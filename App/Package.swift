// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LANMeowApp",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "LANMeow", targets: ["LANMeow"]),
    ],
    dependencies: [
        .package(path: "../Core"),
    ],
    targets: [
        .executableTarget(
            name: "LANMeow",
            dependencies: [.product(name: "ProxyBeamCore", package: "Core")],
            path: "Sources/ProxyBeam"
        ),
        .testTarget(name: "LANMeowTests", dependencies: ["LANMeow", .product(name: "ProxyBeamCore", package: "Core")]),
    ]
)
