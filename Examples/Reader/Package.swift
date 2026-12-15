// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Reader",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/kimmi0815/airpods-native.git", exact: "0.1.0")
    ],
    targets: [
        .executableTarget(name: "Reader", dependencies: [
            .product(name: "airpods-native", package: "airpods-native")
        ])
    ]
)
