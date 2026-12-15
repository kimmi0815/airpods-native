import Foundation
import IOKit

/// Host-side registration of a motion service on the AirPods Pro 3 BT-AACP transport.
public struct MotionEndpoint: Codable {
    public let registryID: UInt64
    public let service: String
    public let side: Int?
    public let locationID: Int?
    public let protectedAccess: Bool?
    public let reportDescriptor: Data?

    /// Return all registered entries. More than one pair may be connected, so keep the registry IDs.
    public static func registered() throws -> [MotionEndpoint] {
        let query = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        query[kIOPropertyMatchKey] = ["VendorID": 0x05ac, "ProductID": 0x2027, "Transport": "BT-AACP"] as [String: Any]
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, query, &iterator)
        guard status == kIOReturnSuccess else { throw NSError(domain: NSMachErrorDomain, code: Int(status)) }
        defer { IOObjectRelease(iterator) }
        var found = [MotionEndpoint]()
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
            }
            guard let service = property("AccessoryService") as? String,
                  ["accel", "gyro", "devmotion6"].contains(service) else { continue }
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &registryID) == kIOReturnSuccess else { continue }
            found.append(MotionEndpoint(registryID: registryID, service: service, side: property("Side") as? Int,
                locationID: property("LocationID") as? Int, protectedAccess: property("ProtectedAccess") as? Bool,
                reportDescriptor: property("ReportDescriptor") as? Data))
        }
        return found.sorted { $0.registryID < $1.registryID }
    }
}

public enum HeadphoneSide: String, Codable {
    case left, right
}

public extension HeadMotion {
    /// Apple's Core Motion sensorLocation enum. HID LocationID uses a different numbering scheme.
    var headphoneSide: HeadphoneSide? {
        switch location {
        case 1: return .left
        case 2: return .right
        default: return nil
        }
    }
}
