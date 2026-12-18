// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StageTrack",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "StageTrack", targets: ["StageTrackApp"]),
        .library(name: "StageTrackCore", targets: ["StageTrackCore"]),
    ],
    targets: [
        .target(name: "StageTrackCore"),
        .executableTarget(name: "StageTrackApp", dependencies: ["StageTrackCore"]),
        .testTarget(name: "StageTrackCoreTests", dependencies: ["StageTrackCore"]),
        .testTarget(name: "StageTrackAppTests", dependencies: ["StageTrackApp", "StageTrackCore"]),
    ],
    swiftLanguageVersions: [.v5, .version("6")]
)
