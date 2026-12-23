import Foundation

/// The system monitor: Apple silicon power, clocks, temperatures, fans,
/// memory, disks, network and processes, read natively without root.
/// Someone drives it once a second (`step`) while something on screen needs
/// it; between runs it holds nothing open but its IOKit connections.
public actor SystemMonitor {
    public static let shared = SystemMonitor()

    private var power: PowerSampler?
    private var smc: SMC?
    private var hid: HIDThermals?
    private var opened = false
    private var temperatureKeys: [String] = []
    /// The few the sample itself needs; the rest only for the Sensors page.
    private var chipKeys: [String] = []
    private var ticks: [(busy: UInt64, total: UInt64)] = []
    private var disk: (read: UInt64, written: UInt64) = (0, 0)
    private var interfaces: [Counters.Interface] = []
    private var at: ContinuousClock.Instant?
    private var tick = 0
    private var lastParts: Parts = []
    private var diskSpace: DiskSpace?
    private var diskSpaceAt: ContinuousClock.Instant?
    private let energy = EnergyMeter()
    private var cpuWatts: Double?
    /// The last full reading.
    private var everySensor: [Sensor] = []
    private var detail = SystemDetail()
    private var latest: SystemSample?
    private let processes = ProcessSampler()
    private var chipInfo: ChipInfo?
    /// The chip reported CPU energy at least once, so a zero is a zero.
    private var cpuEnergySeen = false

    public init() {}

    /// The chip, read once.
    public func chip() -> ChipInfo {
        if let chipInfo { return chipInfo }
        let chip = Host.chip()
        chipInfo = chip
        return chip
    }

    /// Opens the counters and takes the first reading, so the next `step`
    /// has an interval to measure. Call when sampling (re)starts.
    public func prime(_ parts: Parts = .all) {
        if !opened {
            opened = true
            power = PowerSampler()
            smc = SMC()
            hid = HIDThermals()
            temperatureKeys = smc?.temperatureKeys() ?? []
            chipKeys = temperatureKeys.filter { key in
                key.hasPrefix("TCM") || SensorNames.place(key).map { $0.isCPU || $0 == .gpu || $0 == .battery } ?? false
            }
            Log.system.info("monitor: IOReport \(self.power != nil), SMC \(self.smc != nil) with \(self.temperatureKeys.count) temperature keys")
        }
        power?.reset()
        if !parts.isDisjoint(with: [.chip, .power]) { _ = power?.sample() }
        processes.reset()
        energy.reset()
        if parts.contains(.power) { _ = energy.step() }
        ticks = Host.coreTicks()
        disk = Counters.diskBytes()
        interfaces = Counters.interfaces()
        at = .now
        tick = 0
    }

    /// What a reading includes beyond what the kernel answers for free
    /// (CPU, memory, network, disk).
    public struct Parts: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// Clocks, the GPU and memory bandwidth (IOReport).
        public static let chip = Parts(rawValue: 1)
        /// CPU and GPU temperatures and the fans.
        public static let heat = Parts(rawValue: 2)
        /// Watts, for the chip and the whole Mac.
        public static let power = Parts(rawValue: 4)
        /// Every temperature sensor, not only the CPU's and GPU's.
        public static let sensors = Parts(rawValue: 8)
        public static let all: Parts = [.chip, .heat, .power, .sensors]
    }

    /// One reading since the last, of the asked parts. The detail (sensors,
    /// fans, battery) comes every third call, and when more is asked for.
    public func step(_ parts: Parts = .all) -> SystemUpdate {
        if at == nil { prime(parts) }
        let now = ContinuousClock.now
        let seconds = max((now - (at ?? now)).seconds, 0.05)
        at = now
        let chip = chip()
        let wantsReport = !parts.isDisjoint(with: [.chip, .power])
        if !wantsReport { power?.reset() }
        let reading = wantsReport ? power?.sample() ?? PowerSampler.Reading() : PowerSampler.Reading()

        let newTicks = Host.coreTicks()
        let usage = Host.usage(from: ticks, to: newTicks)
        ticks = newTicks
        // Logical CPUs and IOReport's core channels share an order:
        // efficiency cores first.
        let cores = usage.enumerated().map { i, u in
            CoreLoad(kind: i < chip.efficiency ? .efficiency : .performance, usage: u,
                     mhz: reading.cores.indices.contains(i) ? reading.cores[i].mhz : 0)
        }

        tick += 1
        // At once when a page asks for more than was being read.
        let detailed = tick % 3 == 1 || !parts.isSubset(of: lastParts)
        lastParts = parts
        // The SMC has every sensor; the HID hub is the fallback.
        var sensors: [Sensor] = []
        if parts.contains(.sensors), detailed || everySensor.isEmpty {
            sensors = smc?.temperatures(temperatureKeys) ?? []
            if sensors.isEmpty { sensors = hid?.read() ?? [] }
            everySensor = sensors
        } else if parts.contains(.heat) {
            sensors = smc?.temperatures(chipKeys) ?? []
            if sensors.isEmpty, detailed || everySensor.isEmpty { everySensor = hid?.read() ?? [] }
            if sensors.isEmpty { sensors = everySensor }
        }
        let fans = parts.contains(.heat) ? smc?.fans() ?? [] : []

        let newDisk = Counters.diskBytes()
        let diskRead = Double(newDisk.read >= disk.read ? newDisk.read - disk.read : 0) / seconds
        let diskWrite = Double(newDisk.written >= disk.written ? newDisk.written - disk.written : 0) / seconds
        disk = newDisk

        let newInterfaces = Counters.interfaces()
        let network = Counters.rate(from: interfaces, to: newInterfaces, seconds: seconds)
        interfaces = newInterfaces

        // Free space counts purgeable files, which is slow: once a minute,
        // and never holding up a reading.
        if diskSpaceAt.map({ (now - $0).seconds > 60 }) ?? true {
            diskSpaceAt = now
            Task { [weak self] in
                let space = await Self.freeSpace()
                await self?.keep(space)
            }
        }

        var newDetail: SystemDetail?
        if detailed {
            var battery = Battery.read()
            // Newer macOS hides the pack's temperature; the SMC still has it.
            if var b = battery, b.celsius <= 0 {
                b.celsius = Self.average(sensors.filter { $0.place == .battery }.map(\.celsius))
                battery = b
            }
            detail = SystemDetail(sensors: parts.contains(.sensors) ? everySensor : [], fans: fans, battery: battery)
            newDetail = detail
        }

        var power = reading.power
        if parts.contains(.power) {
            power.system = smc?.systemPower() ?? 0
            power.soc = smc?.chipPower() ?? 0
            if power.cpu > 0 { cpuEnergySeen = true }
            if !cpuEnergySeen {
                // Every other second: it asks about every process.
                if tick % 2 == 1 || cpuWatts == nil {
                    let machine = usage.reduce(0, +)
                    cpuWatts = energy.step().flatMap { PowerDraw.cpuEstimate(watts: $0.watts, readable: $0.cpu, machine: machine) } ?? cpuWatts
                }
                if let cpuWatts { power.estimate(cpu: cpuWatts) }
            }
        } else {
            energy.reset()
            cpuWatts = nil
        }
        let cpuSensors = Self.cpuSensors(sensors)
        let sample = SystemSample(
            time: .now, parts: parts,
            cpu: usage.isEmpty ? 0 : usage.reduce(0, +) / Double(usage.count),
            cores: cores,
            // ECPM/PCPM are the clusters' memory complexes, not cores.
            clusters: reading.clusters.filter { !$0.name.contains("CPM") },
            gpu: reading.gpuActive, gpuMHz: reading.gpuMHz, power: power,
            cpuTemp: Self.average(cpuSensors.map(\.celsius)), cpuPeak: cpuSensors.map(\.peak).max() ?? 0,
            gpuTemp: Self.average(sensors.filter { $0.place == .gpu }.map(\.celsius)),
            heat: SensorGroup.groups(sensors.filter { $0.place.isCPU || $0.place == .gpu }),
            memory: Host.memory(), diskRead: diskRead, diskWrite: diskWrite,
            memRead: reading.memRead, memWrite: reading.memWrite, memTraffic: reading.traffic,
            fanRPM: fans.map(\.rpm), thermal: Host.thermal(), network: network, disk: diskSpace,
            battery: detail.battery)
        latest = sample
        return SystemUpdate(sample: sample, detail: newDetail)
    }

    @concurrent private static func freeSpace() async -> DiskSpace? { Counters.diskSpace() }
    private func keep(_ space: DiskSpace?) { diskSpace = space ?? diskSpace }

    /// The cores' own sensors where there are any: the die between them
    /// runs cooler and would dilute the figure.
    static func cpuSensors(_ sensors: [Sensor]) -> [Sensor] {
        let cores = sensors.filter { $0.place == .performance || $0.place == .efficiency }
        return cores.isEmpty ? sensors.filter { $0.place == .cpuDie } : cores
    }

    /// Every readable process, with rates since the previous call and its
    /// share of the power the latest sample saw.
    public func processList() -> [ProcessRow] {
        let s = latest
        return processes.list(cpuWatts: s?.power.cpu ?? 0, gpuWatts: s?.power.gpu ?? 0,
                              load: ((s?.cpu ?? 0) * Double(s?.cores.count ?? 0), s?.gpu ?? 0))
    }

    /// Starts the next process list's interval afresh (after a pause).
    public func resetProcesses() { processes.reset() }

    static func average(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}
