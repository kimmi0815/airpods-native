import CoreMotion
import Foundation

public struct HeadMotion: Codable {
    public let timestamp: TimeInterval
    public let location: Int
    public let accelerationG, rotationRadiansPerSecond: [Double]
}
public struct HeadMotionStatus: Codable {
    public var available = false
    public var authorization = 0
    public var frames = 0
    public var firstTime: Double?
    public var lastTime: Double?
    public var error: String?
}
public enum AirPodsCoreMotion {
    /// Core Motion selects the active headphone. Cross-check the audio route separately.
    public static func capture(seconds: Double, onSample: @escaping (HeadMotion) -> Void) throws -> HeadMotionStatus {
        guard seconds.isFinite, (0.1...3600).contains(seconds) else { throw MotionCaptureError.invalidDurationOrInterval }
        guard Thread.isMainThread else { throw NSError(domain: "PodSensors.mainThreadRequired", code: 1) }
        let manager = CMHeadphoneMotionManager()
        var status = HeadMotionStatus()
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        manager.startConnectionStatusUpdates()
        defer {
            manager.stopDeviceMotionUpdates()
            manager.stopConnectionStatusUpdates()
        }
        var started = false
        var finished = false
        do {
            // Main-queue delivery and the run loop keep status and callback access serialized.
            var deliver: ((HeadMotion) -> Void)? = onSample
            defer { deliver = nil }
            repeat {
                if manager.isDeviceMotionAvailable && !started {
                    status.available = true
                    started = true
                    manager.startDeviceMotionUpdates(to: .main) { sample, error in
                        guard let deliver else { return }
                        if let error { status.error = error.localizedDescription; finished = true; return }
                        guard let sample else { return }
                        let a = sample.userAcceleration, w = sample.rotationRate
                        status.frames += 1
                        status.firstTime = status.firstTime ?? sample.timestamp
                        status.lastTime = sample.timestamp
                        deliver(HeadMotion(timestamp: sample.timestamp, location: sample.sensorLocation.rawValue,
                                        accelerationG: [a.x,a.y,a.z], rotationRadiansPerSecond: [w.x,w.y,w.z]))
                    }
                }
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
            } while !finished && ProcessInfo.processInfo.systemUptime < deadline
        }
        status.authorization = CMHeadphoneMotionManager.authorizationStatus().rawValue
        return status
    }
}
