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
    // The fixtures are read by path (`SigstoreFixture.directory`), not as bundled resources.
    .testTarget(name: "ZCCoreTests", dependencies: ["ZCCore"], path: "Tests/ZCCoreTests", exclude: ["Fixtures"]),
]

#if os(macOS)
products += [
    .executable(name: "zonecloak", targets: ["zonecloak"]),
    .executable(name: "zcprobe", targets: ["zcprobe"]),
    .executable(name: "zonecloakd", targets: ["zonecloakd"]),
]
targets += [
    // The thin layer between ZCCore and macOS. Nothing in it can be compiled or run on Linux,
    // so it is kept small: whatever can be decided without the system is decided in ZCCore.
    .target(name: "ZCMac", dependencies: ["ZCCore"], path: "Sources/ZCMac"),
    .executableTarget(name: "zonecloak", dependencies: ["ZCCore", "ZCMac"], path: "Sources/zonecloak"),
    .executableTarget(name: "zcprobe", dependencies: ["ZCCore"], path: "Sources/zcprobe"),
    // The root helper (0.3.0): installed as /Library/PrivilegedHelperTools/dev.lumen.helper.
    .executableTarget(name: "zonecloakd", dependencies: ["ZCCore", "ZCMac"], path: "Sources/zonecloakd"),
]
#endif

let package = Package(
    name: "ZoneCloak",
    platforms: [.macOS(.v15)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5]
)
