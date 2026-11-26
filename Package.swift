// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "VPNGateClient",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "VPNGateClient",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/VPNGateClient",
            linkerSettings: [
                // Sparkle.framework is embedded in the app bundle's Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
    ]
)
