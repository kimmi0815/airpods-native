/// Matches services 11 and 12 from one capture by exact device time.
/// Use a fresh instance after reconnecting. Order must increase within each service,
/// but the two services may arrive in different batches and in either order.
public struct IMUPairer {
    public struct Sample {
        public let acceleration: MotionReport
        public let gyroscope: MotionReport
        public var sensorTicks: UInt64 { acceleration.sensorTicks }
        /// Distance to the previous pair, even across a segment boundary.
        public let deltaUS: UInt64?
        /// One-based, or nil when the caller has not selected a gap threshold.
        public let segment: Int?
    }

    public struct Summary: Encodable {
        public fileprivate(set) var accelSamples = 0
        public fileprivate(set) var gyroSamples = 0
        public fileprivate(set) var pairs = 0
        public fileprivate(set) var largestDeltaUS: UInt64?
        public let maxGapUS: UInt64?
        public fileprivate(set) var segments: Int?
        public fileprivate(set) var longestSegmentUS: UInt64?
    }

    public enum PairingError: Error, Equatable {
        case inconsistentWireSample
        case nonIncreasingTicks(MotionChannel)
        case pendingLimitExceeded
    }

    public private(set) var summary: Summary
    private var lastAccel: UInt64?
    private var lastGyro: UInt64?
    private var lastPair: UInt64?
    private var segmentStart: UInt64 = 0
    private var pending = [MotionReport]()

    /// A delta strictly greater than maxGapUS starts a new segment.
    /// No rate is inferred from the requested subscription or host arrival clock.
    public init(maxGapUS: UInt64? = nil) {
        summary = Summary(maxGapUS: maxGapUS, segments: maxGapUS == nil ? nil : 0)
    }

    /// Returns a pair as soon as its second report arrives. Fails before discarding
    /// a possible match if one service gets more than 1,024 reports ahead.
    public mutating func append(_ report: MotionReport) throws -> Sample? {
        guard report.matchesWireSample else { throw PairingError.inconsistentWireSample }
        let ticks = report.sensorTicks
        let isAccel = report.channel == .accelerometer
        if let previous = isAccel ? lastAccel : lastGyro, ticks <= previous {
            throw PairingError.nonIncreasingTicks(report.channel)
        }
        if pending.first?.channel == report.channel && pending.count >= 1024 {
            throw PairingError.pendingLimitExceeded
        }
        if isAccel {
            lastAccel = ticks
            summary.accelSamples += 1
        } else {
            lastGyro = ticks
            summary.gyroSamples += 1
        }

        // Only the leading service needs a queue. Once the other clock passes
        // a tick, that tick can no longer have a match in this capture.
        if let head = pending.first, head.channel != report.channel {
            let skipped = pending.prefix { $0.sensorTicks < ticks }.count
            pending.removeFirst(skipped)
            if let other = pending.first {
                guard other.sensorTicks == ticks else { return nil }
                pending.removeFirst()
                return matched(acceleration: isAccel ? report : other, gyroscope: isAccel ? other : report)
            }
        }
        pending.append(report)
        return nil
    }

    private mutating func matched(acceleration: MotionReport, gyroscope: MotionReport) -> Sample {
        let ticks = acceleration.sensorTicks
        let delta = lastPair.map { ticks - $0 }
        if let delta {
            summary.largestDeltaUS = max(summary.largestDeltaUS ?? 0, delta)
        }
        if let limit = summary.maxGapUS {
            if lastPair == nil || (delta ?? 0) > limit {
                segmentStart = ticks
                summary.segments? += 1
            }
            summary.longestSegmentUS = max(summary.longestSegmentUS ?? 0, ticks - segmentStart)
        }
        lastPair = ticks
        summary.pairs += 1
        return Sample(acceleration: acceleration, gyroscope: gyroscope, deltaUS: delta, segment: summary.segments)
    }
}
