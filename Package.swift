// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PhoneDesktopAssistant",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "CallCore", targets: ["CallCore"]),
        .executable(name: "MacHost", targets: ["MacHost"]),
    ],
    targets: [
        .target(name: "CallCore"),
        .target(name: "HostPolicy", dependencies: ["CallCore"]),
        .executableTarget(
            name: "MacHost",
            dependencies: ["CallCore", "HostPolicy"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "CallCoreTests", dependencies: ["CallCore"]),
        .testTarget(name: "HostPolicyTests", dependencies: ["HostPolicy", "CallCore"]),
    ]
)
