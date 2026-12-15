/// Associates a gyroscope sample with a simultaneous accelerometer sample or the
/// two original accelerometer samples enclosing it. No interpolation or extrapolation.
/// Start a fresh instance for each connection. Times must increase within each service.
public struct IMUBracketer {
    public struct Sample {
        public let gyroscope: MotionReport
        public let before: MotionReport
        public let after: MotionReport
        public var exact: Bool { before.sensorTicks == after.sensorTicks }
        public var lagUS: UInt64 { gyroscope.sensorTicks - before.sensorTicks }
        public var leadUS: UInt64 { after.sensorTicks - gyroscope.sensorTicks }
    }

    public struct Summary: Encodable {
        public let maxSpanUS: UInt64
        public fileprivate(set) var accelSamples = 0
        public fileprivate(set) var gyroSamples = 0
        public fileprivate(set) var exact = 0
        public fileprivate(set) var bracketed = 0
        public fileprivate(set) var noPredecessor = 0
        public fileprivate(set) var spanExceeded = 0
        /// At EOF these gyros have no subsequent accelerometer report.
        public fileprivate(set) var pending = 0
    }

    public private(set) var summary: Summary
    private var accelerations = [MotionReport]()
    private var rotations = [MotionReport]()
    private var lastAccel: UInt64?
    private var lastGyro: UInt64?

    /// maxSpanUS limits the entire gap between the two accelerations. Zero permits exact matches only.
    public init(maxSpanUS: UInt64) {
        summary = Summary(maxSpanUS: maxSpanUS)
    }

    /// A newly received acceleration can resolve several buffered gyro samples.
    public mutating func append(_ report: MotionReport) throws -> [Sample] {
        typealias Failure = IMUPairer.PairingError
        guard report.matchesWireSample else { throw Failure.inconsistentWireSample }
        let accel = report.channel == .accelerometer
        if let last = accel ? lastAccel : lastGyro, report.sensorTicks <= last {
            throw Failure.nonIncreasingTicks(report.channel)
        }
        guard (accel ? accelerations.count : rotations.count) < 1024 else {
            throw Failure.pendingLimitExceeded
        }
        if accel {
            lastAccel = report.sensorTicks
            summary.accelSamples += 1
            accelerations.append(report)
        } else {
            lastGyro = report.sensorTicks
            summary.gyroSamples += 1
            rotations.append(report)
        }
        var output = [Sample]()
        while let g = rotations.first, let end = accelerations.last, end.sensorTicks >= g.sensorTicks {
            // Retain the last predecessor for subsequent faster gyro samples.
            let lower = accelerations.prefix { $0.sensorTicks <= g.sensorTicks }.count
            if lower > 1 { accelerations.removeFirst(lower - 1) }
            rotations.removeFirst()
            if lower == 0 {
                summary.noPredecessor += 1
                continue
            }
            let a = accelerations[0]
            if a.sensorTicks == g.sensorTicks {
                summary.exact += 1
                output.append(Sample(gyroscope: g, before: a, after: a))
            } else {
                let b = accelerations[1]
                if b.sensorTicks - a.sensorTicks <= summary.maxSpanUS {
                    summary.bracketed += 1
                    output.append(Sample(gyroscope: g, before: a, after: b))
                } else {
                    summary.spanExceeded += 1
                }
            }
        }
        // Even without the successor, all but the last predecessor can be discarded.
        if !rotations.isEmpty && accelerations.count > 1 {
            accelerations.removeFirst(accelerations.count - 1)
        }
        summary.pending = rotations.count
        return output
    }
}
