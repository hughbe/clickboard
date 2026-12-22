// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ClickboardKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        // The protocol and the client that the iPhone app uses.
        .library(name: "ClickboardKit", targets: ["ClickboardKit"]),
        // The server that the Mac app runs.
        .library(name: "ClickboardServer", targets: ["ClickboardServer"]),
    ],
    dependencies: [
        // Communicate is developed alongside Clickboard. Clone it next to this repository.
        .package(path: "../../Communicate"),
    ],
    targets: [
        .target(
            name: "ClickboardKit",
            dependencies: [.product(name: "Communicate", package: "Communicate")]
        ),
        .target(name: "ClickboardServer", dependencies: ["ClickboardKit"]),
        .testTarget(name: "ClickboardKitTests", dependencies: ["ClickboardKit", "ClickboardServer"]),
    ],
    swiftLanguageModes: [.v6]
)
