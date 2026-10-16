// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MenuBarHider",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "MenuBarHider", targets: ["MenuBarHider"])
    ],
    targets: [
        .executableTarget(
            name: "MenuBarHider",
            path: "Sources/MenuBarHider"
        )
    ]
)
