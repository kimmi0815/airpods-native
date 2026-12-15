import XCTest
import PodSensors
import AirPodsNative
import ClassicProbe

final class SelectionTests: XCTestCase {
    func testSelectionMapsToExpectedServiceIDs() {
        XCTAssertEqual(RawIMU.Selection.both.services.map(\.rawValue), [11, 12])
        XCTAssertEqual(RawIMU.Selection.accel.services.map(\.rawValue), [11])
        XCTAssertEqual(RawIMU.Selection.gyro.services.map(\.rawValue), [12])
    }

    func testGateRequiresBothAudioAndAMotionService() {
        for audio in [true, false] {
            let result = PSCapturePairedStreamsWhenReady("", false, 1, [], [], audio, { true }) { _ in
                XCTFail("An invalid motion gate reached a data callback")
            }
            XCTAssertEqual(result["stage"] as? String, "invalidArguments")
        }
    }

    func testRejectInvalidPairsBeforeOpeningBluetooth() {
        func packet(_ service: SensorDataWX.Service, _ period: UInt32) -> Data {
            Data(SensorDataWX.subscription(service, intervalUS: period, sequence: 9000))
        }
        let start = packet(.acceleration, 2500), stop = packet(.acceleration, 0)
        for (starts, stops) in [([start], [packet(.rotation, 0)]), ([start,start], [stop,stop]),
                                ([start], [start]), ([Data([1])], [stop])] {
            let result = PSCapturePairedStreams("", false, 1, starts, stops, false) { _ in
                XCTFail("Invalid request produced data")
            }
            XCTAssertEqual(result["stage"] as? String, "invalidSubscription")
        }
    }
}
