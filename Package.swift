// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Screenshotter",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ScreenshotterCore", targets: ["ScreenshotterCore"]),
        .executable(name: "Screenshotter", targets: ["ScreenshotterApp"]),
    ],
    dependencies: [
        // Self-updates for builds handed out outside the App Store.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        // Pure logic: no UI, no permissions needed, fully unit tested.
        .target(name: "ScreenshotterCore"),
        // The menu bar app.
        .executableTarget(
            name: "ScreenshotterApp",
            dependencies: [
                "ScreenshotterCore",
                .product(name: "Sparkle", package: "Sparkle"),
            ]
        ),
        .testTarget(
            name: "ScreenshotterCoreTests",
            dependencies: ["ScreenshotterCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
