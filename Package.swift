// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OGTVModels",
    products: [.library(name: "OGTVModels", targets: ["OGTVModels"])],
    targets: [
        .target(name: "OGTVModels", path: "OGTVAppleTV", sources: ["APIModels.swift"]),
        .testTarget(name: "OGTVModelsTests", dependencies: ["OGTVModels"], path: "Tests")
    ]
)
