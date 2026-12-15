import AVFoundation
import CoreAudio
import CoreMedia
import Darwin
import Foundation
import PodSensors

private struct CaptureProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct AudioBlock: Encodable {
    let fileFrame: Int64
    let frames: Int
    let rate: Double
    let channels: Int
    let hostStart: Double
    let receivedUptime: Double
}

private func appendLine<T: Encodable>(_ value: T, to file: FileHandle) throws {
    var data = try JSONEncoder().encode(value)
    data.append(10)
    try file.write(contentsOf: data)
}

private func openLog(_ url: URL) throws -> FileHandle {
    try Data().write(to: url, options: .withoutOverwriting)
    return try FileHandle(forWritingTo: url)
}

private final class MicrophoneTrack: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let output = AVCaptureAudioDataOutput()
    let queue = DispatchQueue(label: "airpods-native.pcm")
    let url: URL
    let log: FileHandle
    var pcm: AVAudioFile?
    var failure: Error?
    var frameCount: Int64 = 0

    init(device: AVCaptureDevice, folder: URL, index: Int) throws {
        url = folder.appendingPathComponent("mic-\(index).caf")
        log = try openLog(folder.appendingPathComponent("mic-\(index).ndjson"))
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CaptureProblem("Cannot attach selected AirPods microphone") }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw CaptureProblem("Cannot attach PCM output") }
        session.addOutput(output)
        // Keep the input channel count and sampling frequency. Only specify the PCM representation.
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
                                AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: queue)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard failure == nil else { return }
        let received = ProcessInfo.processInfo.systemUptime
        do {
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0, CMSampleBufferDataIsReady(sample), let desc = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
                  let format = AVAudioFormat(streamDescription: asbd), let clock = session.synchronizationClock,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
            else { throw CaptureProblem("Missing PCM format, clock or buffer") }
            let host = CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sample), from: clock,
                                         to: CMClockGetHostTimeClock()).seconds
            guard host.isFinite else { throw CaptureProblem("Invalid audio timestamp") }
            buffer.frameLength = AVAudioFrameCount(frames)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                         into: buffer.mutableAudioBufferList) == noErr else { throw CaptureProblem("Invalid PCM data") }
            if pcm == nil {
                pcm = try AVAudioFile(forWriting: url, settings: format.settings,
                                      commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            }
            guard let pcm, pcm.processingFormat == format else { throw CaptureProblem("PCM format changed mid-track") }
            try pcm.write(from: buffer)
            try appendLine(AudioBlock(fileFrame: frameCount, frames: frames, rate: format.sampleRate,
                                      channels: Int(format.channelCount), hostStart: host, receivedUptime: received), to: log)
            frameCount += Int64(frames)
        } catch { failure = error }
    }

    func stop() {
        session.stopRunning()
        output.setSampleBufferDelegate(nil, queue: nil)
        queue.sync { pcm = nil; try? log.close() }
    }
}

public enum ConcurrentHeadsetCapture {
    public struct Summary: Encodable {
        public let motion: HeadMotionStatus
        public let leftMotion, rightMotion, unknownMotion: Int
        public let audioFrameCounts: [Int64]
        public let audioErrors: [String?]
        public let inputCount: Int
    }

    /// Records each matching Bluetooth input separately and stores Core Motion's side on every sample.
    /// The caller resolves the connected product's Bluetooth name. The folder must be new.
    public static func record(pairedName: String, seconds: Double, to folder: URL) throws -> Summary {
        guard Thread.isMainThread, !pairedName.isEmpty, seconds.isFinite, (1...60).contains(seconds)
        else { throw CaptureProblem("Use the main thread and a 1–60 second recording") }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        else { throw CaptureProblem("AirPods microphone permission required") }
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                            mediaType: .audio, position: .unspecified).devices.filter {
            $0.isConnected && $0.localizedName == pairedName &&
                [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(UInt32(bitPattern: $0.transportType))
        }.sorted { $0.uniqueID < $1.uniqueID }
        guard !devices.isEmpty else { throw CaptureProblem("No matching connected AirPods microphone input") }
        guard mkdir(folder.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let motionLog = try openLog(folder.appendingPathComponent("motion.ndjson"))
        defer { try? motionLog.close() }
        var microphones: [MicrophoneTrack] = []
        defer { for mic in microphones where mic.session.isRunning { mic.stop() } }
        for (i, device) in devices.enumerated() {
            let mic = try MicrophoneTrack(device: device, folder: folder, index: i + 1)
            microphones.append(mic)
            mic.session.startRunning()
            guard mic.session.isRunning else { throw CaptureProblem("AirPods input failed to start") }
        }
        var left = 0, right = 0, unknown = 0
        var writeError: Error?
        let motion = try AirPodsCoreMotion.capture(seconds: seconds) { sample in
            guard writeError == nil else { return }
            do {
                try appendLine(sample, to: motionLog)
                switch sample.headphoneSide {
                case .left: left += 1
                case .right: right += 1
                case nil: unknown += 1
                }
            } catch { writeError = error }
        }
        for microphone in microphones { microphone.stop() }
        if let writeError { throw writeError }
        let summary = Summary(motion: motion, leftMotion: left, rightMotion: right, unknownMotion: unknown,
                              audioFrameCounts: microphones.map(\.frameCount),
                              audioErrors: microphones.map { $0.failure?.localizedDescription }, inputCount: devices.count)
        try JSONEncoder().encode(summary).write(to: folder.appendingPathComponent("capture.json"), options: .atomic)
        return summary
    }
}
