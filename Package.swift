// swift-tools-version: 6.0
import Foundation
import PackageDescription

let cltTestingPluginDir = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let cltTestingMacroLib = "\(cltTestingPluginDir)/libTestingMacros.dylib"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingMacroLib)
    ? [.unsafeFlags(["-plugin-path", cltTestingPluginDir])]
    : []

let package = Package(
    name: "SingBoxMenuBar",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SingBoxCore",
            targets: ["SingBoxCore"]
        ),
        .executable(
            name: "SingBoxMenuBar",
            targets: ["SingBoxMenuBar"]
        ),
        .executable(
            name: "SingBoxHelper",
            targets: ["SingBoxHelper"]
        )
    ],
    targets: [
        .target(
            name: "SingBoxCore",
            path: "Sources/SingBoxCore",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "SingBoxMenuBar",
            dependencies: ["SingBoxCore"],
            path: "Sources/SingBoxMenuBar"
        ),
        .executableTarget(
            name: "SingBoxHelper",
            dependencies: ["SingBoxCore"],
            path: "Sources/SingBoxHelper"
        ),
        .testTarget(
            name: "SingBoxCoreTests",
            dependencies: ["SingBoxCore"],
            path: "Tests/SingBoxCoreTests",
            swiftSettings: testSwiftSettings
        )
    ]
)
