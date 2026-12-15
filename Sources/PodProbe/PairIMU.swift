import Darwin
import Foundation
import PodSensors

/// Read only IMU NDJSON. No device, Bluetooth permission or route changes required.
func runPairIMU(_ args: [String]) -> Int32 {
    let usage = "pair-imu INPUT.ndjson|- [--max-gap-us=N]"
    guard (1...2).contains(args.count) else { fail(usage, 64) }
    var maxGapUS: UInt64?
    if args.count == 2 {
        let prefix = "--max-gap-us="
        guard args[1].hasPrefix(prefix), let value = UInt64(args[1].dropFirst(prefix.count)), value > 0 else {
            fail(usage, 64)
        }
        maxGapUS = value
    }
    var pairer = IMUPairer(maxGapUS: maxGapUS)
    let output = FileHandle.standardOutput
    readMotion(args[0], command: "pair-imu") { report in
        guard let pair = try pairer.append(report) else { return }
        if pairer.summary.pairs == 1 {
            let header = "sensor_us,delta_us,segment,ax_counts,ay_counts,az_counts,gx_counts,gy_counts,gz_counts,"
                + "accel_counter16,gyro_counter16,accel_host_uptime_s,gyro_host_uptime_s\n"
            try output.write(contentsOf: Data(header.utf8))
        }
        let a = pair.acceleration, g = pair.gyroscope
        let delta = pair.deltaUS.map(String.init) ?? ""
        let segment = pair.segment.map(String.init) ?? ""
        let accelCounter = a.counter16.map(String.init) ?? ""
        let gyroCounter = g.counter16.map(String.init) ?? ""
        let row = "\(pair.sensorTicks),\(delta),\(segment),\(a.x),\(a.y),\(a.z),\(g.x),\(g.y),\(g.z),"
            + "\(accelCounter),\(gyroCounter),\(a.receivedUptime),\(g.receivedUptime)\n"
        try output.write(contentsOf: Data(row.utf8))
    }
    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try FileHandle.standardError.write(contentsOf: encoder.encode(pairer.summary) + Data([10]))
        return pairer.summary.pairs > 0 ? 0 : 2
    } catch {
        fail("pair-imu: output failed", 2)
    }
}

private func readMotion(_ path: String, command: String, consume: (MotionReport) throws -> Void) {
    guard let input = path == "-" ? stdin : fopen(path, "r") else {
        fail("\(command): \(String(cString: strerror(errno)))", 2)
    }
    defer { if input != stdin { fclose(input) } }
    signal(SIGPIPE, SIG_IGN)

    let decoder = JSONDecoder()
    var line = 0, length = 0
    do {
        while let bytes = fgetln(input, &length) {
            line += 1
            let data = Data(bytes: bytes, count: length)
            if data.allSatisfy({ $0 == 10 || $0 == 13 }) { continue }
            let report = try decoder.decode(MotionReport.self, from: data)
            try consume(report)
        }
        guard ferror(input) == 0 else { fail("\(command): input read failed", 2) }
    } catch {
        fail("\(command): line \(line): \(error)", 2)
    }
}

func runBracketIMU(_ args: [String]) -> Int32 {
    let prefix = "--max-span-us="
    guard args.count == 2, args[1].hasPrefix(prefix),
          let limit = UInt64(args[1].dropFirst(prefix.count)), limit > 0 else {
        fail("bracket-imu INPUT.ndjson|- --max-span-us=N", 64)
    }
    var matcher = IMUBracketer(maxSpanUS: limit)
    let output = FileHandle.standardOutput
    var wroteHeader = false
    readMotion(args[0], command: "bracket-imu") { report in
        for sample in try matcher.append(report) {
            if !wroteHeader {
                let header = "gyro_us,accel_before_us,accel_after_us,lag_us,lead_us,exact,"
                    + "gx,gy,gz,ax_before,ay_before,az_before,ax_after,ay_after,az_after\n"
                try output.write(contentsOf: Data(header.utf8))
                wroteHeader = true
            }
            let g = sample.gyroscope, a = sample.before, b = sample.after
            let row = "\(g.sensorTicks),\(a.sensorTicks),\(b.sensorTicks),\(sample.lagUS),\(sample.leadUS),"
                + "\(sample.exact),\(g.x),\(g.y),\(g.z),\(a.x),\(a.y),\(a.z),\(b.x),\(b.y),\(b.z)\n"
            try output.write(contentsOf: Data(row.utf8))
        }
    }
    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try FileHandle.standardError.write(contentsOf: encoder.encode(matcher.summary) + Data([10]))
        return wroteHeader ? 0 : 2
    } catch {
        fail("bracket-imu: output failed", 2)
    }
}
