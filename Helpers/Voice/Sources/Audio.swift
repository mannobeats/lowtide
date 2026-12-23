import AVFoundation
import AppKit
import CoreAudio
import Foundation
import QuartzCore

/// The microphone, as 16 kHz mono floats on a timeline (`Clock` time), so a
/// take can start before the press and end a little after the release.
///
/// Kept ready (the default), the stream stays open between takes and only
/// the last second is held, in memory, for the pre-roll; macOS shows its
/// orange dot the whole time. Otherwise it opens on the press and closes
/// after the take. A microphone that isn't there, or goes away mid-take,
/// hands over to the next one (`Devices.order`); with none at all it opens
/// by itself when one is plugged in. Opening never runs on the main thread.
final class Microphone: @unchecked Sendable {
    static let rate = 16_000.0
    /// Audio kept from before the press: the first syllable often comes
    /// with it.
    static let preRoll = 0.45
    /// After the release: the end of the last word. Grows while speech
    /// carries on, up to `maxTail`.
    static let tail = 0.2
    static let maxTail = 0.6
    /// Held while idle, for the pre-roll.
    private static let ring = 1.0
    /// An open stream hands over audio every 10 ms or so; this long without
    /// any means it died without saying so (sleep, a stuck driver).
    private static let quietLimit = 1.5

    /// Loudness, 0…1, for the overlay: about 45 times a second, from the
    /// audio thread, during a take only.
    var onLevel: ((Float) -> Void)?
    /// The microphone that opened, and whether it stands in for the picked
    /// one. On the main thread.
    var onOpen: ((_ name: String, _ standsIn: Bool) -> Void)?
    /// Gone mid-take with no other to turn to. On the main thread.
    var onLost: (() -> Void)?

    private let queue = DispatchQueue(label: "voice.mic", qos: .userInitiated)

    // The queue's own.
    private var stream: InputStream?
    private var device: String?
    private var avoidBluetooth = true
    private var keepOpen = false
    /// The device list or the default input changed during a take.
    private var stale = false
    private var watchdog: DispatchSourceTimer?

    // Under `lock`: the audio thread writes, everyone reads.
    private let lock = NSLock()
    private var samples: [Float] = []
    /// Absolute index of `samples[0]`.
    private var base: Int64 = 0
    /// When one absolute index was heard.
    private var anchor: (index: Int64, at: UInt64)?
    /// Where the take in progress starts; nil between takes.
    private var keepFrom: Int64?
    /// Where the last take ended: the next one's pre-roll stops there, or
    /// its first words would be the end of the last take again.
    private var lastEnd: Int64 = 0
    /// The start chime, as heard: not speech when deciding if any was said.
    private var chime: Range<Int64>?
    private var lastBufferAt: UInt64 = 0
    private var levelAt = 0.0
    private var levelPower: Float = 0
    private var levelCount = 0

