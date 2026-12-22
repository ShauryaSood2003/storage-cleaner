// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StorageCleaner",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StorageCore"),
        .executableTarget(name: "StorageCleaner", dependencies: ["StorageCore"]),
        .testTarget(name: "StorageCoreTests", dependencies: ["StorageCore"]),
    ],
    swiftLanguageModes: [.v5]
)
