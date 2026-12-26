// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "FaceTag", platforms: [.macOS(.v15)], targets: [
    .target(name: "FaceTagCore", linkerSettings: [.linkedLibrary("sqlite3")]),
    .testTarget(name: "FaceTagCoreTests", dependencies: ["FaceTagCore"]),
    .executableTarget(name: "FaceTagApp", dependencies: ["FaceTagCore"]),
    .executableTarget(name: "facetag", dependencies: ["FaceTagCore"]),
], swiftLanguageModes: [.v5])
