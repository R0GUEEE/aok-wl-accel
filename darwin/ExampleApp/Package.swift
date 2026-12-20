// swift-tools-version: 5.9
// AWLDemo — tiny host app around the AOKWayland framework (build with xtool or Xcode).
import PackageDescription

let package = Package(
    name: "AWLDemo",
    platforms: [.iOS(.v15)],
    dependencies: [
        .package(name: "AOKWayland", path: ".."),
    ],
    targets: [
        .executableTarget(
            name: "AWLDemo",
            dependencies: [.product(name: "AOKWayland", package: "AOKWayland")],
            path: "Sources/AWLDemo"
        ),
    ]
)
