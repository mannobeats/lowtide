import Foundation

/// A temperature sensor.
public struct Sensor: Sendable, Equatable, Identifiable {
    /// Where on the Mac it sits, in the order the Sensors page shows them.
    public enum Place: String, Sendable, CaseIterable {
        case performance, efficiency, cpuDie, gpu, die, memory, package
        case ssd, battery, power, heatPipe, wireless, board, display, air, palmRest, other
    }

    /// The SMC key or the hub's own name: stable between readings.
    public var id: String
    public var name: String
    public var place: Place
    public var celsius: Double
    /// Its hottest point, where the sensor reports one; else `celsius`.
    public var peak: Double

    public init(id: String, name: String, place: Place, celsius: Double, peak: Double? = nil) {
        self.id = id
        self.name = name
        self.place = place
        self.celsius = celsius
        self.peak = max(peak ?? celsius, celsius)
    }
}

extension Sensor.Place {
    public var title: String {
        switch self {
        case .performance: "Performance cores"
        case .efficiency: "Efficiency cores"
        case .cpuDie: "CPU die"
        case .gpu: "GPU"
        case .die: "Fabric and engines"
        case .memory: "Memory"
        case .package: "Chip package"
        case .ssd: "SSD"
        case .battery: "Battery"
        case .power: "Power circuits"
        case .heatPipe: "Heat pipe"
        case .wireless: "Wi-Fi and Bluetooth"
        case .board: "Logic board"
        case .display: "Display"
        case .air: "Air inside"
        case .palmRest: "Palm rest"
        case .other: "Other"
        }
    }

    /// On the chip itself, so part of the heat map.
    public var isChip: Bool {
        switch self {
        case .performance, .efficiency, .cpuDie, .gpu, .die, .memory, .package: true
        default: false
        }
    }

    public var isCPU: Bool { self == .performance || self == .efficiency || self == .cpuDie }
}

/// The sensors of one place, summed up.
public struct SensorGroup: Sendable, Equatable, Identifiable {
    public var place: Sensor.Place
    public var sensors: [Sensor]
    public var average: Double
    public var hottest: Double

    public var id: Sensor.Place { place }

    public static func groups(_ sensors: [Sensor]) -> [SensorGroup] {
        let byPlace = Dictionary(grouping: sensors, by: \.place)
        return Sensor.Place.allCases.compactMap { place in
            guard let some = byPlace[place], !some.isEmpty else { return nil }
            return SensorGroup(place: place, sensors: some,
                               average: some.reduce(0) { $0 + $1.celsius } / Double(some.count),
                               hottest: some.map(\.peak).max() ?? 0)
        }
    }
}

/// What a sensor measures, from its SMC key or HID product name.
enum SensorNames {
    /// Readings outside this aren't temperatures: absent sensors say 0,
    /// flags say 1, and the air sensors' relatives report differences.
    static let believable = 10.0..<130.0

    /// Raw SMC readings as sensors. Apple silicon reports one physical
    /// sensor as up to three neighboring keys (lowest, average, highest:
    /// `Tp00`, `Tp01`, `Tp02`), so listing keys shows every sensor three
    /// times and averaging them understates the heat.
    static func sensors(_ readings: [(key: String, celsius: Double)]) -> [Sensor] {
        var out: [Sensor] = []
        var quads: [String: [(slot: Int, celsius: Double)]] = [:]
        let keys = Set(readings.map(\.key))
        for (key, celsius) in readings {
            if let (quad, slot) = quad(key) {
                quads[quad, default: []].append((slot, celsius))
            } else if believable.contains(celsius), !isSummary(key, among: keys), let place = place(key) {
                out.append(Sensor(id: key, name: "", place: place, celsius: celsius))
            }
        }
        for (quad, slots) in quads {
            // One impossible member means the whole sensor isn't real.
            guard let place = place(quad), slots.allSatisfy({ believable.contains($0.celsius) }) else { continue }
            let average = slots.first { $0.slot == 1 }?.celsius
                ?? slots.reduce(0) { $0 + $1.celsius } / Double(slots.count)
            out.append(Sensor(id: quad, name: "", place: place, celsius: average, peak: slots.map(\.celsius).max()))
        }
        // The chip's own summary, for a Mac that lists no core sensors.
        if !out.contains(where: { $0.place.isCPU }),
           let average = readings.first(where: { $0.key == "TCMb" })?.celsius, believable.contains(average) {
            out.append(Sensor(id: "TCMb", name: "", place: .cpuDie, celsius: average,
                              peak: readings.first { $0.key == "TCMz" }?.celsius))
        }
        return numbered(out)
    }

