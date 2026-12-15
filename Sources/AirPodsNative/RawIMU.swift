import Foundation
import ClassicProbe
import PodSensors

/// Synchronous capture from RTBuddy services 11 and 12. Call on the main thread.
public enum RawIMU {
    public enum Rate: UInt32 { case hz50 = 20000, hz200 = 5000, hz250 = 4000, hz400 = 2500, hz800 = 1250 }

    public enum Selection: String {
        case both, accel, gyro
        public var services: [SensorDataWX.Service] {
            switch self {
            case .both: return [.acceleration, .rotation]
            case .accel: return [.acceleration]
            case .gyro: return [.rotation]
            }
        }
    }

    /// Reconnecting briefly interrupts normal Bluetooth audio. Applications that reconnect
    /// must capture the user's default routes before calling and restore them on return.
    public static func capture(pairedAddress: String, seconds: Double, rate: Rate = .hz200,
                               selection: Selection = .both, gyroRate: Rate? = nil, reconnect: Bool = false, waitForMotionBeforeAudio: Bool = false, onAudio: ((UplinkFrame) -> Void)? = nil,
                               onReport: @escaping (MotionReport) -> Void) -> [String: Any] {
        run(pairedAddress: pairedAddress, seconds: seconds, rate: rate, selection: selection, gyroRate: gyroRate,
            reconnect: reconnect, shouldStop: nil, waitForMotionBeforeAudio: waitForMotionBeforeAudio,
            onAudio: onAudio, onReport: onReport)
    }

    /// Runs on the main thread until cancellation or transport failure. Callbacks are synchronous.
    /// Use stream-imu.sh for automatic snapshot, restoration and verification of CoreAudio routes.
    public static func stream(pairedAddress: String, rate: Rate = .hz400, selection: Selection = .both,
                              gyroRate: Rate = .hz200, reconnect: Bool = true,
                              shouldStop: @escaping () -> Bool,
                              onReport: @escaping (MotionReport) -> Void) -> [String: Any] {
        run(pairedAddress: pairedAddress, seconds: 0, rate: rate, selection: selection, gyroRate: gyroRate,
            reconnect: reconnect, shouldStop: shouldStop, waitForMotionBeforeAudio: false,
            onAudio: nil, onReport: onReport)
    }

    private static func run(pairedAddress: String, seconds: Double, rate: Rate, selection: Selection,
                            gyroRate: Rate?, reconnect: Bool, shouldStop: (() -> Bool)?,
                            waitForMotionBeforeAudio: Bool, onAudio: ((UplinkFrame) -> Void)?,
                            onReport: @escaping (MotionReport) -> Void) -> [String: Any] {
        let sequence = UInt32.random(in: 8001...15995)
        let services = selection.services
        func commands(stop: Bool, offset: UInt32) -> [Data] {
            services.enumerated().map { index, service in
                let serviceRate = (service == .rotation ? gyroRate : nil) ?? rate
                return Data(SensorDataWX.subscription(service, intervalUS: stop ? 0 : serviceRate.rawValue,
                                               sequence: sequence + offset + UInt32(index)))
            }
        }
        var audioDecoder = UplinkStream()
        var frames = 0, units = 0
        var decoder = WXStream()
        var aTiming = IMURateMonitor(channel: .accelerometer, rate: rate)
        var gTiming = IMURateMonitor(channel: .gyroscope, rate: gyroRate ?? rate)
        var accel = 0, gyro = 0
        let ready: (() -> Bool)? = waitForMotionBeforeAudio ? {
            (!services.contains(.acceleration) || accel > 0) && (!services.contains(.rotation) || gyro > 0)
        } : nil
        let receive: (Data) -> Void = { data in
            let uptime = ProcessInfo.processInfo.systemUptime
            if let onAudio {
                for frame in audioDecoder.append(data, at: uptime) {
                    frames += 1; units += frame.units.count; onAudio(frame)
                }
            }
            for report in decoder.append(data, at: uptime) {
                switch report.channel {
                case .accelerometer: accel += 1; aTiming.append(report)
                case .gyroscope: gyro += 1; gTiming.append(report)
                }
                onReport(report)
            }
        }
        let starts = commands(stop: false, offset: 0), stops = commands(stop: true, offset: 2)
        var status: [String: Any]
        if let shouldStop {
            status = PSStreamPairedIMU(pairedAddress, reconnect, starts, stops, shouldStop, receive)
        } else {
            status = PSCapturePairedStreamsWhenReady(pairedAddress, reconnect, seconds, starts, stops,
                                                     onAudio != nil, ready, receive)
        }
        if onAudio != nil { status["frames"] = frames; status["accessUnits"] = units }
        status["requestedServices"] = services.map(\.rawValue)
        status["serviceIntervalsUS"] = Dictionary(uniqueKeysWithValues: services.map { service in
            (String(service.rawValue), ((service == .rotation ? gyroRate : nil) ?? rate).rawValue)
        })
        status["requestedIntervalUS"] = rate.rawValue
        status["accelSamples"] = accel
        status["gyroSamples"] = gyro
        if let data = try? JSONEncoder().encode(decoder.diagnostics) {
            status["wxDecoder"] = try? JSONSerialization.jsonObject(with: data)
        }
        let timing = Dictionary(uniqueKeysWithValues: services.map {
            (String($0.rawValue), $0 == .acceleration ? aTiming.summary : gTiming.summary)
        })
        if let data = try? JSONEncoder().encode(timing) {
            status["deliveryTiming"] = try? JSONSerialization.jsonObject(with: data)
        }
        return status
    }
}
