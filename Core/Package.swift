// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "StudioCore", targets: ["StudioCore"])],
    targets: [
        .target(
            name: "StudioCore",
            // The audio callback has to keep up even in debug builds.
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]
        ),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore"]),
    ]
)
