// swift-tools-version: 5.9
// AOKWayland — native Darwin Wayland host for any installed rootfs.
// The C core (AOKWaylandCore) is portable POSIX C11; the Darwin layer
// (AOKWaylandDarwin) is Objective-C for iOS 15+ (UIKit + Metal).
import PackageDescription

let package = Package(
    name: "AOKWayland",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "AOKWayland", targets: ["AOKWaylandDarwin"]),
        .library(name: "AOKWaylandCore", targets: ["AOKWaylandCore"]),
    ],
    targets: [
        .target(
            name: "AOKWaylandCore",
            path: "Sources/AOKWaylandCore",
            publicHeadersPath: "include"
        ),
        .target(
            name: "AOKWaylandDarwin",
            dependencies: ["AOKWaylandCore"],
            path: "Sources/AOKWaylandDarwin",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("UIKit"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
            ]
        ),
    ],
    cLanguageStandard: .c11
)
