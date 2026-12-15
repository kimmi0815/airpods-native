import Foundation

/// An original opcode 0x58/subtype 1 frame and its encoded access units.
/// The protocol has no validated microphone-element identity in this header.
public struct UplinkFrame: Codable {
    public struct Unit: Codable {
        public let stamp: UInt32
        public let payload: Data
    }
    public let frame: Data
    public let receivedUptime: Double
    public let units: [Unit]

    public init?(frame: Data, receivedUptime: Double) {
        let bytes = Array(frame)
        guard bytes.count >= 28, bytes.starts(with: UplinkStream.marker),
              10 + Int(bytes[8]) + 256 * Int(bytes[9]) == bytes.count else { return nil }
        var units: [Unit] = []
        var i = 22
        while i < bytes.count {
            guard bytes.count - i >= 5 else { return nil }
            let n = Int(bytes[i+4])
            guard n > 0, i + 5 + n <= bytes.count else { return nil }
            let stamp = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[i+$1]) << (8*$1) }
            units.append(Unit(stamp: stamp, payload: Data(bytes[(i+5)..<(i+5+n)])))
            i += 5 + n
        }
        self.units = units
        self.receivedUptime = receivedUptime
        self.frame = frame
    }
}

public struct UplinkStream {
    static let marker: [UInt8] = [4,0,4,0,0x58,0,1,0]
    private var buffer = Data()
    public init() {}
    public mutating func append(_ chunk: Data, at time: Double) -> [UplinkFrame] {
        buffer.append(chunk)
        var result: [UplinkFrame] = []
        while let range = buffer.range(of: Data(Self.marker)) {
            buffer.removeSubrange(buffer.startIndex..<range.lowerBound)
            guard buffer.count >= 10 else { return result }
            let i = buffer.startIndex
            let length = 10 + Int(buffer[i+8]) + 256 * Int(buffer[i+9])
            guard buffer.count >= length else { return result }
            if let f = UplinkFrame(frame: Data(buffer.prefix(length)), receivedUptime: time) { result.append(f) }
            buffer.removeFirst(length)
        }
        buffer = Data(buffer.suffix(Self.marker.count - 1))
        return result
    }
}
