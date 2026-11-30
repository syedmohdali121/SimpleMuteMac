import AVFoundation
import CoreAudio
import Foundation

/// The Mac's input devices, read and written straight through CoreAudio: what the app did,
/// seen from outside it.
struct InputDevice: CustomStringConvertible {
    let id: AudioObjectID
    let uid: String
    let name: String
    var description: String { name }

    /// Every input device that reads; one that does not is left out.
    static func all() -> [InputDevice] { enumerate(strict: false) ?? [] }

    /// nil when the device list, or any device's description, does not read: for deciding
    /// whether it is safe to quit SimpleMuteMac, where not knowing must refuse.
    static func checkedAll() -> [InputDevice]? { enumerate(strict: true) }

    private static func enumerate(strict: Bool) -> [InputDevice]? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return nil }
        var failed = false
        let devices: [InputDevice] = ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioDevicePropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr else {
                failed = true
                return nil
            }
            guard streamSize > 0 else { return nil }
            guard let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else {
                failed = true
                return nil
            }
            return InputDevice(id: id, uid: uid, name: name)
        }
        return failed && strict ? nil : devices
    }

    static func named(uid: String) -> InputDevice? { all().first { $0.uid == uid } }

    /// The UIDs of the inputs some process is recording from now (macOS 14+), with the
    /// devices inside any aggregate it records through. Playing to a duplex device does not
    /// count. nil when anything in that does not read: not knowing is never idle.
    static func recording() -> Set<String>? {
        guard #available(macOS 14.0, *) else { return nil }
        guard let devices = checkedAll(),
              let processes = objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        else { return nil }
        var ids: Set<AudioObjectID> = []
        for process in processes {
            var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running)
            // Gone between the list and this read: not recording.
            if status == kAudioHardwareBadObjectError { continue }
            guard status == noErr else { return nil }
            guard running != 0 else { continue }
            guard let used = objects(process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)
            else { return nil }
            for device in used {
                ids.insert(device)
                // An aggregate's members must read, or the picture is incomplete.
                guard let aggregate = isAggregate(device) else { return nil }
                if aggregate {
                    guard let inside = objects(device, kAudioAggregateDevicePropertyActiveSubDeviceList) else { return nil }
                    ids.formUnion(inside)
                }
            }
        }
        return Set(devices.filter { ids.contains($0.id) }.map(\.uid))
    }

    /// nil when its class does not read.
    private static func isAggregate(_ device: AudioObjectID) -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyClass, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = AudioClassID(0)
        var size = UInt32(MemoryLayout<AudioClassID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value == kAudioAggregateDeviceClassID
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard ids.isEmpty || AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids
    }

    static var defaultInput: InputDevice? {
        get {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var id = AudioObjectID(0)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
            return all().first { $0.id == id }
        }
    }

    static func setDefaultInput(_ device: InputDevice) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = device.id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// nil: the device has no mute.
    /// Something is running it: recording from it, or (a duplex device) playing to it.
    /// nil when that does not read.
    var running: Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private func level(_ element: UInt32) -> Float? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// Silent by what its own controls read: its mute, its main level, or every input
    /// channel's level. The runner's own judgement, to hold the app's against.
    var silentByControls: Bool {
        if muted == true { return true }
        if let main = level(kAudioObjectPropertyElementMain), main <= 0.0001 { return true }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return false }
        let channels = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(UInt32(0)) { $0 + $1.mNumberChannels }
        guard channels > 0 else { return false }
        return (1...channels).allSatisfy { level($0).map { $0 <= 0.0001 } ?? false }
    }

    /// It plays as well as records.
    var hasOutput: Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    var muted: Bool? {
        var address = muteAddress
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    /// Something other than SimpleMuteMac changing the device's mute.
    func setMuted(_ muted: Bool) -> Bool {
        var address = muteAddress
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}

/// Records from the default input, as a meeting app would, and measures what actually
/// arrives: the proof that a mute is silence, not just a flag.
final class Capture {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var peak: Float = 0
    private var buffers = 0
    /// Each buffer's arrival and loudest sample, since `mark()`.
    private var trace: [(at: Date, peak: Float)] = []
    let device: InputDevice?

    /// From `device`, or the default input.
    init(device chosen: InputDevice? = nil) throws {
        device = chosen ?? InputDevice.defaultInput
        let input = engine.inputNode
        if let chosen {
            var id = chosen.id
            AudioUnitSetProperty(input.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                 &id, UInt32(MemoryLayout<AudioObjectID>.size))
            // Measured: a tap installed straight after switching the device often never
            // runs; a moment's wait, and the format read again, and it does.
            Thread.sleep(forTimeInterval: 0.2)
            _ = input.outputFormat(forBus: 0)
            // Whatever arrives is attributed to this device: it had better be the one.
            var bound = AudioObjectID(0)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            AudioUnitGetProperty(input.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &bound, &size)
            guard bound == chosen.id else { throw E2EError("could not record from \(chosen) (bound to #\(bound))") }
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self, let channels = buffer.floatChannelData else { return }
            var local: Float = 0
            // Interleaved or not: stride is the step between one channel's samples.
            let stride = buffer.stride
            for channel in 0..<Int(buffer.format.channelCount) {
                for i in 0..<Int(buffer.frameLength) { local = max(local, abs(channels[channel][i * stride])) }
            }
            self.lock.lock()
            self.peak = max(self.peak, local); self.buffers += 1
            // Kept continuously, so a check can look back to the moment of the action.
            self.trace.append((Date(), local))
            if self.trace.count > 4000 { self.trace.removeFirst(self.trace.count - 4000) }
            self.lock.unlock()
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// The loudest sample over the next `seconds`, and whether any audio arrived at all.
    func peak(over seconds: TimeInterval) -> (peak: Float, buffers: Int) {
        lock.lock(); peak = 0; buffers = 0; lock.unlock()
        Thread.sleep(forTimeInterval: seconds)
        lock.lock(); defer { lock.unlock() }
        return (peak, buffers)
    }

    /// How long after `since` sound kept arriving, over the next `seconds`: audio already
    /// captured when the mute lands is still on its way. nil: no audio arrived at all.
    /// `buffers` counts only those that arrived after the check began: the action may be
    /// long past (a relaunch, a wake), and old silence proves nothing about now.
    func silence(since: Date, watching seconds: TimeInterval) -> (lastSound: TimeInterval, buffers: Int)? {
        let checking = Date()
        let until = max(since.addingTimeInterval(seconds), checking.addingTimeInterval(1))
        Thread.sleep(forTimeInterval: max(0, until.timeIntervalSinceNow))
        lock.lock(); defer { lock.unlock() }
        let window = trace.filter { $0.at >= since }
        let fresh = window.filter { $0.at >= checking }.count
        guard fresh > 0 else { return nil }
        // Any non-zero sample at all, on any channel.
        let loud = window.filter { $0.peak > 0 }.map { $0.at.timeIntervalSince(since) }
        return (loud.max() ?? 0, fresh)
    }

    /// Whether audio is really arriving: the runner's own evidence that this device can be
    /// recorded from here, whatever the app says.
    func arriving(within seconds: TimeInterval) -> Bool {
        waitFor(seconds) { [self] in
            lock.lock(); defer { lock.unlock() }
            return trace.contains { $0.at.timeIntervalSinceNow > -0.3 }
        }
    }

    deinit { stop() }
}

/// An aggregate input device, as made in Audio MIDI Setup, around one real microphone.
/// It has no mute of its own. Destroyed when done.
final class Aggregate {
    let device: InputDevice
    private let id: AudioObjectID

    init(around inner: InputDevice) throws {
        let uid = "io.github.syedmohdali121.simplemute.e2e.aggregate"
        let description: [String: Any] = [
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceNameKey: "SimpleMuteE2E Aggregate",
            kAudioAggregateDeviceIsPrivateKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: inner.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: inner.uid]],
        ]
        var id = AudioObjectID(0)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
        guard status == noErr else { throw E2EError("could not create an aggregate device (\(status))") }
        self.id = id
        guard let found = wait(3, { InputDevice.named(uid: uid) }) else {
            AudioHardwareDestroyAggregateDevice(id)
            throw E2EError("the aggregate device did not appear")
        }
        device = found
        // Listed before its microphone is wired in: recording at once gets nothing.
        Thread.sleep(forTimeInterval: 1)
    }

    func destroy() { AudioHardwareDestroyAggregateDevice(id) }
}

/// Plays silence to one device's output, recording nothing: a headset playing music.
final class Playback {
    private let engine = AVAudioEngine()

    init(to device: InputDevice) throws {
        var id = device.id
        AudioUnitSetProperty(engine.outputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                             &id, UInt32(MemoryLayout<AudioObjectID>.size))
        var bound = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioUnitGetProperty(engine.outputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &bound, &size)
        guard bound == device.id else { throw E2EError("could not play to \(device) (bound to #\(bound))") }
        let format = engine.outputNode.inputFormat(forBus: 0)
        let source = AVAudioSourceNode(format: format) { _, _, _, list in
            for buffer in UnsafeMutableAudioBufferListPointer(list) { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        try engine.start()
    }

    func stop() { engine.stop() }
    deinit { stop() }
}
