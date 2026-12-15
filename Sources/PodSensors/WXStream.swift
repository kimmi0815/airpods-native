import Foundation

/// Extract complete WX frames from a byte stream. Only subscribed 11/12 reports
/// with the known report ID, length and nonzero device timestamp are emitted.
public struct WXStream {
    /// Counts at the application boundary only. ACKs don't establish sample rate.
    public struct Diagnostics: Encodable {
        public fileprivate(set) var inputBytes = 0, frameBytes = 0, frames = 0, malformedFrames = 0
        public fileprivate(set) var bufferedBytes = 0
        public fileprivate(set) var reportEnvelopes = 0, reportPayloads = 0, reports = 0
        public fileprivate(set) var otherServices = 0, invalidFormat = 0, zeroTicks = 0
        public fileprivate(set) var startACK = [String: Int](), commandACK = [String: Int]()
        public fileprivate(set) var accepted = [String: Int]()
    }
    public private(set) var diagnostics = Diagnostics()
    private var buffer = Data()
    private static let marker = Data([4,0,4,0,23,0,0,0,16,0])
    public init() {}
    public mutating func append(_ chunk: Data, at uptime: Double) -> [MotionReport] {
        diagnostics.inputBytes += chunk.count
        defer { diagnostics.bufferedBytes = buffer.count }
        buffer.append(chunk)
        var records = [MotionReport]()
        while let range = buffer.range(of: Self.marker) {
            buffer.removeSubrange(buffer.startIndex..<range.lowerBound)
            guard buffer.count >= 12 else { return records }
            let i = buffer.startIndex
            let length = 12 + Int(buffer[i+10]) + 256 * Int(buffer[i+11])
            guard buffer.count >= length else { return records }
            diagnostics.frames += 1
            diagnostics.frameBytes += length
            var fields = SensorDataWX.ReportFields()
            do {
                let messages = try SensorDataWX.messages(in: Array(buffer.prefix(length)), reportFields: &fields)
                diagnostics.reportEnvelopes += fields.envelopes
                diagnostics.reportPayloads += fields.payloads
                for message in messages {
                    switch message {
                    case let .report(report):
                        diagnostics.reports += 1
                        guard report.service == 11 || report.service == 12 else {
                            diagnostics.otherServices += 1
                            continue
                        }
                        guard let motion = report.motion(uptime: uptime) else {
                            diagnostics.invalidFormat += 1
                            continue
                        }
                        guard motion.sensorTicks != 0 else { diagnostics.zeroTicks += 1; continue }
                        diagnostics.accepted[String(report.service), default: 0] += 1
                        records.append(motion)
                    case let .startAcknowledgment(service):
                        diagnostics.startACK[String(service), default: 0] += 1
                    case let .commandAcknowledgment(service):
                        diagnostics.commandACK[String(service), default: 0] += 1
                    case .descriptor: break
                    }
                }
            } catch {
                diagnostics.malformedFrames += 1
            }
            buffer.removeFirst(length)
        }
        buffer = Data(buffer.suffix(Self.marker.count - 1))
        return records
    }
}
