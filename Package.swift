// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Clipdeck",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "ClipdeckCore", targets: ["ClipdeckCore"]),
        .executable(name: "Clipdeck", targets: ["ClipdeckApp"]),
        .executable(name: "clipdeck-mcp", targets: ["ClipdeckMCP"]),
        .executable(name: "clipdeck-cli", targets: ["ClipdeckCLI"])
    ],
    targets: [
        .target(
            name: "ClipdeckCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO")
            ]
        ),
        .executableTarget(
            name: "ClipdeckApp",
            dependencies: ["ClipdeckCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "ClipdeckMCP",
            dependencies: ["ClipdeckCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "ClipdeckCLI",
            dependencies: ["ClipdeckCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "ClipdeckAppTests",
            dependencies: ["ClipdeckApp"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "ClipdeckCoreTests",
            dependencies: ["ClipdeckCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)

