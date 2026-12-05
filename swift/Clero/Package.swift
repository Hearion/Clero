// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "Clero",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Clero", targets: ["Clero"])],
    targets: [
        .target(name: "StartupLoginBridge", path: "Native", publicHeadersPath: ".",
                linkerSettings: [.linkedFramework("CoreServices")]),
        .executableTarget(name: "Clero", dependencies: ["StartupLoginBridge"], path: "Sources")
    ]
)
