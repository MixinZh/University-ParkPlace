// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AggieParkPlaceCore",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [
        .library(name: "AggieParkPlaceCore", targets: ["AggieParkPlaceCore"])
    ],
    targets: [
        .target(
            name: "AggieParkPlaceCore",
            path: "Sources/AggieParkPlaceCore"
        ),
        .testTarget(
            name: "AggieParkPlaceCoreTests",
            dependencies: ["AggieParkPlaceCore"],
            path: "Tests/AggieParkPlaceCoreTests"
        )
    ]
)
