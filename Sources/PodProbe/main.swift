import Foundation
import PodSensors
import ClassicProbe
import AirPodsNative
import AVFoundation
import IOBluetooth

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args == ["--help"] || args == ["-h"] {
    print(probeHelp)
    exit(0)
}
func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}
if args.first == "raw-imu-stream" { exit(runIMUStream(Array(args.dropFirst()))) }
if args.first == "pair-imu" { exit(runPairIMU(Array(args.dropFirst()))) }
if args.first == "bracket-imu" { exit(runBracketIMU(Array(args.dropFirst()))) }
if args.first == "paired-tracks" {
    guard args.count == 3, let duration = Double(args[1]),
          let name = ProcessInfo.processInfo.environment["PODS_TARGET_NAME"] else {
        fail("paired-tracks SECONDS NEW_FOLDER requires PODS_TARGET_NAME", 64)
    }
    do {
        let result = try ConcurrentHeadsetCapture.record(pairedName: name, seconds: duration,
                                                          to: URL(fileURLWithPath: args[2]))
        FileHandle.standardOutput.write(try JSONEncoder().encode(result) + Data([10]))
        exit(result.motion.frames > 0 && result.audioErrors.allSatisfy { $0 == nil }
             && result.audioFrameCounts.allSatisfy { $0 > 0 } ? 0 : 2)
    } catch { fail(error.localizedDescription, 2) }
}
if args.first == "export-imu" {
    guard args.count == 2 else { fail("export-imu INPUT.ndjson", 64) }
    do {
        let recording = try NativeIMURecording(data: Data(contentsOf: URL(fileURLWithPath: args[1])))
        print("service,sensor_us,host_uptime_s,x_counts,y_counts,z_counts,counter16,reported_temperature_c")
        for row in recording.records {
            guard let counter = row.counter16, let temperature = row.reportedTemperatureCelsius else {
                fail("Invalid motion report", 2)
            }
            let service = row.channel == .accelerometer ? 11 : 12
            print("\(service),\(row.sensorTicks),\(row.receivedUptime),\(row.x),\(row.y),\(row.z),\(counter),\(temperature)")
        }
        exit(0)
    } catch { fail(String(describing: error), 2) }
}
if args == ["mic-permission"] {
    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        while AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }
    let state = AVCaptureDevice.authorizationStatus(for: .audio)
    print("{\"microphoneAuthorization\":\(state.rawValue)}")
    exit(state == .authorized ? 0 : 2)
}
if args.first == "uplink" {
    guard args.count == 2 || (args.count == 3 && args[2] == "--reconnect"),
          let seconds = Double(args[1]), (1...60).contains(seconds),
          let address = ProcessInfo.processInfo.environment["PODS_ADDRESS"] else {
        fail("uplink SECONDS [--reconnect] requires PODS_ADDRESS",64)
    }
    var decoder = UplinkStream()
    var frames = 0, units = 0
    let encoder = JSONEncoder()
    var status = PSCaptureAudioUplink(address, args.contains("--reconnect"), seconds) { chunk in
        for frame in decoder.append(chunk, at: ProcessInfo.processInfo.systemUptime) {
            frames += 1; units += frame.units.count
            if let line = try? encoder.encode(frame) { FileHandle.standardOutput.write(line + Data([10])) }
        }
    }
    status["frames"] = frames
    status["accessUnits"] = units
    if let data = try? JSONSerialization.data(withJSONObject:status) { FileHandle.standardError.write(data + Data([10])) }
    exit(frames > 0 && (status["stopWrites"] as? Int) == 1 ? 0 : 2)
}
if args == ["restore-audio"], let address = ProcessInfo.processInfo.environment["PODS_ADDRESS"] {
    func normalized(_ text: String) -> String { text.uppercased().replacingOccurrences(of: "-", with: ":") }
    guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
          let device = paired.first(where: { normalized($0.addressString ?? "") == normalized(address) }) else { fail("paired target unavailable", 2) }
    if device.isConnected() {
        let rc = device.closeConnection()
        if rc != 0 { fail("ordinary disconnect failed: \(rc)", 2) }
        let end = ProcessInfo.processInfo.systemUptime + 4
        while device.isConnected() && ProcessInfo.processInfo.systemUptime < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }
    let rc = device.openConnection()
    RunLoop.main.run(until: Date().addingTimeInterval(4))
    print("ordinaryOpen=\(rc) connected=\(device.isConnected())")
    exit(device.isConnected() ? 0 : 2)
}
if args.first == "raw-imu" || args.first == "multimodal" {
    let audio = args.first == "multimodal"
    let options = Array(args.dropFirst(2))
    let rates = ["--50hz": UInt32(20000), "--200hz": 5000, "--250hz": 4000, "--400hz": 2500, "--800hz": 1250]
    let choices = options.filter { $0.hasPrefix("--sensor=") }
    let selection = RawIMU.Selection(rawValue: choices.first.map { String($0.dropFirst(9)) } ?? "both")
    let gyroOptions = options.filter { $0.hasPrefix("--gyro-rate=") }
    let gyroPeriod = gyroOptions.first.flatMap { rates["--" + $0.dropFirst(12) + "hz"] }
    let gyroRate = gyroPeriod.flatMap(RawIMU.Rate.init(rawValue:))
    let selected = options.compactMap { rates[$0] }
    guard args.count >= 2, selected.count <= 1, choices.count <= 1, let selection, gyroOptions.count <= 1,
          gyroOptions.isEmpty || (gyroRate != nil && selection == .both), options.allSatisfy({ $0 == "--reconnect" || (audio && $0 == "--wait-for-motion") || rates[$0] != nil || choices.contains($0) || gyroOptions.contains($0) }),
          let seconds = Double(args[1]), (1...60).contains(seconds),
          let address = ProcessInfo.processInfo.environment["PODS_ADDRESS"] else { fail("raw-imu SECONDS [--sensor=both|accel|gyro] [--reconnect]; requires PODS_ADDRESS",64) }
    let rate = RawIMU.Rate(rawValue: selected.first ?? 5000)!
    let encoder = JSONEncoder()
    let audioWriter: ((UplinkFrame) -> Void)? = audio ? { frame in
        if let line = try? encoder.encode(frame) { FileHandle.standardOutput.write(line + Data([10])) }
    } : nil
    let status = RawIMU.capture(pairedAddress: address, seconds: seconds, rate: rate, selection: selection, gyroRate: gyroRate, reconnect: options.contains("--reconnect"), waitForMotionBeforeAudio: options.contains("--wait-for-motion"), onAudio: audioWriter) { report in
        if let line = try? encoder.encode(report) { FileHandle.standardOutput.write(line + Data([10])) }
    }
    if let line = try? JSONSerialization.data(withJSONObject:status) { FileHandle.standardError.write(line + Data([10])) }
    let motionReceived = selection.services.allSatisfy {
        (status[$0 == .acceleration ? "accelSamples" : "gyroSamples"] as? Int ?? 0) > 0
    }
    let stopped = (status["stopWrites"] as? Int) == selection.services.count + (audio ? 1 : 0)
    exit(motionReceived && stopped && (!audio || (status["accessUnits"] as? Int ?? 0) > 0) ? 0 : 2)
}
if args == ["endpoints"] {
    do {
        let data = try JSONEncoder().encode(MotionEndpoint.registered())
        FileHandle.standardOutput.write(data + Data([10]))
        exit(0)
    } catch { fail(String(describing: error), 1) }
}
if args.first == "individual", args.count == 2, let seconds = Double(args[1]) {
    let result = PSProbeIndividualSensors(seconds)
    if let data = try? JSONSerialization.data(withJSONObject: result) { FileHandle.standardOutput.write(data + Data([10])) }
    exit((result["samples"] as? [String: [Any]])?.values.contains(where: { !$0.isEmpty }) == true ? 0 : 2)
}
if args.first == "interval", args.count == 3, let period = Double(args[1]), let seconds = Double(args[2]) {
    let status = PSProbeMotionInterval(period, seconds)
    if let data = try? JSONSerialization.data(withJSONObject: status) { FileHandle.standardOutput.write(data + Data([10])) }
    exit((status["timestamps"] as? [Double])?.isEmpty == false ? 0 : 2)
}
if args.first == "coremotion", args.count == 2, let seconds = Double(args[1]) {
    do {
        let status = try AirPodsCoreMotion.capture(seconds: seconds) { sample in
            if let data = try? JSONEncoder().encode(sample) { FileHandle.standardOutput.write(data + Data([10])) }
        }
        FileHandle.standardError.write(try JSONEncoder().encode(status) + Data([10]))
        exit(status.frames > 0 ? 0 : 2)
    } catch { fail(String(describing: error), 1) }
}
if args.first == "classic", args.count == 2, let seconds = Double(args[1]),
   let address = ProcessInfo.processInfo.environment["PODS_ADDRESS"] {
    let services: [SensorDataWX.Service] = [.acceleration, .rotation, .deviceMotion]
    let setup = [Data([0,0,4,0,1,0,2,0] + [UInt8](repeating: 0, count: 8)),
                 Data([4,0,4,0,77,0,215,0,0,0,0,0,0,0]), Data([4,0,4,0,15,0,255,255,255,255])]
    func commands(_ period: UInt32, first: UInt32) -> [Data] {
        services.enumerated().map { Data(SensorDataWX.subscription($0.element, intervalUS: period, sequence: first + UInt32($0.offset))) }
    }
    var serviceCounts = [String: Int]()
    var nonWX = 0, malformed = 0
    let status = PSProbeClassic(address, setup, commands(10_000, first: 1), commands(0, first: 4), seconds) { data in
        do {
            let reports = try SensorDataWX.reports(in: Array(data))
            if reports.isEmpty { nonWX += 1 }
            for report in reports {
                serviceCounts[String(report.service), default: 0] += 1
                if let motion = report.motion(uptime: ProcessInfo.processInfo.systemUptime),
                   let line = try? JSONEncoder().encode(motion) { FileHandle.standardOutput.write(line + Data([10])) }
            }
        } catch { malformed += 1 }
    }
    var summary = status
    summary["serviceCounts"] = serviceCounts
    summary["withoutDecodedReport"] = nonWX
    summary["malformed"] = malformed
    if let data = try? JSONSerialization.data(withJSONObject: summary) { FileHandle.standardError.write(data + Data([10])) }
    exit(serviceCounts.isEmpty ? 2 : 0)
}
if args.first == "aacp" {
    guard args.count == 2, let seconds = Double(args[1]),
          let address = ProcessInfo.processInfo.environment["PODS_ADDRESS"] else { fail("set PODS_ADDRESS, then pod-probe aacp SECONDS", 64) }
    do {
        let status = try AirPodsAACP.capture(address: address, services: [.acceleration,.rotation,.deviceMotion],
                                              periodUS: 10_000, seconds: seconds) { report in
            if let sample = report.motion(uptime: ProcessInfo.processInfo.systemUptime),
               let data = try? JSONEncoder().encode(sample) { FileHandle.standardOutput.write(data + Data([10])) }
        }
        FileHandle.standardError.write(try JSONEncoder().encode(status) + Data([10]))
        exit(status.serviceReports.isEmpty ? 2 : 0)
    } catch { fail(String(describing: error), 1) }
}
guard args.count == 1 || args.count == 2, let seconds = Double(args[0]),
      args.count == 1 || Int(args[1]) != nil else { fail("usage: pod-probe SECONDS [INTERVAL_MICROSECONDS]", 64) }
let json = JSONEncoder()
json.outputFormatting = [.sortedKeys]
do {
    let status = try AirPodsHID.capture(seconds: seconds, intervalUS: args.count == 2 ? Int(args[1]) : nil) { sample in
        if let data = try? json.encode(sample) {
            FileHandle.standardOutput.write(data + Data([10]))
        }
    }
    FileHandle.standardError.write(try json.encode(status) + Data([10]))
    exit(status.contains(where: { $0.decoded > 0 }) ? 0 : 2)
} catch { fail(String(describing: error), 1) }