    init() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            address.mSelector = selector
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue) {
                [weak self] _, _ in self?.devicesChanged()
            }
        }
        // A stream from before sleep can come back silent.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.queue.async { self?.restart("woke") } }
    }

    // MARK: Settings

    /// `keepOpen` is "keep the microphone ready" and dictation on.
    func configure(device: String?, avoidBluetooth: Bool, keepOpen: Bool) {
        queue.async { [self] in
            let changed = device != self.device || avoidBluetooth != self.avoidBluetooth
            self.device = device
            self.avoidBluetooth = avoidBluetooth
            self.keepOpen = keepOpen
            if !inTake, !keepOpen || changed { close(changed ? "device changed" : "idle") }
            openForIdle()
        }
    }

    private var inTake: Bool {
        lock.lock()
        defer { lock.unlock() }
        return keepFrom != nil
    }

    /// Kept ready between takes, except over Bluetooth: an open headset
    /// microphone turns its music into a phone call.
    private func openForIdle() {
        guard keepOpen, stream == nil, !inTake, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let first = Devices.order(picked: device, avoidBluetooth: avoidBluetooth).first, !first.bluetooth
        else { return }
        try? open()
    }

    // MARK: Takes

    /// Starts a take at `press`, with the pre-roll when the stream was
    /// already open. `ready` runs on the main thread once audio is arriving,
    /// or with why no microphone would give any.
    func begin(at press: UInt64, ready: @escaping (String?) -> Void) {
        queue.async { [self] in
            var failure: String?
            if stream != nil, quiet > 0.4 { close("stale at the press") }
            if stream == nil {
                do { try open() } catch { failure = error.localizedDescription }
            }
            if failure == nil {
                lock.lock()
                let end = base + Int64(samples.count)
                let from = anchor.map { index(at: press &- UInt64(Microphone.preRoll * 1e9), $0) } ?? end
                keepFrom = min(end, max(base, from, lastEnd))
                chime = nil
                lock.unlock()
            }
            DispatchQueue.main.async { ready(failure) }
        }
    }

    /// `from…to` is the chime, which the microphone may hear.
    func heardChime(from: UInt64, to: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard keepFrom != nil, let anchor else { return }
        let start = index(at: from, anchor)
        chime = start..<max(start, index(at: to, anchor))
    }

    /// Seconds in the take so far.
    var seconds: Double {
        lock.lock()
        defer { lock.unlock() }
        guard let keepFrom else { return 0 }
        return Double(base + Int64(samples.count) - keepFrom) / Microphone.rate
    }

    /// The take so far, or its last `seconds`.
    func snapshot(last seconds: Double? = nil) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let take = slice(to: base + Int64(samples.count))
        guard let seconds else { return Array(take) }
        return Array(take.suffix(Int(seconds * Microphone.rate)))
    }

    /// A finished take, and whether anyone spoke in it.
    struct Recording {
        var samples: [Float] = []
        var silent = true
        var dead = false
        var seconds: Double { Double(samples.count) / Microphone.rate }
    }

    /// Ends the take. With `release`, waits for the audio through the tail
    /// (longer while speech runs into it, bounded if the stream stalls);
    /// without, ends at once. `done` runs on the main thread with the take,
    /// which is all that's kept of it.
    func end(at release: UInt64?, done: @escaping (Recording) -> Void) {
        guard let release else {
            finishTake(through: nil, done: done)
            return
        }
        let started = Clock.now()
        var tail = Microphone.tail
        let floor = noiseFloor()
        func check() {
            lock.lock()
            let written = base + Int64(samples.count)
            let goal = anchor.map { index(at: release + UInt64(tail * 1e9), $0) } ?? written
            let arrived = written >= goal
            let speaking = arrived && level(endingAt: goal) > floor + 12
            lock.unlock()
            let waited = Clock.seconds(started, Clock.now())
            if arrived, speaking, tail < Microphone.maxTail {
                tail = min(Microphone.maxTail, tail + 0.1)
            } else if arrived || waited > tail + 0.1 {
                Log.event("tail", ["ms": Int(tail * 1000), "waitedMs": Int(waited * 1000), "complete": arrived])
                finishTake(through: goal, done: done)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { check() }
        }
        check()
    }

    private func finishTake(through goal: Int64?, done: @escaping (Recording) -> Void) {
        lock.lock()
        let through = goal ?? base + Int64(samples.count)
        var recording = Recording()
        if goal != nil {
            let take = slice(to: through)
            recording.samples = Array(take)
            recording.dead = Audio.dead(recording.samples)
            // The chime alone isn't someone speaking.
            let at = Int(max(keepFrom ?? base, base) - base)
            let heard = chime.map { Int($0.lowerBound - base) - at..<Int($0.upperBound - base) - at }
            recording.silent = Audio.silent(recording.samples, ignoring: heard)
        }
        lastEnd = max(lastEnd, through)
        keepFrom = nil
        chime = nil
        lock.unlock()
        queue.async { [self] in
            if inTake { return }
            if !keepOpen || stale || stream?.bluetooth == true { close(stale ? "device changed" : "take ended") }
            stale = false
            openForIdle()
        }
        done(recording)
    }

    // MARK: Buffer (under `lock`)

    private func index(at time: UInt64, _ anchor: (index: Int64, at: UInt64)) -> Int64 {
        anchor.index + Int64((Double(Int64(bitPattern: time &- anchor.at))) / 1e9 * Microphone.rate)
    }

    private func slice(to end: Int64) -> ArraySlice<Float> {
        guard let keepFrom else { return [] }
        let start = Int(max(0, keepFrom - base))
        let stop = Int(min(Int64(samples.count), max(keepFrom, end) - base))
        return start < stop ? samples[start..<stop] : []
    }

    /// dBFS of the 100 ms ending at `end`.
    private func level(endingAt end: Int64) -> Float {
        let stop = Int(min(Int64(samples.count), end - base))
        let start = max(0, stop - Int(Microphone.rate * 0.1))
        guard start < stop else { return -100 }
        return Audio.decibels(samples[start..<stop])
    }

    /// The quieter end of the take's latest 20 ms frames, to tell speech from
    /// room. Its last 20 s: the room now, whatever the take's length.
    private func noiseFloor() -> Float {
        lock.lock()
        defer { lock.unlock() }
        guard let keepFrom else { return -100 }
        let frame = Int(Microphone.rate * 0.02)
        var levels = [Float]()
        var start = max(Int(max(0, keepFrom - base)), samples.count - Int(Microphone.rate * 20))
        while start + frame <= samples.count {
            levels.append(Audio.decibels(samples[start..<start + frame]))
            start += frame
        }
        guard !levels.isEmpty else { return -100 }
        return levels.sorted()[levels.count / 5]
    }

    /// 16 kHz mono from the stream, on its audio queue.
    private func take(_ chunk: UnsafeBufferPointer<Float>, heard: UInt64) {
        let now = Clock.now()
        lock.lock()
        anchor = (base + Int64(samples.count), heard)
        samples.append(contentsOf: chunk)
        lastBufferAt = now
        let taking = keepFrom != nil
        if !taking, samples.count > Int(Microphone.rate * Microphone.ring * 1.5) {
            let drop = samples.count - Int(Microphone.rate * Microphone.ring)
            samples.removeFirst(drop)
            base += Int64(drop)
        }
        lock.unlock()
        guard taking else { return }
        // Averaged since the last report: one 10 ms buffer alone flickers.
        for sample in chunk { levelPower += sample * sample }
        levelCount += chunk.count
        let media = CACurrentMediaTime()
        guard media - levelAt > 1.0 / 45, levelCount > 0 else { return }
        onLevel?(Audio.level(power: levelPower / Float(levelCount)))
        levelAt = media
        levelPower = 0
        levelCount = 0
    }

    // MARK: Stream (on `queue`)

    /// Seconds since audio last arrived.
    private var quiet: Double {
        lock.lock()
        defer { lock.unlock() }
        return Clock.seconds(lastBufferAt, Clock.now())
    }

    /// The first microphone, in order, that gives audio. The one asked for
    /// gets a second try: a device can refuse while macOS is moving it.
    private func open() throws {
        let choices = Devices.order(picked: device, avoidBluetooth: avoidBluetooth)
        var failure = VoiceError("No microphone")
        for (place, choice) in choices.enumerated() {
            for attempt in 0..<(place == 0 ? 2 : 1) {
                do {
                    if attempt > 0 { usleep(80_000) }
                    try start(choice)
                    let standsIn = device != nil && choice.uid != device
                    DispatchQueue.main.async { [self] in onOpen?(choice.name, standsIn) }
                    return
                } catch {
                    failure = error as? VoiceError ?? VoiceError(error.localizedDescription)
                    Log.event("mic", [
                        "action": "open-failed", "device": choice.name, "attempt": attempt, "error": failure.message,
                    ])
                }
            }
        }
        throw failure
    }

    private func start(_ device: Devices.Device) throws {
        let began = Clock.now()
        let stream = try InputStream(device) { [weak self] chunk, heard in
            self?.take(chunk, heard: heard)
        } onChange: { [weak self] stream, what in
            guard let self else { return }
            self.queue.async { if self.stream === stream { self.restart(what) } }
        }
        do { try stream.start() } catch {
            stream.stop()
            throw error
        }
        self.stream = stream
        watch(true)
        Log.event("mic", [
            "action": "open", "device": device.name, "rate": stream.rate, "channels": stream.channels,
            "ms": Int(Clock.seconds(began, Clock.now()) * 1000),
        ])
    }

    private func close(_ reason: String) {
        guard let stream else { return }
        stream.stop()
        self.stream = nil
        watch(false)
        lock.lock()
        anchor = nil
        if keepFrom == nil {
            samples = []
            base = 0
            lastEnd = 0
        }
        lock.unlock()
        Log.event("mic", ["action": "close", "reason": reason])
    }

    private func restart(_ reason: String) {
        guard stream != nil else { return }
        close(reason)
        if inTake { reopenInTake() } else { openForIdle() }
    }

    /// Mid-take: another microphone takes over at once. None for a second
    /// and the take ends with what it heard.
    private func reopenInTake(_ attempt: Int = 0) {
        guard inTake, stream == nil else { return }
        do { try open() } catch {
            guard attempt < 4 else {
                DispatchQueue.main.async { [self] in onLost?() }
                return
            }
            queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.reopenInTake(attempt + 1) }
        }
    }

    /// Plugged in, unplugged, a new default: picked up now when idle, after
    /// the take otherwise (unless the take's own microphone went).
    private func devicesChanged() {
        if inTake {
            stale = true
            if let stream, !Devices.alive(stream.device) { restart("unplugged") } else { reopenInTake(4) }
        } else if let stream {
            // Only when it changes which one to listen to.
            if Devices.order(picked: device, avoidBluetooth: avoidBluetooth).first?.id != stream.device { restart("devices changed") }
        } else {
            openForIdle()
        }
    }

    /// Reopens a stream that delivers only zeros.
    func reopen() {
        queue.async { [self] in
            guard !inTake else { return }
            restart("digital silence")
        }
    }

    /// Checks an open stream twice a second; nothing runs while it's closed.
    private func watch(_ on: Bool) {
        watchdog?.cancel()
        watchdog = nil
        guard on else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 0.5, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, self.stream != nil, self.quiet > Microphone.quietLimit else { return }
            self.restart("no audio")
        }
        timer.resume()
        watchdog = timer
    }
}

