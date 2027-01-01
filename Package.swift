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
        .library(name: "ADBKit", targets: ["ADBKit"]),
        .library(name: "TransferKit", targets: ["TransferKit"]),
        .library(name: "SupportKit", targets: ["SupportKit"]),
        .library(name: "StitchKit", targets: ["StitchKit"]),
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
        // ADB rides the same cable as MTP, over a different USB interface, and shares the
        // thin IOKit layer and the diagnostics log.
        .target(name: "ADBKit", dependencies: ["CUSBTransport", "MTPKit"]),
        .target(name: "TransferKit", dependencies: ["MTPKit"]),
        .target(name: "SupportKit", dependencies: ["MTPKit", "TransferKit"]),
        // Screenshots are images before they are files: this is the image side, and the only
        // thing it asks of the phone goes through ADBKit. TransferKit is for Finder's way of
        // naming a file that's already there.
        .target(name: "StitchKit", dependencies: ["ADBKit", "TransferKit"]),
        .testTarget(name: "MTPKitTests", dependencies: ["MTPKit"], swiftSettings: testSettings),
        .testTarget(name: "ADBKitTests", dependencies: ["ADBKit", "MTPKit"], swiftSettings: testSettings),
        .testTarget(name: "TransferKitTests", dependencies: ["TransferKit"], swiftSettings: testSettings),
        .executableTarget(name: "maccopy-cli", dependencies: ["MTPKit", "ADBKit", "TransferKit", "SupportKit", "StitchKit"]),
        .executableTarget(name: "MacCopyApp", dependencies: ["MTPKit", "ADBKit", "TransferKit", "SupportKit", "StitchKit"]),
        .testTarget(name: "SupportKitTests", dependencies: ["SupportKit"], swiftSettings: testSettings),
        .testTarget(name: "MacCopyAppTests", dependencies: [.target(name: "MacCopyApp")], swiftSettings: testSettings),
        .testTarget(name: "maccopy-cliTests", dependencies: [.target(name: "maccopy-cli")], swiftSettings: testSettings),
        .testTarget(name: "StitchKitTests", dependencies: ["StitchKit"], swiftSettings: testSettings),
    ],
    swiftLanguageModes: [.v5]
)
