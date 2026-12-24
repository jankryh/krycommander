// swift-tools-version: 6.2
import PackageDescription

var targets: [Target] = [
    .target(name: "KryCommanderCore", path: "Sources/KryCommanderCore"),
    .testTarget(name: "KryCommanderCoreTests", dependencies: ["KryCommanderCore"],
                path: "Tests/KryCommanderCoreTests", resources: [.copy("Fixtures")]),
]
#if os(macOS)
targets.append(.executableTarget(name: "KryCommander", dependencies: ["KryCommanderCore"],
                                 path: "Sources/KryCommander"))
#endif

let package = Package(name: "KryCommander", platforms: [.macOS(.v26)], targets: targets)
