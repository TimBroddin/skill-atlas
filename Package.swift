// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SkillAtlas",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder", from: "0.3.0"),
    ],
    targets: [
        .target(name: "AtlasCore", dependencies: ["TOMLDecoder"]),
        .executableTarget(name: "SkillAtlas", dependencies: ["AtlasCore"]),
        .testTarget(name: "AtlasCoreTests", dependencies: ["AtlasCore"]),
    ]
)
