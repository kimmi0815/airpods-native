import AirPodsNative
import ClassicProbe
import PodSensors
@testable import PodProbe
import XCTest

final class StreamTests: XCTestCase {
    func testPreCancelledStreamValidatesCommandsWithoutBluetooth() {
        for rate in [RawIMU.Rate.hz50, .hz200, .hz250, .hz400, .hz800] {
            let status = RawIMU.stream(pairedAddress: "", rate: rate, shouldStop: { true }) { _ in XCTFail() }
            XCTAssertEqual(status["stage"] as? String, "stopped")
            XCTAssertEqual(status["reads"] as? Int, 0)
            XCTAssertEqual(status["stopWrites"] as? Int, 0)
            XCTAssertEqual(status["serviceIntervalsUS"] as? [String: UInt32], ["11": rate.rawValue, "12": 5000])
        }
    }

    func testRejectUnsafePacketsBeforeCancellationOrBluetooth() {
        let start = Data(SensorDataWX.subscription(.acceleration, intervalUS: 2500, sequence: 9000))
        let stop = Data(SensorDataWX.subscription(.acceleration, intervalUS: 0, sequence: 9001))
        for (index, value) in [(18, 13), (19, 17), (20, 1), (20, 3), (24, 17)] {
            for changingStart in [true, false] {
                var a = start, b = stop
                if changingStart { a[index] = UInt8(value) } else { b[index] = UInt8(value) }
                let status = PSStreamPairedIMU("", false, [a], [b], { XCTFail(); return true }) { _ in XCTFail() }
                XCTAssertEqual(status["stage"] as? String, "invalidSubscription")
            }
        }
    }

    func testCLIOptions() throws {
        let defaults = try XCTUnwrap(StreamOptions([]))
        XCTAssertEqual(defaults.accel, .hz400)
        XCTAssertEqual(defaults.gyro, .hz200)
        XCTAssertEqual(defaults.sensor, .both)
        XCTAssertFalse(defaults.reconnect)
        let selected = try XCTUnwrap(StreamOptions(["--accel-hz=800", "--gyro-hz=50", "--sensor=gyro", "--reconnect"]))
        XCTAssertEqual(selected.gyro, .hz50)
        XCTAssertEqual(selected.accel, .hz800)
        XCTAssertEqual(selected.sensor, .gyro)
        XCTAssertTrue(selected.reconnect)
        for bad in [["60"], ["--gyro-hz=0"], ["--accel-hz=300"], ["--sensor=all"], ["--sensor=gyro", "--sensor=accel"],
                    ["--reconnect", "--reconnect"], ["--accel-hz=200=400"]] {
            XCTAssertNil(StreamOptions(bad))
        }
    }

    func testNDJSONContainsRawAndDecodedFields() throws {
        var bytes = [UInt8](repeating: 0, count: 28)
        bytes[0] = 1; bytes[13] = 125; bytes[18] = 1; bytes[19] = 2; bytes[20] = 99
        let report = try XCTUnwrap(MotionReport(bytes: bytes, channel: .accelerometer, locationID: nil, uptime: 3))
        let data = try JSONEncoder().encode(StreamRow(report: report))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["counter16"] as? Int, 513)
        XCTAssertEqual(json["reportedTemperatureCelsius"] as? Double, 1.25)
        XCTAssertEqual(json["sensorTicks"] as? Int, 99)
        XCTAssertEqual(json["receivedUptime"] as? Double, 3)
        XCTAssertEqual(try JSONDecoder().decode(MotionReport.self, from: data).report, Data(bytes))
    }
}
