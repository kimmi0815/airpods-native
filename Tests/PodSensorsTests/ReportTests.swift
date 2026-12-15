import XCTest
@testable import PodSensors

final class ReportTests: XCTestCase {
    func testSignedAxesAndTimestamp() throws {
        var data = [UInt8](repeating: 0, count: 28)
        data[0] = 1
        data.replaceSubrange(1...4, with: [255,255,255,255])
        data[8] = 128
        data[9] = 23
        data.replaceSubrange(13...16, with: [0x83, 0xff, 0xff, 0xff])
        data[27] = 1
        let report = try XCTUnwrap(MotionReport(bytes: data, channel: .accelerometer, locationID: nil, uptime: 0))
        XCTAssertEqual(report.reportedTemperatureCelsius, -1.25)
        XCTAssertEqual(report.x, -1)
        XCTAssertEqual(report.y, .min)
        XCTAssertEqual(report.z, 23)
        XCTAssertEqual(report.sensorTicks, 1 << 56)
        XCTAssertNil(MotionReport(bytes: Array(data.dropLast()), channel: .accelerometer, locationID: nil, uptime: 0))
        data[0] = 2
        XCTAssertNil(MotionReport(bytes: data, channel: .gyroscope, locationID: nil, uptime: 0))
    }
}
