// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LocalPDFEditor",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "LocalPDFEditor", targets: ["EditorApp"])
    ],
    targets: [
        .target(name: "EditorCore"),
        .executableTarget(name: "EditorApp", dependencies: ["EditorCore"])
    ],
    swiftLanguageModes: [.v5]
)
