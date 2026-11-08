// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Dawwar",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Dawwar", path: "Sources/Dawwar",
                          swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
