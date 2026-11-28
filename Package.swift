// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BodyStress",
    platforms: [.macOS(.v14), .iOS(.v18), .watchOS(.v11)],
    products: [
        .library(name: "BodyStressCore", targets: ["BodyStressCore"]),
        .library(name: "BodyStressHealthKit", targets: ["BodyStressHealthKit"]),
        .library(name: "BodyStressTimeline", targets: ["BodyStressTimeline"]),
    ],
    targets: [
        .target(name: "BodyStressCore", path: "Sources/BodyStressCore"),
        .target(name: "BodyStressHealthKit", dependencies: ["BodyStressCore"], path: "Sources/BodyStressHealthKit"),
        .target(name: "BodyStressTimeline", dependencies: ["BodyStressCore"]),
        .executableTarget(name: "body-stress-parity", dependencies: ["BodyStressCore", "BodyStressTimeline"], path: "Sources/body-stress-parity"),
        .testTarget(name: "BodyStressCoreTests", dependencies: ["BodyStressCore"], path: "Tests/BodyStressCoreTests"),
        .testTarget(name: "BodyStressTimelineTests", dependencies: ["BodyStressCore", "BodyStressTimeline"]),
    ]
)
