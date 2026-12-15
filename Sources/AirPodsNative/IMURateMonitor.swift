import PodSensors

/// One requested service, one connection. Feed reports in arrival order.
/// A run is a sequence of device intervals in [0.5, 1.5] × the requested period.
/// This tests delivered timing, not sensor bandwidth or the cause of missing reports.
public struct IMURateMonitor {
    public struct Summary: Encodable {
        public let periodUS: UInt64
        public fileprivate(set) var reports = 0
        public fileprivate(set) var invalidClockSteps = 0
        public fileprivate(set) var outOfRangeIntervals = 0
        public fileprivate(set) var longestRunUS: UInt64 = 0
        public fileprivate(set) var currentRunUS: UInt64 = 0
        public fileprivate(set) var currentIntervals = 0
        public fileprivate(set) var largestGapUS: UInt64 = 0
        public fileprivate(set) var lastArrival: Double?
    }

    public private(set) var summary: Summary
    public let channel: MotionChannel
    private var previous: UInt64?

    public init(channel: MotionChannel, rate: RawIMU.Rate) {
        self.channel = channel
        summary = Summary(periodUS: UInt64(rate.rawValue))
    }

    /// Use ProcessInfo.processInfo.systemUptime for live checks, including during silence.
    /// Require at least 90% of the requested average rate across the current run.
    public func isReady(at uptime: Double, minimumRunUS: UInt64 = 1_200_000,
                        maximumAge: Double = 0.15) -> Bool {
        guard let last = summary.lastArrival, uptime.isFinite, maximumAge.isFinite,
              maximumAge >= 0, uptime >= last, uptime - last <= maximumAge,
              summary.currentRunUS >= minimumRunUS, summary.currentRunUS > 0 else { return false }
        return Double(summary.currentIntervals) * Double(summary.periodUS) >= 0.9 * Double(summary.currentRunUS)
    }

    public mutating func append(_ sample: MotionReport) {
        guard sample.channel == channel else { return }
        summary.reports += 1
        let ticks = sample.sensorTicks, arrival = sample.receivedUptime
        guard ticks > 0, arrival.isFinite, ticks > (previous ?? 0),
              arrival >= (summary.lastArrival ?? -Double.infinity) else {
            summary.invalidClockSteps += 1
            summary.currentRunUS = 0
            summary.currentIntervals = 0
            previous = nil
            summary.lastArrival = nil
            return
        }
        defer { previous = ticks; summary.lastArrival = arrival }
        guard let prior = previous else { return }
        let gap = ticks - prior
        summary.largestGapUS = max(summary.largestGapUS, gap)
        let period = summary.periodUS
        guard gap >= period / 2, gap <= 3 * period / 2 else {
            summary.outOfRangeIntervals += 1
            summary.currentRunUS = 0
            summary.currentIntervals = 0
            return
        }
        summary.currentRunUS += gap
        summary.currentIntervals += 1
        summary.longestRunUS = max(summary.longestRunUS, summary.currentRunUS)
    }
}
