// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Screenshotter",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ScreenshotterCore", targets: ["ScreenshotterCore"]),
        .executable(name: "Screenshotter", targets: ["ScreenshotterApp"]),
    ],
    targets: [
        // Pure logic: no UI, no permissions needed, fully unit tested.
        .target(name: "ScreenshotterCore"),
        // The menu bar app.
        .executableTarget(
            name: "ScreenshotterApp",
            dependencies: ["ScreenshotterCore"]
        ),
        .testTarget(
            name: "ScreenshotterCoreTests",
            dependencies: ["ScreenshotterCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
