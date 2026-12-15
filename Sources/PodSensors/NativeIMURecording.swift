import Foundation

extension MotionReport {
    var matchesWireSample: Bool {
        guard sensorTicks > 0, receivedUptime.isFinite,
              let decoded = MotionReport(bytes: Array(report), channel: channel,
                                         locationID: locationID, uptime: receivedUptime) else { return false }
        return decoded.x == x && decoded.y == y && decoded.z == z && decoded.sensorTicks == sensorTicks
    }
}

/// A single capture. The wire copy is authoritative; reject damaged or mismatched NDJSON.
public struct NativeIMURecording {
    public enum LoadError: Error { case noSamples, inconsistentWireSample(Int) }
    public let records: [MotionReport]

    public init(data: Data) throws {
        let decoder = JSONDecoder()
        var records = [MotionReport]()
        for (index, line) in data.split(separator: 10).enumerated() {
            let r = try decoder.decode(MotionReport.self, from: Data(line))
            guard r.matchesWireSample else {
                throw LoadError.inconsistentWireSample(index + 1)
            }
            records.append(r)
        }
        guard !records.isEmpty else { throw LoadError.noSamples }
        self.records = records
    }
}
