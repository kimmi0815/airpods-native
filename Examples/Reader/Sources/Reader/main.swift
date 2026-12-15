import Foundation
import AirPodsNative
import PodSensors

guard CommandLine.arguments.count == 2 else {
    print("Usage: Reader INPUT.ndjson")
    exit(64)
}
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let capture = try NativeIMURecording(data: Data(contentsOf: url))
var pairer = IMUPairer()
var meter = IMURateMonitor(channel: .accelerometer, rate: .hz400)
for report in capture.records {
    meter.append(report)
    if let pair = try pairer.append(report) {
        let a = pair.acceleration
        let g = pair.gyroscope
        print("\(pair.sensorTicks) µs   accel (\(a.x), \(a.y), \(a.z))   gyro (\(g.x), \(g.y), \(g.z))")
    }
}
print("\(capture.records.count) reports, \(pairer.summary.pairs) exact pairs")
print("Largest accelerometer gap: \(meter.summary.largestGapUS) µs")
