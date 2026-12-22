// swift-tools-version:6.0
//
// The Dazzle engine: the presentation model and reading and writing PowerPoint
// and Keynote files, with slide drawing on Apple platforms. Shared by the Apple
// apps (whose Xcode project compiles DazzleEngine directly), the web app
// (Web/engine, which depends on this package and builds it for WebAssembly)
// and the Windows app (Windows, which builds DazzleCore as a DLL).
//
// DazzleBridge is the engine and the apps' editing code (Common/Editing, linked
// into DazzleBridge/Shared) behind a small C interface: an editing session
// driven by JSON requests, for hosts that aren't written in Swift.

import PackageDescription

let package = Package(
    name: "DazzleEngine",
    products: [
        .library(name: "DazzleEngine", targets: ["DazzleEngine"]),
        .library(name: "DazzleBridge", targets: ["DazzleBridge"]),
        .library(name: "DazzleCore", type: .dynamic, targets: ["DazzleBridge"]),
    ],
    dependencies: [
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", exact: "1.9.0"),
    ],
    targets: [
        .target(
            name: "DazzleEngine",
            dependencies: ["CryptoSwift"],
            path: "DazzleEngine",
            // Compiled into the Apple framework by Xcode; the web app loads
            // the same strings as JSON instead.
            exclude: ["Localizable.xcstrings"]
        ),
        .target(
            name: "DazzleBridge",
            dependencies: ["DazzleEngine"],
            path: "DazzleBridge"
        ),
    ]
)
