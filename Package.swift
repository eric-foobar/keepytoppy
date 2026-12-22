// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeepyToppy",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "KeepyToppy", targets: ["KeepyToppy"]),
        .library(name: "KeepyToppyCore", targets: ["KeepyToppyCore"])
    ],
    targets: [
        .target(
            name: "KeepyToppyCore",
            dependencies: [],
            path: "Sources/KeepyToppyCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "KeepyToppy",
            dependencies: ["KeepyToppyCore"],
            path: "Sources/KeepyToppy"
        ),
        .testTarget(
            name: "KeepyToppyTests",
            dependencies: ["KeepyToppyCore"],
            path: "Tests/KeepyToppyTests"
        )
    ]
)
