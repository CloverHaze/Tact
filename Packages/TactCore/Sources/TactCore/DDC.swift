/// The two monitor controls Tact uses. Packets use the framing expected by IOAVService.
public enum DDCFeature: UInt8, CaseIterable, Sendable {
    case brightness = 0x10
    case volume = 0x62

    public enum Reply: Equatable, Sendable {
        case value(current: UInt16, maximum: UInt16)
        case unsupported
        case invalid
    }

    public func request(value: UInt16? = nil) -> [UInt8] {
        var bytes: [UInt8]
        if let value {
            bytes = [0x84, 0x03, rawValue, UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
        } else {
            bytes = [0x82, 0x01, rawValue]
        }
        bytes.append(bytes.reduce(0x6E ^ 0x51, ^))
        return bytes
    }

    public func decode(_ bytes: [UInt8], substituteLength: UInt8 = 0x51) -> Reply {
        guard bytes.count >= 11, bytes[0] == 0x6E,
              bytes[1] == 0x88 || bytes[1] == substituteLength,
              bytes[2] == 0x02, bytes[4] == rawValue,
              bytes[2..<10].reduce(0x50 ^ 0x6E ^ 0x88, ^) == bytes[10] else { return .invalid }
        if bytes[3] == 0x01 { return .unsupported }
        let maximum = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let current = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        guard bytes[3] == 0, maximum > 0, current <= maximum else { return .invalid }
        return .value(current: current, maximum: maximum)
    }
}
