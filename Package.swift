// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MudsReader",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "MudsReader", targets: ["MudsReader"]),
    ],
    dependencies: [
        .package(path: "../MudsUI"),
    ],
    targets: [
        .target(name: "ReaderCore"),
        .executableTarget(
            name: "MudsReader",
            dependencies: [
                "ReaderCore",
                .product(name: "MudsUI", package: "MudsUI"),
            ]
        ),
        .testTarget(name: "ReaderCoreTests", dependencies: ["ReaderCore"]),
        .testTarget(name: "ReaderUITests", dependencies: ["MudsReader"]),
    ],
    swiftLanguageModes: [.v5]
)
