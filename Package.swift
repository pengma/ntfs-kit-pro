// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NTFSKitProto",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "NTFSKitApp", targets: ["NTFSKitApp"]),
        .executable(name: "NTFSKitFSExtension", targets: ["NTFSKitFSExtension"]),
        .library(name: "NTFSBootParser", targets: ["NTFSBootParser"]),
    ],
    targets: [
        .target(
            name: "NTFSBootParser",
            path: "Sources/NTFSBootParser"
        ),
        .executableTarget(
            name: "NTFSKitApp",
            dependencies: ["NTFSBootParser"],
            path: "Sources/NTFSKitApp",
            linkerSettings: [
                .linkedFramework("FSKit"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("AppKit"),
            ]
        ),
        .executableTarget(
            name: "NTFSKitFSExtension",
            dependencies: ["NTFSBootParser"],
            path: "Sources/NTFSKitFSExtension",
            linkerSettings: [
                .linkedFramework("FSKit"),
                .linkedFramework("ExtensionFoundation"),
            ]
        ),
        .executableTarget(
            name: "NTFSBootSelfTest",
            dependencies: ["NTFSBootParser"],
            path: "Tests/NTFSBootParserTests"
        ),
    ]
)
