// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Mercury",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.104.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.5"),
        .package(url: "https://github.com/apple/swift-nio-http2.git", from: "1.46.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.0.3"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.7.3"),
    ],
    targets: [
        .target(name: "Domain"),
        .target(name: "Scripting", dependencies: ["Domain"]),
        .target(
            name: "ProxyEngine",
            dependencies: [
                "Domain",
                "Scripting",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOTLS", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOHTTP2", package: "swift-nio-http2"),
                .product(name: "X509", package: "swift-certificates"),
            ]
        ),
        .target(
            name: "Certificates",
            dependencies: [
                "Domain",
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ]
        ),
        .executableTarget(name: "mercury", dependencies: ["Domain", "ProxyEngine", "Certificates", "Persistence"], path: "Sources/mercury-cli"),
        .target(name: "Presentation", dependencies: ["Domain"]),
        .target(name: "SystemProxy", dependencies: ["Domain"]),
        .target(name: "Persistence", dependencies: ["Domain"]),
        .executableTarget(name: "MercuryApp", dependencies: ["Domain", "ProxyEngine", "Certificates", "Presentation", "SystemProxy", "Persistence"]),
        .testTarget(name: "DomainTests", dependencies: ["Domain"]),
        .testTarget(name: "SystemProxyTests", dependencies: ["Domain", "SystemProxy"]),
        .testTarget(name: "PersistenceTests", dependencies: ["Domain", "Persistence"]),
        .testTarget(
            name: "CertificatesTests",
            dependencies: [
                "Certificates",
                "Domain",
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .testTarget(
            name: "PresentationTests",
            dependencies: [
                "Domain",
                "Presentation",
                "ProxyEngine",
                "Certificates",
                "Persistence",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ]
        ),
        .testTarget(
            name: "ProxyEngineTests",
            dependencies: [
                "Domain",
                "ProxyEngine",
                "Scripting",
                "Certificates",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOHTTP2", package: "swift-nio-http2"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
