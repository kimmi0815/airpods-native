import XCTest
import AirPodsNative
import PodSensors

final class RateMonitorTests: XCTestCase {
    func testRateMonitorNeedsFreshDataAtTheRequestedCadence() {
        var meter = IMURateMonitor(channel: .accelerometer, rate: .hz400)
        func feed(_ tick: UInt64, _ arrival: Double) {
            var bytes = [UInt8](repeating: 0, count: 28)
            bytes[0] = 1
            withUnsafeBytes(of: tick.littleEndian) { bytes.replaceSubrange(20..<28, with: $0) }
            meter.append(MotionReport(bytes: bytes, channel: .accelerometer, locationID: nil, uptime: arrival)!)
        }
        for i in 0...120 { feed(1 + UInt64(i) * 10000, 1) }
        XCTAssertFalse(meter.isReady(at: 1))
        XCTAssertEqual(meter.summary.outOfRangeIntervals, 120)
        for i in 1...480 { feed(1200001 + UInt64(i) * 2500, 1 + Double(i)/400) }
        XCTAssertTrue(meter.isReady(at: 2.20))
        XCTAssertFalse(meter.isReady(at: 2.36))
        feed(2405001, 2.21)
        XCTAssertFalse(meter.isReady(at: 2.21))
        XCTAssertEqual(meter.summary.longestRunUS, 1200000)
        XCTAssertEqual(meter.summary.largestGapUS, 10000)
        feed(1, 2.22)
        XCTAssertEqual(meter.summary.invalidClockSteps, 1)
        XCTAssertEqual(meter.summary.reports, 603)
        for i in 0...400 { feed(1 + UInt64(i) * 3000, 3 + Double(i)*0.003) }
        XCTAssertEqual(meter.summary.currentRunUS, 1200000)
        XCTAssertFalse(meter.isReady(at: 4.20))
    }
}
