// swift-tools-version: 6.0
import Foundation
import PackageDescription

// MacCopy: move photos and files between an Android phone (USB/MTP) and a Mac.

// The Command Line Tools ship Swift Testing's macro plugin but don't always register it with
// the compiler, so point the compiler at it directly when it's the one in use.
let testingPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingPlugin)
    ? [.unsafeFlags(["-load-plugin-library", testingPlugin])]
    : []

let package = Package(
    name: "maccopy",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MTPKit", targets: ["MTPKit"]),
        .library(name: "TransferKit", targets: ["TransferKit"]),
        .library(name: "SupportKit", targets: ["SupportKit"]),
        .executable(name: "maccopy", targets: ["maccopy-cli"]),
        // Not "MacCopy": each product gets a folder of its own, and on a case-insensitive disk,
        // which is macOS's default, "MacCopy" and "maccopy" are the same folder and the same
        // built file, so the two would overwrite each other. Scripts/make-app.sh copies this
        // binary into MacCopy.app under the app's name.
        .executable(name: "MacCopyApp", targets: ["MacCopyApp"]),
    ],
    targets: [
        .target(name: "CUSBTransport"),
        .target(name: "MTPKit", dependencies: ["CUSBTransport"]),
        .target(name: "TransferKit", dependencies: ["MTPKit"]),
        .target(name: "SupportKit", dependencies: ["MTPKit", "TransferKit"]),
        .testTarget(name: "MTPKitTests", dependencies: ["MTPKit"], swiftSettings: testSettings),
        .testTarget(name: "TransferKitTests", dependencies: ["TransferKit"], swiftSettings: testSettings),
        .executableTarget(name: "maccopy-cli", dependencies: ["MTPKit", "TransferKit", "SupportKit"]),
        .executableTarget(name: "MacCopyApp", dependencies: ["MTPKit", "TransferKit", "SupportKit"]),
        .testTarget(name: "SupportKitTests", dependencies: ["SupportKit"], swiftSettings: testSettings),
        .testTarget(name: "MacCopyAppTests", dependencies: [.target(name: "MacCopyApp")], swiftSettings: testSettings),
    ],
    swiftLanguageModes: [.v5]
)
