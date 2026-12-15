import XCTest
@testable import PodSensors

final class RecordingTests: XCTestCase {
    let header: [UInt8] = [4,0,4,0,23,0,0,0,16,0]
    // Synthetic little-endian report. No hardware or recorded captures required.
    let payload: [UInt8] = [
        1, 42,0,0,0, 0,0,0,0, 0,0,0,0,
        0xc4,0x09,0,0, 0, 0x34,0x12, 0x10,0x27,0,0,0,0,0,0
    ]

    func frame(service: UInt8, bytes: [UInt8]) -> Data {
        let nested = [8, service, 26, UInt8(bytes.count)] + bytes
        let body = [58, UInt8(nested.count)] + nested
        return Data(header + [UInt8(body.count),0] + body)
    }

    func testArbitraryFragmentationAndConcatenation() {
        let stream = Data([9,8,7]) + frame(service: 11, bytes: payload) + frame(service: 12, bytes: payload)
        for split in 0...stream.count {
            var decoder = WXStream()
            let first = decoder.append(stream.prefix(split), at: 1)
            let rows = first + decoder.append(stream.dropFirst(split), at: 2)
            XCTAssertEqual(rows.map(\.channel), [.accelerometer, .gyroscope])
            XCTAssertEqual(rows.first?.sensorTicks, 10000)
            XCTAssertEqual(rows.first?.x, 42)
            XCTAssertEqual(rows.first?.counter16, 0x1234)
            XCTAssertEqual(rows.first?.reportedTemperatureCelsius, 25.0)
            XCTAssertNil(rows.first?.locationID)
            let d = decoder.diagnostics
            XCTAssertEqual(d.accepted, ["11": 1, "12": 1])
            XCTAssertEqual(d.frameBytes, stream.count - 3)
            XCTAssertEqual(d.inputBytes, stream.count)
            XCTAssertEqual(d.bufferedBytes, 0)
            XCTAssertEqual(d.frames, 2)
        }
    }

    func testRejectUnmappedServicesAndInvalidSamples() {
        var decoder = WXStream()
        for f in [frame(service: 17, bytes: payload), frame(service: 11, bytes: Array(payload.dropLast())),
                  frame(service: 12, bytes: [1] + Array(repeating: 0, count: 27))] {
            XCTAssertTrue(decoder.append(f, at: 3).isEmpty)
        }
        XCTAssertEqual(decoder.diagnostics.invalidFormat, 1)
        XCTAssertEqual(decoder.diagnostics.zeroTicks, 1)
        XCTAssertEqual(decoder.diagnostics.otherServices, 1)
        XCTAssertEqual(decoder.diagnostics.reports, 3)
        XCTAssertTrue(decoder.diagnostics.accepted.isEmpty)
    }

    func testDecoderSeparatesACKsMalformedDataAndRepeatedPayloads() {
        var decoder = WXStream()
        let acks = Data(header + [8,0,74,2,8,11,98,2,8,12])
        let broken = Data(header + [2,0,58,127])
        let repeated = Data(header + [64,0,58,62,8,11,26,28] + payload + [26,28] + payload)
        XCTAssertEqual(decoder.append(acks + broken + repeated, at: 2).count, 1)
        let d = decoder.diagnostics
        XCTAssertEqual(d.startACK, ["11": 1])
        XCTAssertEqual(d.commandACK, ["12": 1])
        XCTAssertEqual(d.malformedFrames, 1)
        XCTAssertEqual(d.reportEnvelopes, 1)
        XCTAssertEqual(d.reportPayloads, 2)
        XCTAssertEqual(d.reports, 1)
        XCTAssertEqual(d.accepted, ["11": 1])
    }

    func testArchiveRejectsMismatchAndEmptyFile() throws {
        let r = try XCTUnwrap(MotionReport(bytes: payload, channel: .accelerometer, locationID: nil, uptime: 12))
        let encoded = try JSONEncoder().encode(r)
        let recording = try NativeIMURecording(data: encoded + Data([10]) + encoded)
        XCTAssertEqual(recording.records.count, 2)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String:Any])
        object["x"] = -42
        let changed = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try NativeIMURecording(data: changed))
        XCTAssertThrowsError(try NativeIMURecording(data: Data()))
    }
}
