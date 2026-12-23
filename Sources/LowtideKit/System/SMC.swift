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
    private var infos: [String: (code: UInt32, size: Int, type: UInt32)] = [:]
    private let input = UnsafeMutableRawBufferPointer.allocate(byteCount: Offset.size, alignment: 8)
    private let output = UnsafeMutableRawBufferPointer.allocate(byteCount: Offset.size, alignment: 8)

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

    deinit {
        IOServiceClose(connection)
        input.deallocate()
        output.deallocate()
    }

    private static let float = fourCC("flt ")

    static func fourCC(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// One question to the driver; true when `output` holds its answer.
    /// The two buffers are kept: a page asks a hundred of these a second.
    private func call(_ command: Command, key: UInt32 = 0, size: Int = 0, index: UInt32 = 0) -> Bool {
        input.initializeMemory(as: UInt8.self, repeating: 0)
        input.storeBytes(of: key, toByteOffset: Offset.key, as: UInt32.self)
        input.storeBytes(of: UInt32(size), toByteOffset: Offset.dataSize, as: UInt32.self)
        input.storeBytes(of: index, toByteOffset: Offset.data32, as: UInt32.self)
        input[Offset.data8] = command.rawValue
        var length = Offset.size
        let status = IOConnectCallStructMethod(connection, 2, input.baseAddress, Offset.size, output.baseAddress, &length)
        return status == KERN_SUCCESS && output[Offset.result] == 0
    }

    private func answer(at offset: Int) -> UInt32 { output.load(fromByteOffset: offset, as: UInt32.self) }

    /// A key's code, size and type.
    private func info(_ key: String) -> (code: UInt32, size: Int, type: UInt32)? {
        if let known = infos[key] { return known }
        let code = Self.fourCC(key)
        guard call(.readKeyInfo, key: code) else { return nil }
        let info = (code: code, size: Int(answer(at: Offset.dataSize)), type: answer(at: Offset.dataType))
        infos[key] = info
        return info
    }

    /// A key's value as a number (`flt `, `ui8 `, `ui16`, `ui32`).
    func read(_ key: String) -> Double? {
        guard let info = info(key) else { return nil }
        guard call(.readBytes, key: info.code, size: info.size) else { return nil }
        // Nearly every key is one of these.
        if info.type == Self.float, info.size >= 4 {
            return Double(output.load(fromByteOffset: Offset.bytes, as: Float.self))
        }
        return Self.decode(Array(output[Offset.bytes..<Offset.bytes + 32]), size: info.size, type: info.type)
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
        guard call(.readIndex, index: index) else { return nil }
        let raw = answer(at: Offset.key)
        let bytes = [UInt8(raw >> 24 & 0xff), UInt8(raw >> 16 & 0xff), UInt8(raw >> 8 & 0xff), UInt8(raw & 0xff)]
        return String(bytes: bytes, encoding: .ascii)
    }

    /// Every temperature key this Mac's SMC offers (`T…`, floats). Slow-ish
    /// (two calls per key): read once and kept.
    func temperatureKeys() -> [String] {
        let count = UInt32(read("#KEY") ?? 0)
        return (0..<min(count, 4000)).compactMap { key(at: $0) }
            .filter { $0.hasPrefix("T") && info($0)?.type == Self.float }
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
