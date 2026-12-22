// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProxyBeamCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "ProxyBeamCore", targets: ["ProxyBeamCore"]),
        .executable(name: "pbeam-detect", targets: ["pbeam-detect"]),
        .executable(name: "pbeam-serve", targets: ["pbeam-serve"]),
        .executable(name: "pbeam-convert", targets: ["pbeam-convert"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.37.0"),
    ],
    targets: [
        .target(
            name: "ProxyBeamCore",
            dependencies: [
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
            ],
            resources: [.copy("Resources")]
        ),
        .executableTarget(name: "pbeam-detect", dependencies: ["ProxyBeamCore"]),
        .executableTarget(name: "pbeam-serve", dependencies: ["ProxyBeamCore"]),
        .executableTarget(name: "pbeam-convert", dependencies: ["ProxyBeamCore"]),
        .testTarget(
            name: "ProxyBeamCoreTests",
            dependencies: [
                "ProxyBeamCore",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ],
            resources: [.copy("Fixtures")]
        ),
    ]
)