    /// Orders sensors by place and key, and names them within their place.
    static func numbered(_ sensors: [Sensor]) -> [Sensor] {
        let groups = Dictionary(grouping: sensors, by: \.place)
        return Sensor.Place.allCases.flatMap { place -> [Sensor] in
            let some = (groups[place] ?? []).sorted { order($0.id).lexicographicallyPrecedes(order($1.id)) }
            return some.enumerated().map { i, sensor in
                var sensor = sensor
                if sensor.name.isEmpty { sensor.name = known[sensor.id] ?? (some.count > 1 ? "\(place.title) \(i + 1)" : place.title) }
                return sensor
            }
        }
    }

    /// Keys whose place on the Mac is well known.
    private static let known: [String: String] = [
        "TAOL": "Ambient", "TaLP": "Left side", "TaRF": "Right side", "TaLT": "Left, top", "TaRT": "Right, top",
        "TaLW": "Left vent", "TaRW": "Right vent", "TaTP": "Trackpad side",
    ]

    /// SMC keys count 0–9, A–Z, a–z.
    static func order(_ key: String) -> [Int] { key.map { digit($0) ?? 62 } }

    static func digit(_ c: Character) -> Int? {
        guard let v = c.asciiValue else { return nil }
        switch v {
        case 48...57: return Int(v) - 48
        case 65...90: return Int(v) - 65 + 10
        case 97...122: return Int(v) - 97 + 36
        default: return nil
        }
    }

    /// `Tp09` → (`Tp08`, 1): the sensor a die key belongs to and which of
    /// its readings it is. nil for keys that stand alone.
    static func quad(_ key: String) -> (String, Int)? {
        let c = Array(key)
        guard c.count == 4, "pefgdhmsa".contains(c[1]), c[2].isNumber,
              // `Ts0P`, `Tm0P`: P for proximity, a sensor beside the chip.
              c[3] != "P" || !"msa".contains(c[1]), let last = digit(c[3]) else { return nil }
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return (String(c[0...2]) + String(digits[last - last % 4]), last % 4)
    }

    /// `TPDX`, `TH0x`: the highest of its neighbors, already shown.
    static func isSummary(_ key: String, among keys: Set<String>) -> Bool {
        guard let last = key.last, last == "X" || last == "x" else { return false }
        let stem = key.dropLast()
        return keys.contains { $0 != key && $0.hasPrefix(stem) }
    }

    /// Where an SMC temperature key sits; nil for values calculated from
    /// other sensors (`TV…`, `TCM…`).
    static func place(_ key: String) -> Sensor.Place? {
        let c = Array(key)
        guard c.count > 1 else { return .other }
        let third = c.count > 2 ? c[2] : " ", last = c.last ?? " "
        switch c[1] {
        case "V", "z": return nil
        case "C" where third == "M" || third == "D": return nil
        case "C" where third == "H": return .heatPipe
        case "C", "c": return .cpuDie
        case "p", "f": return .performance
        case "e": return .efficiency
        case "g", "G": return .gpu
        case "P" where third == "D", "R" where third == "D": return .package
        case "P": return .power
        case "M" where third == "V", "S" where last == "R": return .power
        case "R": return .package
        case "m", "M": return .memory
        case "s" where last == "P": return .palmRest
        case "d", "h", "s": return .die
        case "H", "N": return .ssd
        case "B": return .battery
        case "D", "L": return .display
        case "a", "A", "F": return .air
        case "W", "w": return .wireless
        case "S", "b", "T", "I": return .board
        default: return .other
        }
    }

    /// A HID sensor hub product name's place.
    static func hidPlace(_ label: String) -> Sensor.Place {
        let l = label.lowercased()
        if l.contains("pacc") { return .performance }
        if l.contains("eacc") { return .efficiency }
        if l.contains("cpu") { return .cpuDie }
        if l.contains("gpu") { return .gpu }
        if l.contains("nand") || l.contains("ssd") { return .ssd }
        if l.contains("gas gauge") || l.contains("battery") { return .battery }
        if l.contains("tdie") || l.contains("soc") || l.contains("pmu") { return .package }
        if l.contains("dram") || l.contains("mem") { return .memory }
        return .other
    }

    /// `pACC MTR Temp Sensor3` reads as "Performance cores 3".
    static func hidName(_ label: String) -> String {
        let digits = String(label.reversed().prefix { $0.isNumber }.reversed())
        func with(_ base: String) -> String { digits.isEmpty ? base : "\(base) \(digits)" }
        let l = label.lowercased()
        if l.hasPrefix("pacc") { return with("Performance cores") }
        if l.hasPrefix("eacc") { return with("Efficiency cores") }
        if l.hasPrefix("gpu") { return with("GPU") }
        if l.hasPrefix("nand") { return "SSD" }
        if l.contains("gas gauge") { return "Battery" }
        if l.contains("tdie") { return with("Chip package") }
        return label
    }
}
