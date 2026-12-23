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
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.11.0"),
    ],
    targets: [
        .executableTarget(
            name: "LANMeow",
            dependencies: [
                .product(name: "ProxyBeamCore", package: "Core"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/ProxyBeam",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "LANMeowTests", dependencies: ["LANMeow", .product(name: "ProxyBeamCore", package: "Core")]),
    ]
)
