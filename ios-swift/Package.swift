// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeviaTo",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "DeviaToApp",
            targets: ["DeviaToApp"]
        ),
        .library(
            name: "DeviatoWidget",
            targets: ["DeviatoWidget"]
        ),
    ],
    targets: [
        .systemLibrary(
            name: "CZlib",
            path: "Sources/CZlib"
        ),
        .target(
            name: "DeviaToCore",
            dependencies: ["CZlib"],
            path: "Sources/DeviaToCore",
            linkerSettings: [
                .linkedFramework("ActivityKit", .when(platforms: [.iOS])),
            ]
        ),
        .target(
            name: "DeviaToApp",
            dependencies: ["DeviaToCore"],
            path: "Sources/DeviaToApp",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedFramework("AVFoundation", .when(platforms: [.iOS])),
                .linkedFramework("SwiftUI", .when(platforms: [.iOS])),
                .linkedFramework("MapKit", .when(platforms: [.iOS])),
                .linkedFramework("CoreLocation", .when(platforms: [.iOS])),
                .linkedFramework("UserNotifications", .when(platforms: [.iOS])),
                .linkedFramework("WidgetKit", .when(platforms: [.iOS])),
                .linkedFramework("ActivityKit", .when(platforms: [.iOS])),
            ]
        ),
        .target(
            name: "DeviatoWidget",
            dependencies: ["DeviaToCore"],
            path: "Sources/DeviatoWidget",
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedFramework("AVFoundation", .when(platforms: [.iOS])),
                .linkedFramework("SwiftUI", .when(platforms: [.iOS])),
                .linkedFramework("WidgetKit", .when(platforms: [.iOS])),
                .linkedFramework("ActivityKit", .when(platforms: [.iOS])),
                .unsafeFlags(["-Xlinker", "-all_load"], .when(platforms: [.iOS])),
            ]
        ),
        .testTarget(
            name: "DeviaToCoreTests",
            dependencies: ["DeviaToCore"],
            path: "Tests/DeviaToCoreTests"
        ),
    ]
)
