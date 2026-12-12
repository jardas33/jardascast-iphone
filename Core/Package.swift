// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "JardasCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "JardasCore", targets: ["JardasCore"])],
    targets: [
        .target(name: "JardasCore"),
        .testTarget(name: "JardasCoreTests", dependencies: ["JardasCore"]),
    ]
)
