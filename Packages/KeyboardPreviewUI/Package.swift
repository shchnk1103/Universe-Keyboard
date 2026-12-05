// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeyboardPreviewUI",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .library(name: "KeyboardPreviewUI", targets: ["KeyboardPreviewUI"])
    ],
    dependencies: [
        .package(path: "../KeyboardCore")
    ],
    targets: [
        .target(
            name: "KeyboardPreviewUI",
            dependencies: ["KeyboardCore"],
            // Moved keyboard sources were written for the extension's Swift 5
            // language mode. Swift 6 would reject their existing shared state.
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
