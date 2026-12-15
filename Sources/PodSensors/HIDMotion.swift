import Foundation
import IOKit.hid
import Darwin

public enum MotionChannel: Int, Codable {
    case accelerometer = 0x73, gyroscope = 0x7a
}

/// Wire counts and clock are intentionally retained. Location is an opaque HID property.
public struct MotionReport: Codable {
    public let channel: MotionChannel
    public let locationID: Int?
    public let x, y, z: Int32
    public let sensorTicks: UInt64
    public let report: Data
    public let receivedUptime: Double

    /// Sensor-page temperature (usage 0x0434) in the Pro 3 report descriptor.
    /// Reported degrees Celsius. The physical location and calibration are unknown.
    public var reportedTemperatureCelsius: Double? {
        guard report.count == 28, report.first == 1 else { return nil }
        let bits = report.dropFirst(13).prefix(4).enumerated().reduce(UInt32(0)) {
            $0 | UInt32($1.element) << (8 * $1.offset)
        }
        return Double(Int32(bitPattern: bits)) / 100
    }

    /// Modulo-65536 field at offset 18. Each service has its own phase.
    public var counter16: UInt16? {
        guard report.count == 28 else { return nil }
        let i = report.startIndex
        return UInt16(report[i+18]) | UInt16(report[i+19]) << 8
    }

    public init?(bytes: [UInt8], channel: MotionChannel, locationID: Int?, uptime: Double) {
        guard bytes.count == 28, bytes[0] == 1 else { return nil }
        func word(_ i: Int) -> Int32 {
            let value = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[i + $1]) << (8 * $1) }
            return Int32(bitPattern: value)
        }
        self.channel = channel
        self.locationID = locationID
        (x, y, z) = (word(1), word(5), word(9))
        sensorTicks = (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[20 + $1]) << (8 * $1) }
        report = Data(bytes)
        receivedUptime = uptime
    }
}

public struct EndpointStatus: Codable {
    public let usage: Int
    public let locationID: Int?
    public let openResult: Int32
    public var intervalRead: Int32?
    public var intervalWrite: Int32?
    public var intervalRestore: Int32?
    public var previousInterval: Int?
    public var reports = 0
    public var decoded = 0
}

private final class Endpoint {
    let device: IOHIDDevice
    let channel: MotionChannel
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 28)
    let deliver: (MotionReport) -> Void
    var status: EndpointStatus
    var interval: IOHIDElement?
    init(_ device: IOHIDDevice, _ channel: MotionChannel, _ status: EndpointStatus, _ deliver: @escaping (MotionReport) -> Void) {
        self.device = device
        self.channel = channel
        self.status = status
        self.deliver = deliver
    }
    deinit { buffer.deallocate() }
}

public enum MotionCaptureError: Error { case invalidDurationOrInterval }

/// Synchronous bounded capture. The calling thread services its own run loop.
/// An optional interval is a host request in microseconds, never an asserted sample rate.
public enum AirPodsHID {
    public static func capture(seconds: Double, intervalUS: Int? = nil,
                               onReport: @escaping (MotionReport) -> Void) throws -> [EndpointStatus] {
        guard seconds.isFinite, seconds > 0, seconds <= 3600,
              intervalUS.map({ (1...1_000_000).contains($0) }) ?? true else {
            throw MotionCaptureError.invalidDurationOrInterval
        }
        var iterator: io_iterator_t = 0
        let match = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        match[kIOPropertyMatchKey] = ["VendorID": 0x05ac, "ProductID": 0x2027, "Transport": "BT-AACP",
                                      "PrimaryUsagePage": 0x20] as [String: Any]
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator)
        guard result == kIOReturnSuccess else { throw NSError(domain: NSMachErrorDomain, code: Int(result)) }
        defer { IOObjectRelease(iterator) }
        var devices = [IOHIDDevice]()
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            if let device = IOHIDDeviceCreate(nil, service) { devices.append(device) }
        }
        var endpoints: [Endpoint] = []
        for device in devices {
            guard let usage = IOHIDDeviceGetProperty(device, "PrimaryUsage" as CFString) as? Int,
                  let channel = MotionChannel(rawValue: usage) else { continue }
            let location = IOHIDDeviceGetProperty(device, "LocationID" as CFString) as? Int
            let opened = IOHIDDeviceOpen(device, 0)
            let ep = Endpoint(device, channel, .init(usage: usage, locationID: location, openResult: opened), onReport)
            endpoints.append(ep)
            guard opened == kIOReturnSuccess else { continue }
            IOHIDDeviceRegisterInputReportCallback(device, ep.buffer, 28, { context, result, _, _, id, data, length in
                guard let context, result == kIOReturnSuccess else { return }
                let ep = Unmanaged<Endpoint>.fromOpaque(context).takeUnretainedValue()
                ep.status.reports += 1
                guard id == 1, length == 28,
                      let sample = MotionReport(bytes: Array(UnsafeBufferPointer(start: data, count: length)),
                      channel: ep.channel, locationID: ep.status.locationID,
                      uptime: ProcessInfo.processInfo.systemUptime) else { return }
                ep.status.decoded += 1
                ep.deliver(sample)
            }, Unmanaged.passUnretained(ep).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            if let intervalUS {
                let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] ?? []
                if let field = elements.first(where: { IOHIDElementGetType($0) == kIOHIDElementTypeFeature &&
                    IOHIDElementGetUsagePage($0) == 0x20 && IOHIDElementGetUsage($0) == 0x030e }) {
                    let prior = UnsafeMutablePointer<Unmanaged<IOHIDValue>>.allocate(capacity: 1)
                    defer { prior.deallocate() }
                    ep.status.intervalRead = IOHIDDeviceGetValue(device, field, prior)
                    if ep.status.intervalRead == kIOReturnSuccess {
                        ep.status.previousInterval = IOHIDValueGetIntegerValue(prior.pointee.takeUnretainedValue())
                        let value = IOHIDValueCreateWithIntegerValue(nil, field, 0, intervalUS)
                        ep.status.intervalWrite = IOHIDDeviceSetValue(device, field, value)
                        if ep.status.intervalWrite == kIOReturnSuccess { ep.interval = field }
                    }
                }
            }
        }
        let end = ProcessInfo.processInfo.systemUptime + seconds
        if endpoints.contains(where: { $0.status.openResult == kIOReturnSuccess }) {
            while ProcessInfo.processInfo.systemUptime < end {
                CFRunLoopRunInMode(.defaultMode, min(0.1, end - ProcessInfo.processInfo.systemUptime), false)
            }
        }
        for ep in endpoints where ep.status.openResult == kIOReturnSuccess {
            if let field = ep.interval, let previous = ep.status.previousInterval {
                let prior = IOHIDValueCreateWithIntegerValue(nil, field, 0, previous)
                ep.status.intervalRestore = IOHIDDeviceSetValue(ep.device, field, prior)
            }
            IOHIDDeviceUnscheduleFromRunLoop(ep.device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceRegisterInputReportCallback(ep.device, ep.buffer, 28, nil, nil)
            IOHIDDeviceClose(ep.device, 0)
        }
        return endpoints.map(\.status)
    }
}
