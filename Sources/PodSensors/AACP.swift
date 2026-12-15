import Foundation
import IOBluetooth

public struct AACPResult: Codable {
    public var openStatus: Int32
    public var submitted: Int32?
    public var channelReturned = false
    public var notificationRegistered = false
    public var ownChannelNotifications = 0
    public var listenerStatus: Int32?
    public var descriptorSizes = [String: Int]()
    public var startAcknowledgments = [UInt64]()
    public var commandAcknowledgments = [UInt64]()
    public var outgoingMTU: UInt16?
    public var incomingMTU: UInt16?
    public var writes = [String: Int32]()
    public var receivedFrames = 0
    public var invalidWXFrames = 0
    public var serviceReports = [String: Int]()
    public var disconnected = false
}
private final class Receiver: NSObject, IOBluetoothL2CAPChannelDelegate {
    var result = AACPResult(openStatus: -1)
    weak var requestedChannel: IOBluetoothL2CAPChannel?
    @objc func channelDidOpen(_ notice: IOBluetoothUserNotification, channel: IOBluetoothL2CAPChannel) {
        if channel === requestedChannel { result.ownChannelNotifications += 1 }
    }
    var opened: Int32?
    func l2capChannelOpenComplete(_ channel: IOBluetoothL2CAPChannel!, status: IOReturn) { opened = status }
    let deliver: (SensorDataWX.Report) -> Void
    init(_ deliver: @escaping (SensorDataWX.Report) -> Void) { self.deliver = deliver }
    func l2capChannelClosed(_ channel: IOBluetoothL2CAPChannel!) { result.disconnected = true }
    func l2capChannelData(_ channel: IOBluetoothL2CAPChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        guard let pointer, length > 0, length <= 65535 else { return }
        result.receivedFrames += 1
        let bytes = Array(UnsafeRawBufferPointer(start: pointer, count: length))
        do {
            for message in try SensorDataWX.messages(in: bytes) {
                switch message {
                case let .descriptor(service, payload): result.descriptorSizes[String(service)] = payload.count
                case let .startAcknowledgment(service): result.startAcknowledgments.append(service)
                case let .commandAcknowledgment(service): result.commandAcknowledgments.append(service)
                case let .report(report):
                    result.serviceReports[String(report.service), default: 0] += 1
                    deliver(report)
                }
            }
        } catch { result.invalidWXFrames += 1 }
    }
}

public enum AirPodsAACP {
    public enum CaptureError: Error { case invalidDurationOrPeriod, deviceNotConnected }
    /// Operates on the already connected, caller-selected paired device. Run on the main thread.
    public static func capture(address: String, services: [SensorDataWX.Service], periodUS: UInt32,
                               seconds: Double, onReport: @escaping (SensorDataWX.Report) -> Void) throws -> AACPResult {
        guard Thread.isMainThread, seconds.isFinite, (0.1...3600).contains(seconds),
              (1...1_000_000).contains(periodUS), !services.isEmpty else { throw CaptureError.invalidDurationOrPeriod }
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        func normalized(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "-", with: ":") }
        guard let device = paired.first(where: { $0.isConnected() && $0.addressString.map(normalized) == normalized(address) })
        else { throw CaptureError.deviceNotConnected }
        let receiver = Receiver(onReport)
        let notice = IOBluetoothL2CAPChannel.register(forChannelOpenNotifications: receiver,
            selector: #selector(Receiver.channelDidOpen(_:channel:)), withPSM: 0x1001,
            direction: kIOBluetoothUserNotificationChannelDirectionOutgoing)
        receiver.result.notificationRegistered = notice != nil
        defer { notice?.unregister() }
        var candidate: IOBluetoothL2CAPChannel?
        let submitted = device.openL2CAPChannelAsync(&candidate, withPSM: 0x1001, delegate: receiver)
        receiver.result.submitted = submitted
        receiver.requestedChannel = candidate
        receiver.result.channelReturned = candidate != nil
        if let candidate { receiver.result.listenerStatus = candidate.setDelegate(receiver) }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while submitted == 0 && receiver.opened == nil && !receiver.result.disconnected && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        receiver.result.openStatus = submitted == 0 ? receiver.opened ?? kIOReturnTimeout : submitted
        guard receiver.result.openStatus == 0, let channel = candidate else {
            candidate?.close()
            return receiver.result
        }
        defer { channel.close() }
        receiver.result.incomingMTU = channel.incomingMTU
        receiver.result.outgoingMTU = channel.outgoingMTU
        func write(_ label: String, _ bytes: [UInt8]) -> Bool {
            var bytes = bytes
            let status = bytes.withUnsafeMutableBytes { channel.writeSync($0.baseAddress, length: UInt16($0.count)) }
            receiver.result.writes[label] = status
            return status == 0
        }
        func pump(_ seconds: Double) {
            let end = ProcessInfo.processInfo.systemUptime + seconds
            while !receiver.result.disconnected && ProcessInfo.processInfo.systemUptime < end {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            }
        }
        guard write("handshake", [0,0,4,0,1,0,2,0] + [UInt8](repeating: 0, count: 8)) else { return receiver.result }
        pump(0.5)
        guard write("capabilities", [4,0,4,0,0x4d,0,0xd7,0,0,0,0,0,0,0]),
              write("notifications", [4,0,4,0,15,0,255,255,255,255]) else { return receiver.result }
        guard write("descriptors", SensorDataWX.requestDescriptors(sequence: 1)) else { return receiver.result }
        pump(0.5)
        var seq: UInt32 = 2
        var started: [SensorDataWX.Service] = []
        for service in services where !started.contains(service) && !receiver.result.disconnected {
            if write("start-\(service.rawValue)", SensorDataWX.subscription(service, intervalUS: periodUS, sequence: seq)) {
                started.append(service)
            }
            seq += 1
            pump(0.2)
        }
        pump(seconds)
        for service in started where !receiver.result.disconnected {
            _ = write("stop-\(service.rawValue)", SensorDataWX.subscription(service, intervalUS: 0, sequence: seq))
            seq += 1
        }
        return receiver.result
    }
}
