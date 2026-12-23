import Foundation
import IOKit

/// The System Management Controller (AppleSMC): every temperature sensor,
/// the fans and the whole Mac's power draw, readable without root.
///
/// The driver takes an 80-byte `SMCKeyData_t`. Its nested structs have tail
/// padding Swift would pack differently, so the struct is a byte buffer with
/// the C offsets spelled out.
final class SMC {
    private let connection: io_connect_t
    /// Each key's size and type never change: asked once, not every second.
    private var infos: [String: (size: Int, type: UInt32)] = [:]

    private enum Offset {
        static let key = 0
        static let dataSize = 28
        static let dataType = 32
        static let result = 40
        static let data8 = 42
        static let data32 = 44
        static let bytes = 48
        static let size = 80
    }

    private enum Command: UInt8 {
        case readBytes = 5
        case readIndex = 8
        case readKeyInfo = 9
    }

    init?() {
        let entries = IORegistry.services("AppleSMC")
        defer { IORegistry.release(entries) }
        guard let first = entries.first else { return nil }
        var connection: io_connect_t = 0
        guard IOServiceOpen(first, mach_task_self_, 0, &connection) == KERN_SUCCESS, connection != 0 else { return nil }
        self.connection = connection
    }

    deinit { IOServiceClose(connection) }

    static func fourCC(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: Offset.size)
        var size = Offset.size
        let status = input.withUnsafeBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                IOConnectCallStructMethod(connection, 2, inBytes.baseAddress, Offset.size, outBytes.baseAddress, &size)
            }
        }
        return status == KERN_SUCCESS && output[Offset.result] == 0 ? output : nil
    }

    private static func put(_ value: UInt32, at offset: Int, in buffer: inout [UInt8]) {
        withUnsafeBytes(of: value) { for (i, b) in $0.enumerated() { buffer[offset + i] = b } }
    }

    private static func get(at offset: Int, in buffer: [UInt8]) -> UInt32 {
        buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    /// A key's size and type.
    private func info(_ key: String) -> (size: Int, type: UInt32)? {
        if let known = infos[key] { return known }
        var input = [UInt8](repeating: 0, count: Offset.size)
        Self.put(Self.fourCC(key), at: Offset.key, in: &input)
        input[Offset.data8] = Command.readKeyInfo.rawValue
        guard let out = call(input) else { return nil }
        let info = (size: Int(Self.get(at: Offset.dataSize, in: out)), type: Self.get(at: Offset.dataType, in: out))
        infos[key] = info
        return info
    }

    /// A key's value as a number (`flt `, `ui8 `, `ui16`, `ui32`).
    func read(_ key: String) -> Double? {
        guard let info = info(key) else { return nil }
        var input = [UInt8](repeating: 0, count: Offset.size)
        Self.put(Self.fourCC(key), at: Offset.key, in: &input)
        Self.put(UInt32(info.size), at: Offset.dataSize, in: &input)
        input[Offset.data8] = Command.readBytes.rawValue
        guard let out = call(input) else { return nil }
        return Self.decode(Array(out[Offset.bytes..<Offset.bytes + 32]), size: info.size, type: info.type)
    }

    static func decode(_ bytes: [UInt8], size: Int, type: UInt32) -> Double? {
        switch type {
        case fourCC("flt ") where size >= 4:
            return Double(Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24))
        case fourCC("ui8 "):
            return Double(bytes[0])
        case fourCC("ui16"):
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case fourCC("ui32"):
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        default:
            return nil
        }
    }

    private func key(at index: UInt32) -> String? {
        var input = [UInt8](repeating: 0, count: Offset.size)
        input[Offset.data8] = Command.readIndex.rawValue
        Self.put(index, at: Offset.data32, in: &input)
        guard let out = call(input) else { return nil }
        let raw = Self.get(at: Offset.key, in: out)
        let bytes = [UInt8(raw >> 24 & 0xff), UInt8(raw >> 16 & 0xff), UInt8(raw >> 8 & 0xff), UInt8(raw & 0xff)]
        return String(bytes: bytes, encoding: .ascii)
    }

    /// Every temperature key this Mac's SMC offers (`T…`, floats). Slow-ish
    /// (two calls per key): read once and kept.
    func temperatureKeys() -> [String] {
        let count = UInt32(read("#KEY") ?? 0)
        let flt = Self.fourCC("flt ")
        return (0..<min(count, 4000)).compactMap { key(at: $0) }
            .filter { $0.hasPrefix("T") && info($0)?.type == flt }
    }

    func temperatures(_ keys: [String]) -> [Sensor] {
        SensorNames.sensors(keys.compactMap { key in read(key).map { (key, $0) } })
    }

    func fans() -> [Fan] {
        let count = Int(read("FNum") ?? 0)
        return (0..<min(count, 4)).compactMap { i in
            guard let rpm = read("F\(i)Ac") else { return nil }
            return Fan(rpm: rpm, min: read("F\(i)Mn") ?? 0, max: read("F\(i)Mx") ?? 0)
        }
    }

    /// The whole Mac's draw in watts.
    func systemPower() -> Double? { read("PSTR") }

    /// What the chip sends into its heat pipe, in watts: CPU, GPU, memory
    /// controllers and all. Absent on some Macs.
    func chipPower() -> Double? { read("PHPC") }
}
