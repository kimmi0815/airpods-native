// swift-tools-version: 5.9
import PackageDescription
import Foundation
let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Resources/Info.plist").path

let package = Package(name: "airpods-native", platforms: [.macOS(.v14)], products: [
    .library(name: "airpods-native", targets: ["AirPodsNative", "PodSensors"]),
    .library(name: "PodSensors", targets: ["PodSensors"]),
    .library(name: "PodSensorResearch", targets: ["ClassicProbe"]),
    .executable(name: "pod-probe", targets: ["PodProbe"])
], targets: [
    .target(name: "PodSensors"),
    .target(name: "AirPodsNative", dependencies: ["PodSensors", "ClassicProbe"]),
    .target(name: "ClassicProbe", linkerSettings: [.linkedFramework("AVFoundation"), .linkedFramework("IOBluetooth"), .linkedFramework("CoreBluetooth"), .linkedFramework("CoreMotion")]),
    .executableTarget(name: "PodProbe", dependencies: ["AirPodsNative", "PodSensors", "ClassicProbe"], linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", plist])]),
    .testTarget(name: "PodSensorsTests", dependencies: ["PodSensors", "AirPodsNative", "ClassicProbe", "PodProbe"])
])
