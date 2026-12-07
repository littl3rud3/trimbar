// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TrimBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "TrimBar", targets: ["TrimBar"])
    ],
    targets: [
        .executableTarget(
            name: "TrimBar",
            path: "Sources/TrimBar"
        )
    ]
)