/// One microphone read straight from Core Audio, as 16 kHz mono.
///
/// Not AVAudioEngine: measured on a USB microphone, its first audio comes
/// 290 ms after the press and then in 100 ms lumps; this gives it in 40 ms,
/// every 10 ms. The engine also stopped itself a second into some takes
/// (an output changing) and lost what was said until it was reopened.
final class InputStream: @unchecked Sendable {
    let device: AudioDeviceID
    let bluetooth: Bool
    let rate: Double
    let channels: Int

    private let name: String
    private let queue = DispatchQueue(label: "voice.input", qos: .userInteractive)
    private let onAudio: (UnsafeBufferPointer<Float>, UInt64) -> Void
    private let onChange: (InputStream, String) -> Void
    private let source: AVAudioFormat
    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Microphone.rate, channels: 1, interleaved: false)!
    private let converter: AVAudioConverter
    private var proc: AudioDeviceIOProcID?
    private var watches: [DeviceWatch] = []
    private let first = DispatchSemaphore(value: 0)
    /// The audio queue's own.
    private var began = false

    init(_ device: Devices.Device, onAudio: @escaping (UnsafeBufferPointer<Float>, UInt64) -> Void,
         onChange: @escaping (InputStream, String) -> Void) throws {
        self.device = device.id
        name = device.name
        bluetooth = device.bluetooth
        self.onAudio = onAudio
        self.onChange = onChange
        guard let format = Devices.format(device.id), format.mSampleRate > 0, format.mChannelsPerFrame > 0 else {
            throw VoiceError("\(device.name) isn't responding")
        }
        rate = format.mSampleRate
        channels = Int(format.mChannelsPerFrame)
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target)
        else { throw VoiceError("\(device.name) isn't supported") }
        self.source = source
        self.converter = converter
    }

    /// Starts it and waits for its first audio: a headset can take seconds
    /// to switch to its microphone, a wired one some 40 ms.
    func start() throws {
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { [weak self] _, input, time, _, _ in
            self?.received(input, time)
        }
        guard status == noErr, let proc else { throw VoiceError("\(name) couldn't start") }
        for (selector, scope, what) in [
            (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, "unplugged"),
            (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, "rate changed"),
            (kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput, "format changed"),
        ] {
            watches.append(DeviceWatch(device, selector, scope) { [weak self] in
                guard let self else { return }
                // Some devices announce a rate they already had.
                if selector == kAudioDevicePropertyNominalSampleRate, Devices.format(self.device)?.mSampleRate == self.rate { return }
                self.onChange(self, what)
            })
        }
        guard AudioDeviceStart(device, proc) == noErr else { throw VoiceError("\(name) couldn't start") }
        guard first.wait(timeout: .now() + (bluetooth ? 4 : 1.2)) == .success else {
            throw VoiceError("\(name) isn't responding")
        }
    }

    func stop() {
        watches.forEach { $0.stop() }
        watches = []
        guard let proc else { return }
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        self.proc = nil
    }

    private func received(_ input: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let lead = buffers.first(where: { $0.mData != nil && $0.mNumberChannels > 0 }) else { return }
        let frames = Int(lead.mDataByteSize) / MemoryLayout<Float>.size / Int(lead.mNumberChannels)
        guard frames > 0, let mono = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
              let out = mono.floatChannelData?[0]
        else { return }
        mono.frameLength = AVAudioFrameCount(frames)
        Self.mix(buffers, frames: frames, into: out)

        let capacity = AVAudioFrameCount(Double(frames) * Microphone.rate / rate) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return mono
        }
        guard error == nil, let channel = converted.floatChannelData?[0] else { return }
        let now = Clock.now()
        let valid = time.pointee.mFlags.contains(.hostTimeValid)
        onAudio(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)),
                valid ? Clock.nanos(ticks: time.pointee.mHostTime) ?? now : now)
        if !began {
            began = true
            first.signal()
        }
    }

    /// One or two channels averaged; an interface with many inputs is added
    /// up, as only the one with a microphone in it has anything to say.
    static func mix(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, into out: UnsafeMutablePointer<Float>) {
        for index in 0..<frames { out[index] = 0 }
        var total = 0
        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self),
                  Int(buffer.mDataByteSize) / MemoryLayout<Float>.size >= frames * channels
            else { continue }
            total += channels
            for channel in 0..<channels {
                for index in 0..<frames { out[index] += data[index * channels + channel] }
            }
        }
        let gain: Float = total == 2 ? 0.5 : 1
        for index in 0..<frames { out[index] = min(1, max(-1, out[index] * gain)) }
    }

    /// For `--self-test`: stereo averages, an interface's one live input
    /// comes through at full strength.
    static func checkMix() {
        for (channels, samples, expected) in [
            (2, [0.5, 0.25, -1, 0] as [Float], [0.375, -0.5] as [Float]),
            (4, [0, 0.5, 0, 0, 0, -0.25, 0, 0], [0.5, -0.25]),
        ] {
            var samples = samples
            samples.withUnsafeMutableBytes { bytes in
                let list = AudioBufferList.allocate(maximumBuffers: 1)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
                var out = [Float](repeating: 9, count: 2)
                out.withUnsafeMutableBufferPointer { mix(list, frames: 2, into: $0.baseAddress!) }
                precondition(out == expected, "\(channels) channels mix to one")
            }
        }
    }
}

