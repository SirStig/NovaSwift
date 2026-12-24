// swift-tools-version:5.9
import PackageDescription

// The NOVA Swift ↔ Godot bridge.
//
// This is a SEPARATE Swift package from the repo-root `Package.swift` on
// purpose: it depends on the root package by path and adds the heavy SwiftGodot
// dependency here, so the Apple app's `swift build` / `swift test` and its CI
// never resolve or compile SwiftGodot. The Godot desktop frontend is a consumer
// of the Swift core, not part of it.
//
// It builds `NovaSwiftGodot` as a DYNAMIC library — the native GDExtension that
// Godot loads at runtime (`.so` on Linux, `.dll` on Windows, `.dylib` on macOS).
// See godot/README.md.
let package = Package(
    name: "NovaSwiftGodot",
    platforms: [
        // SwiftGodot requires macOS 14.
        .macOS(.v14),
    ],
    products: [
        .library(name: "NovaSwiftGodot", type: .dynamic, targets: ["NovaSwiftGodot"]),
    ],
    dependencies: [
        // SwiftPM takes a local dependency's identity from `name:` only if passed explicitly here.
        .package(name: "NovaSwift", path: "../.."),
        // Pinned to a reviewed commit of SwiftGodot `main`; bump on purpose.
        .package(url: "https://github.com/migueldeicaza/SwiftGodot", revision: "be57caa3e81b9ac510bc7cc2e277003c706ab0a5"),
    ],
    targets: [
        .target(
            name: "NovaSwiftGodot",
            dependencies: [
                .product(name: "NovaSwiftEngine", package: "NovaSwift"),
                .product(name: "NovaSwiftKit", package: "NovaSwift"),
                .product(name: "NovaSwiftStory", package: "NovaSwift"),
                .product(name: "NovaSwiftNet", package: "NovaSwift"),
                .product(name: "NovaSwiftSync", package: "NovaSwift"),
                .product(name: "NovaSwiftPluginStore", package: "NovaSwift"),
                .product(name: "SwiftGodot", package: "SwiftGodot"),
                // USDZ hull pipeline needs SceneKit, so macOS only.
                .product(name: "NovaSwiftHD", package: "NovaSwift", condition: .when(platforms: [.macOS])),
            ],
            path: "Sources/NovaSwiftGodot"
        ),
    ]
)
