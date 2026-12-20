// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeviaTo",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // An xtool project exposes one library product representing the main app.
        .library(
            name: "DeviaToApp",
            targets: ["DeviaToApp"]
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
            path: "Sources/DeviaToCore"
        ),
        .target(
            name: "DeviaToApp",
            dependencies: ["DeviaToCore"],
            path: "Sources/DeviaToApp",
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedFramework("SwiftUI", .when(platforms: [.iOS])),
                .linkedFramework("MapKit", .when(platforms: [.iOS])),
                .linkedFramework("CoreLocation", .when(platforms: [.iOS])),
                .linkedFramework("UserNotifications", .when(platforms: [.iOS])),
                .linkedFramework("WidgetKit", .when(platforms: [.iOS])),
            ]
        ),
        .testTarget(
            name: "DeviaToCoreTests",
            dependencies: ["DeviaToCore"],
            path: "Tests/DeviaToCoreTests"
        ),
    ]
)
