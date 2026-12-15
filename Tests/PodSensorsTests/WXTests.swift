import XCTest
@testable import PodSensors

final class WXTests: XCTestCase {
    let prefix: [UInt8] = [4,0,4,0,23,0,0,0,16,0]
    func testSubscribeAndStop() {
        XCTAssertEqual(SensorDataWX.subscription(.acceleration, intervalUS: 10_000, sequence: 128),
                       prefix + [16,0,8,128,1,66,11,8,11,16,2,26,5,1,16,39,0,0])
        XCTAssertEqual(SensorDataWX.subscription(.rotation, intervalUS: 0, sequence: 1).suffix(4), [0,0,0,0])
    }
    func testStartAckFromA3063ReferenceTraceCarriesNoSample() throws {
        // RX SDUs in the independently captured hr-enable-clean.pcapng, LibrePods PR 702.
        for (sequence, service): (UInt8, UInt8) in [(10,14), (11,19)] {
            let frame = prefix + [8,0,8,sequence,16,1,74,2,8,service]
            let messages = try SensorDataWX.messages(in: frame)
            XCTAssertEqual(messages.count, 1)
            guard case let .startAcknowledgment(id) = messages.first else { return XCTFail("missing start ACK") }
            XCTAssertEqual(id, UInt64(service))
            XCTAssertTrue(try SensorDataWX.reports(in: frame).isEmpty)
        }
    }

    func testDescriptorDiscovery() throws {
        XCTAssertEqual(SensorDataWX.requestDescriptors(sequence: 1), prefix + [4,0,8,1,34,0])
        let body: [UInt8] = [42, 7, 8,11,18,3,5,32,9, 98,2,8,11]
        let messages = try SensorDataWX.messages(in: prefix + [UInt8(body.count),0] + body)
        XCTAssertEqual(messages.count, 2)
        guard case let .descriptor(service, bytes) = messages[0],
              case let .commandAcknowledgment(ack) = messages[1] else { return XCTFail("unexpected message") }
        XCTAssertEqual(service, 11)
        XCTAssertEqual(bytes, [5,32,9])
        XCTAssertEqual(ack, 11)
    }

    func testDecodeAndValidateSize() throws {
        let report: [UInt8] = [1] + [UInt8](repeating: 0, count: 27)
        let nested: [UInt8] = [8,12,26,28] + report
        let body = [UInt8(58), UInt8(nested.count)] + nested
        let frame = prefix + [UInt8(body.count),0] + body
        let parsed = try XCTUnwrap(SensorDataWX.reports(in: frame).first)
        XCTAssertEqual(parsed.motion(uptime: 1)?.channel, .gyroscope)
        XCTAssertThrowsError(try SensorDataWX.reports(in: Array(frame.dropLast())))
        XCTAssertThrowsError(try SensorDataWX.reports(in: prefix + [2,0,58,127]))
        XCTAssertTrue(try SensorDataWX.reports(in: [4,0,4,0,6]).isEmpty)
    }
}