/// Hears one property of one device change. A C listener found again by
/// number: Swift hands Core Audio a new block each time, so a block listener
/// can't be taken off again, and would outlive its stream.
private final class DeviceWatch: @unchecked Sendable {
    private static let lock = NSLock()
    private static var live: [UInt: () -> Void] = [:]
    private static var next: UInt = 1

    private let id: UInt
    private let device: AudioDeviceID
    private var address: AudioObjectPropertyAddress

    init(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
         _ changed: @escaping () -> Void) {
        self.device = device
        address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        Self.lock.lock()
        id = Self.next
        Self.next += 1
        Self.live[id] = changed
        Self.lock.unlock()
        AudioObjectAddPropertyListener(device, &address, Self.listener, UnsafeMutableRawPointer(bitPattern: id))
    }

    func stop() {
        AudioObjectRemovePropertyListener(device, &address, Self.listener, UnsafeMutableRawPointer(bitPattern: id))
        Self.lock.lock()
        Self.live[id] = nil
        Self.lock.unlock()
    }

    private static let listener: AudioObjectPropertyListenerProc = { _, _, _, reference in
        lock.lock()
        let changed = live[UInt(bitPattern: reference)]
        lock.unlock()
        changed?()
        return noErr
    }
}

enum Audio {
    static func decibels<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return -100 }
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        return 10 * log10(max(power, 1e-10))
    }

    /// Power mapped from -55…0 dBFS onto 0…1.
    static func level(power: Float) -> Float {
        min(1, max(0, (10 * log10(max(power, 1e-10)) + 55) / 55))
    }

    /// No voice in the take: its loudest 30 ms (DC removed) stays under
    /// -50 dBFS. Given silence, models make words up (or read back the
    /// vocabulary), so such a take never reaches one (Hex's
    /// `is_near_silent`, MIT).
    /// `ignoring` is where the start chime was heard.
    static func silent(_ samples: [Float], ignoring chime: Range<Int>? = nil) -> Bool {
        let window = 480
        var loudest: Float = 0
        var start = 0
        while start < samples.count {
            let end = min(start + window, samples.count)
            defer { start += window }
            if let chime, chime.overlaps(start..<end) { continue }
            let frame = samples[start..<end]
            let mean = frame.reduce(0, +) / Float(frame.count)
            let power = frame.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(frame.count)
            loudest = max(loudest, power)
        }
        return 10 * log10(max(loudest, 1e-12)) < -50
    }

    /// Every sample exactly zero: not a quiet room but a stream gone dead
    /// (a call app holding the device, a muted input).
    static func dead(_ samples: [Float]) -> Bool {
        !samples.isEmpty && samples.allSatisfy { $0 == 0 }
    }

    /// Any audio file, as 16 kHz mono floats.
    static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Microphone.rate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(
                  pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw VoiceError("Unsupported audio file.") }
        try file.read(into: input)
        let capacity = AVAudioFrameCount(Double(input.frameLength) * Microphone.rate / file.processingFormat.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw VoiceError("Unsupported audio file.")
        }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

