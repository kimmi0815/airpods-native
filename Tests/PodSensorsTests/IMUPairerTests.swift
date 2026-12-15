import XCTest
import PodSensors

final class IMUPairerTests: XCTestCase {
    private func report(_ channel: MotionChannel, _ tick: UInt64, host: Double = 1) -> MotionReport {
        var bytes = [UInt8](repeating: 0, count: 28)
        bytes[0] = 1
        bytes[1] = UInt8(channel.rawValue)
        withUnsafeBytes(of: tick.littleEndian) { bytes.replaceSubrange(20..<28, with: $0) }
        return MotionReport(bytes: bytes, channel: channel, locationID: nil, uptime: host)!
    }

    func testBracketsResolveBatchesButNeverCrossLongGapsOrExtrapolate() throws {
        let rows = [
            report(.gyroscope, 1), report(.accelerometer, 2),
            report(.gyroscope, 3), report(.gyroscope, 4), report(.gyroscope, 5),
            report(.accelerometer, 5), report(.accelerometer, 10),
            report(.gyroscope, 8), report(.gyroscope, 10), report(.gyroscope, 11)
        ]
        var matcher = IMUBracketer(maxSpanUS: 3)
        let matches = try rows.flatMap { try matcher.append($0) }
        XCTAssertEqual(matches.map(\.lagUS), [1, 2, 0, 0])
        XCTAssertEqual(matches.map(\.leadUS), [2, 1, 0, 0])
        XCTAssertEqual(matches.map(\.exact), [false, false, true, true])
        XCTAssertEqual(matcher.summary.exact, 2)
        XCTAssertEqual(matcher.summary.bracketed, 2)
        XCTAssertEqual(matcher.summary.noPredecessor, 1)
        XCTAssertEqual(matcher.summary.spanExceeded, 1)
        XCTAssertEqual(matcher.summary.pending, 1)
        XCTAssertThrowsError(try matcher.append(report(.gyroscope, 11)))
        XCTAssertThrowsError(try matcher.append(report(.accelerometer, 0)))
    }

    func testBracketerRetainsLatestPredecessorAndBoundsMemory() throws {
        var matcher = IMUBracketer(maxSpanUS: 2)
        for tick in 1...1024 {
            XCTAssertTrue(try matcher.append(report(.accelerometer, UInt64(tick))).isEmpty)
        }
        XCTAssertThrowsError(try matcher.append(report(.accelerometer, 1026)))
        XCTAssertTrue(try matcher.append(report(.gyroscope, 1025)).isEmpty)
        let match = try XCTUnwrap(matcher.append(report(.accelerometer, 1026)).first)
        XCTAssertEqual(match.before.sensorTicks, 1024)
        XCTAssertEqual(match.after.sensorTicks, 1026)
        XCTAssertEqual(matcher.summary.pending, 0)
    }

    func testBatchedArrivalInBothDirectionsAndUnequalRates() throws {
        let rows = [
            report(.accelerometer, 1), report(.accelerometer, 3), report(.accelerometer, 4),
            report(.gyroscope, 2), report(.gyroscope, 3, host: 2), report(.gyroscope, 5),
            report(.gyroscope, 6), report(.accelerometer, 5), report(.accelerometer, 6),
            report(.accelerometer, 9)
        ]
        var pairer = IMUPairer()
        let pairs = try rows.compactMap { try pairer.append($0) }
        XCTAssertEqual(pairs.map(\.sensorTicks), [3, 5, 6])
        XCTAssertEqual(pairs.map(\.deltaUS), [nil, 2, 1])
        XCTAssertEqual(pairs.first?.acceleration.receivedUptime, 1)
        XCTAssertEqual(pairs.first?.gyroscope.receivedUptime, 2)
        XCTAssertTrue(pairs.allSatisfy { $0.acceleration.x == 115 && $0.gyroscope.x == 122 })
        XCTAssertEqual(pairer.summary.accelSamples, 6)
        XCTAssertEqual(pairer.summary.gyroSamples, 4)
        XCTAssertEqual(pairer.summary.pairs, 3)
        XCTAssertNil(pairer.summary.segments)
        XCTAssertNil(pairer.summary.longestSegmentUS)
    }

    func testExactIntegerComparisonAndGapBoundary() throws {
        let origin = UInt64.max - 50
        var pairer = IMUPairer(maxGapUS: 10)
        XCTAssertNil(try pairer.append(report(.accelerometer, origin)))
        XCTAssertNil(try pairer.append(report(.gyroscope, origin + 1)))
        var pairs = [IMUPairer.Sample]()
        for tick in [origin + 2, origin + 12, origin + 23, origin + 33, origin + 40, UInt64.max] {
            XCTAssertNil(try pairer.append(report(.gyroscope, tick)))
            pairs.append(try XCTUnwrap(pairer.append(report(.accelerometer, tick))))
        }
        XCTAssertEqual(pairs.map(\.segment), [1, 1, 2, 2, 2, 2])
        XCTAssertEqual(pairer.summary.segments, 2)
        XCTAssertEqual(pairer.summary.largestDeltaUS, 11)
        XCTAssertEqual(pairer.summary.longestSegmentUS, 27)
    }

    func testRejectsClockResetDuplicateAndMismatchedWireCopy() throws {
        var pairer = IMUPairer()
        let first = report(.accelerometer, 100)
        XCTAssertNil(try pairer.append(first))
        for tick: UInt64 in [100, 99] {
            XCTAssertThrowsError(try pairer.append(report(.accelerometer, tick))) {
                XCTAssertEqual($0 as? IMUPairer.PairingError, .nonIncreasingTicks(.accelerometer))
            }
        }
        let gyro = report(.gyroscope, 100)
        let encoded = try JSONEncoder().encode(gyro)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["x"] = 0
        let damaged = try JSONDecoder().decode(MotionReport.self, from: JSONSerialization.data(withJSONObject: json))
        for invalid in [damaged, report(.gyroscope, 0), report(.gyroscope, 100, host: .nan)] {
            XCTAssertThrowsError(try pairer.append(invalid)) {
                XCTAssertEqual($0 as? IMUPairer.PairingError, .inconsistentWireSample)
            }
        }
        XCTAssertEqual(try pairer.append(gyro)?.sensorTicks, 100)
        XCTAssertEqual(pairer.summary.accelSamples, 1)
        XCTAssertEqual(pairer.summary.gyroSamples, 1)
    }

    func testBoundedBufferDoesNotSilentlyLoseMatches() throws {
        var pairer = IMUPairer()
        for tick in 1...1024 {
            XCTAssertNil(try pairer.append(report(.gyroscope, UInt64(tick))))
        }
        XCTAssertThrowsError(try pairer.append(report(.gyroscope, 1025))) {
            XCTAssertEqual($0 as? IMUPairer.PairingError, .pendingLimitExceeded)
        }
        XCTAssertEqual(try pairer.append(report(.accelerometer, 1))?.sensorTicks, 1)
        XCTAssertEqual(try pairer.append(report(.accelerometer, 1024))?.sensorTicks, 1024)
        XCTAssertNil(try pairer.append(report(.gyroscope, 1025)))
    }
}
