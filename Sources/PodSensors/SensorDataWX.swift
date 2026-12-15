import Foundation

/// A single complete AACP SDU. Fields that aren't sample reports stay uninterpreted.
public enum SensorDataWX {
    private static let header: [UInt8] = [4,0,4,0,0x17,0,0,0,0x10,0]
    public enum Service: UInt8 { case acceleration = 11, rotation = 12, deviceMotion = 16 }
    public struct Report {
        public let service: UInt64
        public let bytes: [UInt8]
        public func motion(uptime: Double) -> MotionReport? {
            let channel: MotionChannel
            switch service {
            case 11: channel = .accelerometer
            case 12: channel = .gyroscope
            default: return nil
            }
            return MotionReport(bytes: bytes, channel: channel, locationID: nil, uptime: uptime)
        }
    }
    private static func request(sequence: UInt32, fields: [UInt8]) -> [UInt8] {
        var seq = sequence
        var body: [UInt8] = [8]
        while seq >= 128 {
            body.append(UInt8(seq & 127) | 128)
            seq >>= 7
        }
        body += [UInt8(seq)] + fields
        return header + [UInt8(body.count), 0] + body
    }

    public static func requestDescriptors(sequence: UInt32) -> [UInt8] {
        request(sequence: sequence, fields: [0x22, 0])
    }

    public static func subscription(_ service: Service, intervalUS: UInt32, sequence: UInt32) -> [UInt8] {
        var fields: [UInt8] = [0x42,11,8,service.rawValue,16,2,26,5,1]
        for shift in [0,8,16,24] { fields.append(UInt8(truncatingIfNeeded: intervalUS >> shift)) }
        return request(sequence: sequence, fields: fields)
    }

    public enum Message {
        case descriptor(service: UInt64, bytes: [UInt8])
        case startAcknowledgment(service: UInt64)
        case commandAcknowledgment(service: UInt64)
        case report(Report)
    }

    public enum ParseError: Error { case truncated, malformed }
    public static func reports(in frame: [UInt8]) throws -> [Report] {
        try messages(in: frame).compactMap {
            if case let .report(report) = $0 { return report }
            return nil
        }
    }

    public static func messages(in frame: [UInt8]) throws -> [Message] {
        var ignored = ReportFields()
        return try messages(in: frame, reportFields: &ignored)
    }

    struct ReportFields {
        var envelopes = 0
        var payloads = 0
    }

    static func messages(in frame: [UInt8], reportFields: inout ReportFields) throws -> [Message] {
        guard frame.starts(with: header) else { return [] }
        guard frame.count >= 12, Int(frame[10]) + 256 * Int(frame[11]) == frame.count - 12 else {
            throw ParseError.truncated
        }
        var messages: [Message] = []
        try fields(frame[12...]) { number, _, nested in
            guard [5, 7, 9, 12].contains(number), let nested else { return }
            let isReport = number == 7
            if isReport { reportFields.envelopes += 1 }
            var service: UInt64?
            var payload: [UInt8]?
            let payloadField: UInt64 = number == 5 ? 2 : 3
            try fields(nested) { number, integer, bytes in
                if number == 1 { service = integer }
                if number == payloadField {
                    if isReport && bytes != nil { reportFields.payloads += 1 }
                    payload = bytes.map(Array.init)
                }
            }
            guard let service else { return }
            switch number {
            case 5:
                if let payload { messages.append(.descriptor(service: service, bytes: payload)) }
            case 7:
                if let payload { messages.append(.report(Report(service: service, bytes: payload))) }
            case 9: messages.append(.startAcknowledgment(service: service))
            case 12: messages.append(.commandAcknowledgment(service: service))
            default: break
            }
        }
        return messages
    }

    private static func fields(_ data: ArraySlice<UInt8>,
                               visit: (UInt64, UInt64?, ArraySlice<UInt8>?) throws -> Void) throws {
        var cursor = data.startIndex
        func varint() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < data.endIndex else { throw ParseError.truncated }
                let byte = data[cursor]
                cursor += 1
                guard shift < 63 || byte <= 1 else { throw ParseError.malformed }
                result |= UInt64(byte & 127) << shift
                if byte < 128 { return result }
            }
            throw ParseError.malformed
        }
        while cursor < data.endIndex {
            let tag = try varint()
            let field = tag >> 3
            guard field > 0 else { throw ParseError.malformed }
            switch tag & 7 {
            case 0: try visit(field, varint(), nil)
            case 1, 2, 5:
                let size: UInt64
                switch tag & 7 {
                case 1: size = 8
                case 5: size = 4
                default: size = try varint()
                }
                guard size <= UInt64(data.endIndex - cursor) else { throw ParseError.truncated }
                let range = cursor..<(cursor + Int(size))
                cursor = range.upperBound
                if tag & 7 == 2 { try visit(field, nil, data[range]) }
            default: throw ParseError.malformed
            }
        }
    }
}
