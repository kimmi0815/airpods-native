import XCTest
@testable import PodSensors

final class UplinkTests: XCTestCase {
    func testFragmentedAudioFramesAndInvalidLength() {
        let prefix: [UInt8] = [4,0,4,0,88,0,1,0]
        let payload: [UInt8] = Array(repeating: 0, count: 12) + [1,2,0,0,2,9,8, 3,0,0,0,1,6]
        let frame = Data(prefix + [UInt8(payload.count),0] + payload)
        var stream = UplinkStream()
        XCTAssertTrue(stream.append(frame.prefix(19), at: 1).isEmpty)
        let frames = stream.append(frame.dropFirst(19) + frame, at: 2)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames.first?.units.map(\.stamp), [513,3])
        XCTAssertEqual(frames.first?.units.map(\.payload), [Data([9,8]),Data([6])])
        XCTAssertNil(UplinkFrame(frame: Data(frame.dropLast()), receivedUptime: 3))
        var broken = frame; broken[26] = 250
        XCTAssertNil(UplinkFrame(frame: broken, receivedUptime: 4))
    }
}
