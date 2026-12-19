// swift-tools-version: 6.0
import PackageDescription

let pkg = Context.packageDirectory
// CLT-only toolchains don't pass the Swift Testing macro plugin path to the compiler.
let testPlugin: [SwiftSetting] = [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
let cInclude: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I\(pkg)/vendor/mariadb/include/mariadb"])]

let package = Package(
    name: "MacDataStudio",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CMariaDB"),
        .target(name: "DataStudioCore"),
        .target(
            name: "DBClient",
            dependencies: ["CMariaDB", "DataStudioCore"],
            swiftSettings: cInclude,
            linkerSettings: [
                .unsafeFlags(["-L\(pkg)/vendor/mariadb/lib/mariadb", "-L\(pkg)/vendor/openssl/lib"]),
                .linkedLibrary("ssl"), .linkedLibrary("crypto"), .linkedLibrary("z"), .linkedLibrary("iconv"),
            ]
        ),
        .executableTarget(
            name: "MacDataStudio",
            dependencies: ["DBClient", "DataStudioCore"],
            swiftSettings: cInclude
        ),
        .testTarget(name: "DataStudioCoreTests", dependencies: ["DataStudioCore"], swiftSettings: testPlugin),
        .testTarget(name: "IntegrationTests", dependencies: ["DBClient", "DataStudioCore"], swiftSettings: cInclude + testPlugin),
    ]
)
