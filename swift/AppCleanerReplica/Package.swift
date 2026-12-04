// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "AppCleanerReplica",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "AppCleanerReplica", targets: ["AppCleanerReplica"])],
    targets: [
        .target(name: "StartupLoginBridge", path: "Native", publicHeadersPath: ".",
                linkerSettings: [.linkedFramework("CoreServices")]),
        .executableTarget(name: "AppCleanerReplica", dependencies: ["StartupLoginBridge"], path: "Sources")
    ]
)
