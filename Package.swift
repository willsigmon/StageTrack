// swift-tools-version: 5.9
import PackageDescription

// Linux verifies the same tracking, mock camera, configuration and wire codecs.
// Don't build a pretend GUI, decoder or Network.framework transport there.
let core = Target.target(name: "StageTrackCore")
let coreTests = Target.testTarget(name: "StageTrackCoreTests", dependencies: ["StageTrackCore"])

let package = Package(
    name: "StageTrack",
    platforms: [.macOS(.v14)],
    products: [.library(name: "StageTrackCore", targets: ["StageTrackCore"])],
    targets: [core, coreTests],
    swiftLanguageVersions: [.v5, .version("6")]
)

#if os(Linux)
core.exclude = ["Video", "Tracking/HumanDetector.swift", "Control/VISCAClient.swift"]
coreTests.exclude = ["VideoTests.swift"]
#else
package.products.append(.executable(name: "StageTrack", targets: ["StageTrackApp"]))
package.targets += [
    .executableTarget(name: "StageTrackApp", dependencies: ["StageTrackCore"]),
    .testTarget(name: "StageTrackAppTests", dependencies: ["StageTrackApp", "StageTrackCore"]),
]
#endif
