// swift-tools-version: 6.0
import PackageDescription

// ZCCore is pure Foundation and is built and unit-tested on Linux and macOS.
// Everything that needs AppKit, WebKit or ServiceManagement is declared only on macOS,
// so `swift build` and `swift test` work on a Linux host with no Apple SDK.

var products: [Product] = [
    .library(name: "ZCCore", targets: ["ZCCore"]),
]

var targets: [Target] = [
    .target(name: "ZCCore", path: "Sources/ZCCore"),
    .testTarget(name: "ZCCoreTests", dependencies: ["ZCCore"], path: "Tests/ZCCoreTests"),
]

#if os(macOS)
products += [
    .executable(name: "zonecloak", targets: ["zonecloak"]),
    .executable(name: "zcprobe", targets: ["zcprobe"]),
]
targets += [
    .executableTarget(name: "zonecloak", dependencies: ["ZCCore"], path: "Sources/zonecloak"),
    .executableTarget(name: "zcprobe", dependencies: ["ZCCore"], path: "Sources/zcprobe"),
]
#endif

let package = Package(
    name: "ZoneCloak",
    platforms: [.macOS(.v15)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5]
)
