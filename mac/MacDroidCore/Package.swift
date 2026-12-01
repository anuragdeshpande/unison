// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacDroidCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MacDroidCore", targets: ["MacDroidCore"]),
        .library(name: "RelayCore", targets: ["RelayCore"]),
        .library(name: "RelayExtensionCore", targets: ["RelayExtensionCore"]),
        .executable(name: "relay", targets: ["RelayCLI"]),
        .executable(name: "RelayExtension", targets: ["RelayExtension"]),
        .executable(name: "macdroid-devserver", targets: ["MacDroidDevServer"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.27.0"),
        .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", from: "2.8.0"),
        .package(url: "https://github.com/hummingbird-project/swift-websocket.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.30.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
        // Already resolved through Hummingbird; declared because the server reads the mirroring session header.
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.8.0"),
        // Hummingbird 2.27.1 imports ServiceContextModule, which swift-distributed-tracing 1.6.0 removed.
        .package(url: "https://github.com/apple/swift-distributed-tracing.git", "1.3.0"..<"1.6.0"),
    ],
    targets: [
        .target(
            name: "MacDroidCore",
            dependencies: [
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTLS", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
            ]
        ),
        .target(
            name: "RelayCore",
            dependencies: [
                "MacDroidCore",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
            ]
        ),
        .executableTarget(
            name: "RelayCLI",
            dependencies: ["RelayCore", "MacDroidCore"]
        ),
        .target(
            name: "RelayExtensionCore",
            dependencies: ["RelayCore", "MacDroidCore"]
        ),
        .executableTarget(
            name: "RelayExtension",
            dependencies: ["RelayExtensionCore", "RelayCore", "MacDroidCore"]
        ),
        .executableTarget(name: "MacDroidDevServer", dependencies: ["MacDroidCore"]),
        .testTarget(
            name: "MacDroidCoreTests",
            dependencies: [
                "MacDroidCore",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "WSClient", package: "swift-websocket"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .testTarget(
            name: "RelayCoreTests",
            dependencies: [
                "RelayCore",
                "MacDroidCore",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "WSClient", package: "swift-websocket"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .testTarget(
            name: "RelayExtensionTests",
            dependencies: ["RelayExtensionCore", "RelayCore", "MacDroidCore"]
        ),
    ]
)
