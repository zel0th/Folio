// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Folio",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Folio", targets: ["Folio"]), .library(name: "FolioCore", targets: ["FolioCore"])],
    targets: [
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        .target(name: "FolioCore", dependencies: ["CZlib"]),
        .target(name: "FolioMetadata", dependencies: ["FolioCore"]),
        .executableTarget(name: "Folio", dependencies: ["FolioCore", "FolioMetadata"]),
        .testTarget(name: "FolioCoreTests", dependencies: ["FolioCore"]),
        .testTarget(name: "FolioMetadataTests", dependencies: ["FolioMetadata", "FolioCore"])
    ],
    swiftLanguageModes: [.v5]
)
