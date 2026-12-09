// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "iamdee",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "IamdeeCore", path: "Sources/IamdeeCore"),
        .executableTarget(
            name: "iamdee",
            dependencies: ["IamdeeCore"],
            path: "Sources/iamdee",
            linkerSettings: [.linkedFramework("WebKit")]
        ),
        .testTarget(name: "IamdeeCoreTests", dependencies: ["IamdeeCore"], path: "Tests/IamdeeCoreTests"),
    ]
)