/// The Mac's microphones.
enum Devices {
    struct Device {
        var id: AudioDeviceID
        var uid: String
        var name: String
        var transport: UInt32 = 0

        var bluetooth: Bool {
            transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        }
        var builtIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
        /// Made by software (a loopback, a call app's): never a microphone
        /// to fall back on.
        var made: Bool {
            [kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate]
                .contains(transport)
        }
    }

    /// The microphones to try, best first: the picked one, the system's
    /// default (after the built-in one when that default is a headset and
    /// headsets are avoided: narrowband, slow to wake), the built-in one,
    /// then any other real one.
    static func order(picked: String?, avoidBluetooth: Bool) -> [Device] {
        order(all(), picked: picked, defaultID: defaultID(), avoidBluetooth: avoidBluetooth)
    }

    static func order(_ devices: [Device], picked: String?, defaultID: AudioDeviceID?, avoidBluetooth: Bool) -> [Device] {
        let current = devices.first { $0.id == defaultID }
        let own = devices.first(where: \.builtIn)
        var wanted = [devices.first { picked != nil && $0.uid == picked }]
        wanted += avoidBluetooth && current?.bluetooth == true ? [own, current] : [current, own]
        wanted += devices.filter { !$0.made && !$0.bluetooth } + devices.filter { !$0.made && $0.bluetooth }
        var seen = Set<AudioDeviceID>()
        return wanted.compactMap { $0 }.filter { seen.insert($0.id).inserted }
    }

    /// The shape of the audio a device gives.
    static func format(_ id: AudioDeviceID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &format) == noErr ? format : nil
    }

    static func alive(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }

    static func all() -> [Device] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids.compactMap { id in
            guard hasInput(id), let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName)
            else { return nil }
            return Device(id: id, uid: uid, name: name, transport: transport(id))
        }
    }

    static func defaultUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr
        else { return nil }
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { list.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, list) == noErr else { return false }
        let buffers = UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let value
        else { return nil }
        return value.takeRetainedValue() as String
    }
}

extension Devices {
    static func defaultID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != 0
        else { return nil }
        return id
    }

    private static func transport(_ id: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }
}
