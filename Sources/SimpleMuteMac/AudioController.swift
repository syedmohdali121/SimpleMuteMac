import CoreAudio
import Foundation
import SimpleMuteCore

/// Mutes every input device through the CoreAudio HAL.
///
/// This is the layer that actually guarantees silence: no permission, about 1.5 ms of
/// writes for a typical set of devices, and it cannot be undone by whichever app is
/// capturing. Teams rewrites input *volume* when it joins a meeting (measured: 0.88 to
/// 1.00) but leaves the mute property alone, which is why mute is preferred, why the
/// volume fallback re-asserts itself, and why every write is confirmed by reading back.
///
/// The decisions live in `MuteEngine`; this type is the CoreAudio half — device
/// discovery, property access, and the listeners that keep the icon current without
/// polling anything.
final class AudioController: AudioBackend {

    private static let baselineKey = "muteBaseline"
    private static let deafKey = "devicesIgnoringWrites"

    private lazy var engine = MuteEngine(backend: self)

    /// Fires when any input device starts or stops being captured, and when the set of
    /// devices changes. This is what turns the menu bar icon green.
    var onInputActivityChange: (() -> Void)?

    /// Fires when a device that nothing was capturing from starts being captured. That
    /// edge is what a meeting starting looks like from here, and it is the moment worth
    /// asking Teams what it thinks its own mute state is.
    ///
    /// Separate from `onInputActivityChange`, which also fires for capture stopping and
    /// for the device list changing, and which stays true throughout when a second app
    /// joins a microphone that was already open.
    var onCaptureStarted: (() -> Void)?

    /// Fires when a device lost the mute we put on it and neither the mute property nor
    /// the volume could close it again. The app is then wrong about the microphone, and
    /// the user has to be told rather than left believing the icon.
    var onMuteLost: (() -> Void)?

    /// Fires when a microphone something is listening through lost the mute we put on
    /// it, once the mute is back on. Teams is usually what took it off — it writes its
    /// own mute into the device, so unmuting inside Teams clears ours — and whether that
    /// was the user is for whoever can ask Teams to find out.
    var onReopenedWhileMuted: (() -> Void)?

    /// Fires when a microphone something is listening through reads muted while the app
    /// says live: muted from inside Teams, which writes that into the device too, or
    /// left muted by something else on the device a call has just started using.
    var onSilencedWhileLive: (() -> Void)?

    /// What each device can do, resolved once per device-list change. Probing this on
    /// every keypress cost tens of milliseconds against about 1.5 ms for the writes.
    private struct CachedDevice {
        var info: AudioDeviceInfo
        var name: String
        var volumeTargets: [VolumeTarget]
        /// It plays as well as records (a headset, a virtual meeting device), so running
        /// says nothing on its own about anyone recording from it.
        var hasOutput: Bool
    }

    /// Where a device's input level can be written. Some devices expose no writable
    /// `VolumeScalar` channel but do accept the AudioHardwareService virtual main
    /// volume, so both are probed before a device is declared unmutable.
    private struct VolumeTarget {
        var selector: AudioObjectPropertySelector
        var element: UInt32
    }

    /// kAudioHardwareServiceDeviceProperty_VirtualMainVolume, not exposed to Swift.
    private static let virtualMainVolume: AudioObjectPropertySelector = 0x766d7663  // 'vmvc'

    /// Where snapshots read the devices; serial, so each compares with the one before.
    private let snapshotQueue = DispatchQueue(label: "io.github.syedmohdali121.simplemutemac.audio.snapshot",
                                              qos: .utility)
    /// The devices the last snapshot saw.
    private var lastSnapshotSignature: String?
    /// Goes up with every mute or capture change, so a snapshot can tell it was overtaken.
    private var snapshotEpoch = 0
    private let deferQueue = DispatchQueue(label: "io.github.syedmohdali121.simplemutemac.audio.deferred",
                                           qos: .userInitiated)
    private var cache: [UInt32: CachedDevice] = [:]
    private var order: [UInt32] = []
    private var activityListeners: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    private var volumeGuards: [AudioDeviceID: (block: AudioObjectPropertyListenerBlock,
                                               address: AudioObjectPropertyAddress)] = [:]
    private var muteListeners: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    /// Every input level, so a level-only mute undone elsewhere reaches the icon. Keyed by
    /// device and control, so a control that failed to register is tried again.
    private var levelListeners: [String: (device: AudioDeviceID, block: AudioObjectPropertyListenerBlock,
                                          address: AudioObjectPropertyAddress)] = [:]
    /// Each audio process's input running state and input devices: recording that starts
    /// on, or moves to, a device already running for playback changes nothing the device
    /// itself reports.
    private var processListeners: [AudioObjectID: [(block: AudioObjectPropertyListenerBlock,
                                                    address: AudioObjectPropertyAddress)]] = [:]
    private var levelRenderPending = false
    /// Every audio process's input state and devices are listened to. Until then a
    /// recording starting on a device already playing could go unheard, so the playback
    /// filter stays off.
    private var processWatchComplete = false
    private var processListWatched = false
    #if E2E
    /// Listener callbacks by kind, for the e2e harness's idle check.
    private(set) var wakeups: [String: Int] = [:]
    #endif
    private func woke(_ kind: String) {
        #if E2E
        wakeups[kind, default: 0] += 1
        #endif
    }

    init() {
        refreshCache()
        engine.onLog = { Log.write($0) }
        engine.onBaselineChange = { [weak self] baseline in self?.persist(baseline) }
        engine.seedDeafDevices(Set(UserDefaults.standard.stringArray(forKey: Self.deafKey) ?? []))
        engine.onDeafDevicesChange = { uids in
            Log.write("devices ignoring writes: \(uids.sorted())")
            // Per-process aggregates carry the client's pid in their UID, so they never
            // recur and remembering one helps nobody. Left in, the list grew by a few
            // entries every session and was never read usefully again.
            let durable = uids.filter { !MuteEngine.isEphemeral($0) }
            UserDefaults.standard.set(durable.sorted(), forKey: Self.deafKey)
        }
        // Listening first, then reading, then recovering: whether a call is going on decides
        // whether a recovered mute may be lifted, and a change before the listeners were
        // in place would be heard by no one.
        observeDeviceList()
        observeProcesses()
        // The device list again, now a change to it is heard: one in between was not.
        refreshCache()
        refreshActivityListeners()
        refreshInputActivity()
        recoverFromCrashIfNeeded()
        logSnapshot("launch", full: true)
    }

    // MARK: - Public surface

    var isMuted: Bool { engine.isMuted }

    @discardableResult
    func setMuted(_ muted: Bool) -> Bool {
        userMuteChanges += 1
        snapshotEpoch += 1
        return engine.setMuted(muted)
    }

    /// Clears a mute something else left on a microphone in use, for when the app and
    /// Teams both say live. Returns what it opened.
    func openCapturingDevices() -> [String] { engine.openCapturingDevices() }

    /// True while any app is capturing from any input device — the same signal behind
    /// the orange dot macOS shows in the menu bar.
    ///
    /// Stored rather than probed. Asking the HAL costs a round trip per device, a
    /// Bluetooth headset answers slowly, and this is read several times per redraw.
    /// The listeners below already tell us exactly when it changes.
    private(set) var isInputActive = false
    private var capturingDevices: Set<UInt32> = []
    /// Every device that captured since the session was last closed, by UID: CoreAudio
    /// can hand a departed device's id to a different one, so ids are only trusted for
    /// what is on the list right now.
    private var sessionDevices: Set<String> = []
    /// Devices the last closed session used that were still silent when it closed, by UID.
    private var leftoverDevices: Set<String> = []
    /// The last device-list read failed or left a device out, so `order` may be
    /// missing devices.
    private var enumerationFailed = false
    /// A device's running state did not read on the last pass.
    private var activityReadFailed = false

    /// Fires when a device's mute property changes, from anywhere.
    var onMuteChange: (() -> Void)?

    /// Asks the HAL again rather than trusting the cache, for a decision that must not
    /// act ahead of a listener callback still queued behind it. The device list is
    /// reloaded too: a headset that just appeared is muted along with the rest before
    /// anything decides the call is over.
    ///
    /// nil when idle could not be confirmed — the device list or a device's running
    /// state did not read. A failed read is not evidence that nothing is listening.
    func recheckInputActivity() -> Bool? {
        let was = isInputActive
        reconcileDevices()
        if isInputActive != was { onInputActivityChange?() }
        if isInputActive { return true }
        if enumerationFailed || activityReadFailed { return nil }
        return false
    }

    /// Closes the session and names the devices it used that are still silent — muted,
    /// or with their input level at zero — whoever did it. A device the session never
    /// touched is not asked about, so a microphone the user keeps muted on purpose does
    /// not count.
    @discardableResult
    func closeSession() -> [String] {
        // Leftovers from earlier sessions stay while their device is connected and
        // still silent; a later call on another microphone says nothing about them.
        // Devices still wearing a mute of ours, because restoring them failed, are
        // leftovers too, whether or not the call used them.
        let awaitingRestore = Set(order.compactMap { cache[$0]?.info.uid }.filter { engine.baseline[$0] != nil })
        var candidates = leftoverDevices.union(sessionDevices).union(awaitingRestore)
        // An incomplete device list says nothing about which devices are gone.
        if !enumerationFailed { candidates.formIntersection(currentUIDs) }
        leftoverDevices = candidates.filter { isSilent(uid: $0) != false }
        sessionDevices = uids(capturingDevices)
        return names(ids(leftoverDevices))
    }

    /// Whether a leftover mute is the whole story: with nothing listening, any
    /// leftover; while something listens, only if every device in use is a silent
    /// leftover. One live microphone among them means the user can be heard, and the
    /// icon and the shortcut must treat the call as live.
    ///
    /// Read from the hardware each time. A leftover confirmed open again — unmuted
    /// here or elsewhere — is forgotten, so muting it on purpose later does not bring
    /// it back as a leftover.
    var hasLeftoverMute: Bool {
        // A device missing from an incomplete list may still be there, and muted.
        if !enumerationFailed { leftoverDevices.formIntersection(currentUIDs) }
        leftoverDevices = leftoverDevices.filter { isSilent(uid: $0) != false }
        guard !capturingDevices.isEmpty else {
            return leftoverDevices.contains { isSilent(uid: $0) == true }
        }
        return capturingDevices.allSatisfy { id in
            guard let uid = cache[id]?.info.uid else { return false }
            return leftoverDevices.contains(uid) && isSilent(id) == true
        }
    }

    private var currentUIDs: Set<String> { Set(order.compactMap { cache[$0]?.info.uid }) }
    private func uids(_ ids: Set<UInt32>) -> Set<String> { Set(ids.compactMap { cache[$0]?.info.uid }) }
    private func ids(_ uids: Set<String>) -> Set<UInt32> { Set(order.filter { cache[$0].map { uids.contains($0.info.uid) } ?? false }) }

    /// As `isSilent`, for a device known by UID; nil while it is not on the list.
    private func isSilent(uid: String) -> Bool? {
        guard let id = order.first(where: { cache[$0]?.info.uid == uid }) else { return nil }
        return isSilent(id)
    }

    /// True when the device is muted, or every input level it exposes reads zero; false
    /// when it is confirmed open; nil when the mute or a level could not be read — kept
    /// as a leftover and asked again, never taken as open. One channel at zero beside
    /// a live one is not silence.
    private func isSilent(_ id: UInt32) -> Bool? {
        var address = muteAddress()
        if AudioObjectHasProperty(id, &address) {
            guard let muted = Self.readMute(id) else { return nil }
            if muted { return true }
        }
        let targets = cache[id]?.volumeTargets ?? []
        guard !targets.isEmpty else { return false }
        var allZero = true
        for target in targets {
            guard let level = Self.readLevel(id, target) else { return nil }
            if level > 0.0001 { allZero = false }
        }
        return allZero
    }

    private func refreshInputActivity() {
        let previous = capturingDevices
        // One read per device, used for both the state and whether it can be trusted:
        // a second pass could disagree with the first.
        var running: Set<UInt32> = []
        var failed = false
        let recorded = devicesRecorded()
        for id in order {
            switch runningState(id) {
            case true?:
                // Running only to play (music on a headset) is not a microphone in use.
                if let recorded, cache[id]?.hasOutput == true, !recorded.contains(id) { continue }
                running.insert(id)
            case nil:
                failed = true
                // A process says it records from it: that holds whatever the device says.
                if recorded?.contains(id) == true { running.insert(id) }
            case false?: break
            }
        }
        activityReadFailed = failed
        capturingDevices = running
        isInputActive = !capturingDevices.isEmpty
        sessionDevices.formUnion(uids(capturingDevices))
        let started = capturingDevices.subtracting(previous)
        let stopped = previous.subtracting(capturingDevices)
        if !started.isEmpty || !stopped.isEmpty {
            snapshotEpoch += 1
            let (on, off, now) = (names(started), names(stopped), names(capturingDevices))
            Log.write("capture: started \(on) stopped \(off) now \(now), app muted=\(engine.isMuted)")
        }
        if !started.isEmpty {
            captureStarts += 1
            // What each device actually holds at the moment a call opens it is the one
            // reading that can tell a mute that never landed from one undone later.
            logSnapshot("capture started")
            onCaptureStarted?()
            // A call opening on a device that something else left muted, with the app
            // saying live: the icon goes green over a microphone nobody can hear.
            if !engine.isMuted, started.contains(where: { mute(of: $0) == true }) {
                onSilencedWhileLive?()
            }
        }
    }

    /// Inputs in use that the hardware does not confirm silent while the app is muted: a
    /// device ignoring the mute, or one whose mute or levels do not read.
    var unconfirmedInputs: [String] {
        guard engine.isMuted else { return [] }
        return names(capturingDevices.filter { !confirmedSilent($0) })
    }

    /// What the device's own controls read back, never assumed. Silent by its mute, by a
    /// main level at zero, or by every input channel's level at zero: channels 1 and 2 at
    /// zero beside a live channel 3 are not silence. The virtual main level counts only
    /// where the channels cannot be read, since it covers the preferred layout. An
    /// aggregate (made by macOS for one app, or in Audio MIDI Setup) has no controls of
    /// its own: it is silent when every device inside it that has inputs is, and one it
    /// cannot account for is not.
    private func confirmedSilent(_ id: UInt32) -> Bool {
        Self.confirmedSilent(id, known: Set(cache.keys))
    }

    /// The same, off the main thread: `known` is the devices the cache held, taken there.
    /// `mute`: the device's mute as already read, so a log line and its verdict agree.
    private static func confirmedSilent(_ id: UInt32, known: Set<UInt32>, depth: Int = 0,
                                        mute: Bool?? = nil) -> Bool {
        switch isAggregate(id) {
        case nil: return false
        case true?:
            guard depth == 0, let inside = objects(id, kAudioAggregateDevicePropertyActiveSubDeviceList)
            else { return false }
            var inputs: [UInt32] = []
            for member in inside {
                guard let hasInput = streams(member, kAudioDevicePropertyScopeInput) else { return false }
                if hasInput { inputs.append(member) }
            }
            return !inputs.isEmpty && inputs.allSatisfy { known.contains($0) && confirmedSilent($0, known: known, depth: 1) }
        case false?: break
        }
        if (mute ?? readMute(id)) == true { return true }
        if let level = readLevel(id, mainLevel), level <= 0.0001 { return true }
        let channels = inputChannels(id)
        let levels = channels > 0 ? (1...channels).map { readLevel(id, channelLevel($0)) } : []
        if !levels.isEmpty, levels.allSatisfy({ $0 != nil }) { return levels.allSatisfy { $0! <= 0.0001 } }
        if let level = readLevel(id, virtualMainLevel), level <= 0.0001 { return true }
        return false
    }

    private static let mainLevel = VolumeTarget(selector: kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain)
    private static let virtualMainLevel = VolumeTarget(selector: virtualMainVolume, element: kAudioObjectPropertyElementMain)
    private static func channelLevel(_ channel: UInt32) -> VolumeTarget {
        VolumeTarget(selector: kAudioDevicePropertyVolumeScalar, element: channel)
    }

    /// Every control `confirmedSilent` can read on the device, and the aggregate's member
    /// list: each is listened to, so red never outlives what proved it.
    private func confirmationControls(_ id: UInt32) -> [AudioObjectPropertyAddress] {
        var controls = [Self.mainLevel, Self.virtualMainLevel]
        let channels = Self.inputChannels(id)
        if channels > 0 { controls += (1...channels).map(Self.channelLevel) }
        var addresses = controls.map(volumeAddress).filter { address in
            var address = address
            return AudioObjectHasProperty(id, &address)
        }
        if Self.isAggregate(id) == true {
            addresses.append(AudioObjectPropertyAddress(mSelector: kAudioAggregateDevicePropertyActiveSubDeviceList,
                                                        mScope: kAudioObjectPropertyScopeGlobal,
                                                        mElement: kAudioObjectPropertyElementMain))
        }
        return addresses
    }

    /// How many input channels the device has, from its input stream configuration.
    private static func inputChannels(_ id: UInt32) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + $1.mNumberChannels }
    }

    private func names(_ ids: Set<UInt32>) -> [String] {
        order.filter(ids.contains).map { cache[$0]?.name ?? "#\($0)" }
    }

    /// Called on quit and from the signal handlers. A HAL mute outlives the process
    /// that set it, so skipping this leaves the microphone dead with nothing in the
    /// macOS UI to explain it.
    func restoreOnExit() {
        Log.write("exit: muted=\(engine.isMuted) baseline=\(engine.baseline.keys.sorted())")
        // `isMuted` is not the question. A device can be wearing a mute of ours while
        // the app believes the microphone is live, and that is precisely the state that
        // must not be allowed to outlive the process. A baseline still holding entries
        // means a restore is owed, whatever the flag says.
        guard engine.isMuted || !engine.baseline.isEmpty else { return }
        engine.setMuted(false)
    }

    /// Clears the mute on every input device, whatever put it there, and forgets the
    /// devices that only ever ignored us. The escape hatch for a microphone that is
    /// silent with nothing in the macOS UI to explain it.
    func forceUnmuteEverything() {
        Log.write("force unmute everything")
        snapshotEpoch += 1
        engine.setMuted(false)
        for id in order {
            stopVolumeGuard(id)
            _ = setMute(id, false)
            if let level = volume(of: id), level <= 0.0001 { _ = setVolume(id, 1.0) }
        }
    }

    // MARK: - AudioBackend

    func inputDevices() -> [AudioDeviceInfo] { order.compactMap { cache[$0]?.info } }

    func name(of id: UInt32) -> String { cache[id]?.name ?? "#\(id)" }

    func mute(of id: UInt32) -> Bool? { Self.readMute(id) }

    private static func readMute(_ id: UInt32) -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr
        else { return nil }
        return value != 0
    }

    func setMute(_ id: UInt32, _ muted: Bool) -> Bool {
        guard cache[id]?.info.muteSettable == true else { return false }
        var address = muteAddress()
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(id, &address, 0, nil,
                                          UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    func volume(of id: UInt32) -> Float? { Self.readVolume(id, cache[id]?.volumeTargets ?? []) }

    private static func readVolume(_ id: UInt32, _ targets: [VolumeTarget]) -> Float? {
        for target in targets {
            if let level = readLevel(id, target) { return level }
        }
        return nil
    }

    private static func readLevel(_ id: UInt32, _ target: VolumeTarget) -> Float? {
        var address = AudioObjectPropertyAddress(mSelector: target.selector,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: target.element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr
        else { return nil }
        return value
    }

    func setVolume(_ id: UInt32, _ volume: Float) -> Bool {
        var applied = false
        for target in cache[id]?.volumeTargets ?? [] {
            var address = volumeAddress(target)
            var value = Float32(volume)
            if AudioObjectSetPropertyData(id, &address, 0, nil,
                                          UInt32(MemoryLayout<Float32>.size), &value) == noErr {
                applied = true
            }
        }
        return applied
    }

    /// Keeps a volume-muted device at zero, because Teams raises input gain when it
    /// joins a meeting and would otherwise quietly reopen the microphone.
    ///
    /// Our own write fires this notification too, so the test has to be "is the level
    /// above zero" and never "did something change". The strike count is the backstop
    /// for a device that never settles: after a few failed corrections the guard
    /// removes itself instead of spinning against coreaudiod.
    func startVolumeGuard(_ id: UInt32) {
        guard volumeGuards[id] == nil, let targets = cache[id]?.volumeTargets,
              let first = targets.first else { return }
        var strikes = 0
        var address = volumeAddress(first)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.engine.isMuted else { return }
            guard let value = self.volume(of: id), value > 0.0001 else {
                strikes = 0
                return
            }
            strikes += 1
            let name = self.cache[id]?.name ?? "#\(id)"
            guard strikes <= 5 else {
                // The one way this guard can leave a microphone open behind a red icon.
                Log.write("⚠︎ volume guard: \(name) keeps rising (\(value)), GIVING UP — device is live", level: .error, console: "volume guard gave up: a device keeps raising its level")
                self.stopVolumeGuard(id)
                return
            }
            Log.write("volume guard: \(name) raised to \(value) while muted, back to 0 (strike \(strikes))")
            _ = self.setVolume(id, 0)
        }
        if AudioObjectAddPropertyListenerBlock(id, &address, DispatchQueue.main, block) == noErr {
            volumeGuards[id] = (block, address)
        }
    }

    /// Read from the same listener-maintained set as `isInputActive`. Probing the HAL
    /// here would put a round trip per device back onto the keypress.
    func isCapturing(_ id: UInt32) -> Bool { capturingDevices.contains(id) }

    /// A device in use is muted, whoever muted it.
    var isCaptureSilent: Bool { capturingDevices.contains { mute(of: $0) == true } }

    /// The devices nobody is listening through are silenced just after the keypress
    /// returns instead of during it. Writing to a Bluetooth or virtual device costs
    /// many times what the built-in microphone does, and none of it affects whether
    /// you are audible right now.
    func deferWork(_ work: @escaping () -> Void) {
        deferQueue.async(execute: work)
    }

    func stopVolumeGuard(_ id: UInt32) {
        // The address is kept alongside the block. Looking it up in the cache again
        // failed for any device that had already left the cache, and because the entry
        // was removed first the listener then stayed registered for good — bound to an
        // id CoreAudio is free to hand to a different device.
        guard let guarded = volumeGuards.removeValue(forKey: id) else { return }
        var address = guarded.address
        AudioObjectRemovePropertyListenerBlock(id, &address, DispatchQueue.main, guarded.block)
    }

    // MARK: - Persistence

    /// Stored as a plain property list rather than JSON. This runs inside the keypress
    /// — the baseline has to reach disk before the device is written, or a crash in
    /// between leaves a mute nothing will undo — and JSONEncoder measured about a
    /// millisecond even for a single entry.
    private func persist(_ baseline: [String: MuteEngine.Baseline]) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer {
            Timing.note(String(format: "    persist %.2f ms (%d devices)",
                               Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6,
                               baseline.count), level: .debug)
        }
        guard !baseline.isEmpty else {
            UserDefaults.standard.removeObject(forKey: Self.baselineKey)
            return
        }
        var plist: [String: [String: Any]] = [:]
        for (uid, entry) in baseline {
            var fields: [String: Any] = ["m": entry.muted]
            if let volume = entry.volume { fields["v"] = Double(volume) }
            plist[uid] = fields
        }
        UserDefaults.standard.set(plist, forKey: Self.baselineKey)
    }

    private func recoverFromCrashIfNeeded() {
        var saved: [String: MuteEngine.Baseline] = [:]
        if let plist = UserDefaults.standard.dictionary(forKey: Self.baselineKey) {
            for (uid, value) in plist {
                guard let fields = value as? [String: Any],
                      let muted = fields["m"] as? Bool else { continue }
                saved[uid] = MuteEngine.Baseline(muted: muted,
                                                 volume: (fields["v"] as? Double).map(Float.init))
            }
        } else if let data = UserDefaults.standard.data(forKey: Self.baselineKey),
                  let legacy = try? JSONDecoder().decode([String: MuteEngine.Baseline].self,
                                                         from: data) {
            // Written by an earlier build; restore it, then it is gone for good.
            saved = legacy
        }
        guard !saved.isEmpty else { return }
        let activityKnown = !activityReadFailed && !enumerationFailed
        snapshotEpoch += 1
        if engine.restore(from: saved, activityKnown: activityKnown) {
            // Kept only for not knowing whether a call is on: once idle is confirmed, the
            // mute goes as it would have.
            if !activityKnown { recheckRecovery(saved, changes: userMuteChanges, attempt: 1) }
            return
        }
        flagUnreopened(saved)
    }

    /// A restore that did not take, read back from the devices rather than taken from the
    /// writes' answers, leaves a mute nothing shows: a leftover, shown and cleared like any
    /// other. Only a device that was open before and is silent now: one that was silent
    /// before is as the user left it.
    private func flagUnreopened(_ saved: [String: MuteEngine.Baseline]) {
        let notReopened = Set(saved.filter { uid, was in
            let wasOpen = !was.muted && (was.volume ?? 1) > 0.0001
            return wasOpen && isSilent(uid: uid) != false
        }.keys)
        if !notReopened.isEmpty {
            leftoverDevices.formUnion(notReopened)
            Log.write("crash recovery: \(notReopened.sorted()) did not reopen, shown as leftovers")
        }
    }

    /// Every mute or unmute asked of this controller: a recovery waiting to lift its mute
    /// stands down once the user has done either.
    private var userMuteChanges = 0
    /// Every time capture started on some device.
    private var captureStarts = 0

    /// Idle has to hold, as at the end of any call: one idle reading can be a meeting app
    /// switching inputs, with the next one opening live.
    private static let recoveryIdleGrace: TimeInterval = 5

    private func recheckRecovery(_ saved: [String: MuteEngine.Baseline], changes: Int, attempt: Int,
                                 idleSince starts: Int? = nil) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (starts == nil ? 2 : Self.recoveryIdleGrace)) { [weak self] in
            guard let self, self.engine.isMuted, self.userMuteChanges == changes else { return }
            switch self.recheckInputActivity() {
            case false? where starts == nil || starts != self.captureStarts:
                // Idle now: confirmed only if it holds through the grace, with no capture
                // starting meanwhile.
                self.recheckRecovery(saved, changes: changes, attempt: attempt + 1, idleSince: self.captureStarts)
            case false?:
                Log.write("crash recovery: idle held for \(Int(Self.recoveryIdleGrace)) s, lifting the recovered mute")
                self.snapshotEpoch += 1
                self.engine.setMuted(false)
                self.flagUnreopened(saved)
                self.onMuteChange?()
            case nil where attempt < 15:
                self.recheckRecovery(saved, changes: changes, attempt: attempt + 1)
            default:
                break // a call is on (its end lifts the mute), or idle never confirmed: it stays, shown
            }
        }
    }

    // MARK: - Device discovery

    private func refreshCache() {
        let devices = enumerateInputDevices()
        var next: [UInt32: CachedDevice] = [:]
        var nextOrder: [UInt32] = []
        for device in devices {
            guard let uid = uid(of: device) else {
                enumerationFailed = true
                continue
            }
            let targets = volumeTargets(device)
            next[device] = CachedDevice(
                info: AudioDeviceInfo(id: device, uid: uid,
                                      muteSettable: isMuteSettable(device),
                                      hasWritableVolume: !targets.isEmpty),
                name: name(of: device) ?? uid,
                volumeTargets: targets,
                hasOutput: hasStreams(device, kAudioDevicePropertyScopeOutput))
            nextOrder.append(device)
        }
        cache = next
        order = nextOrder
    }

    private func enumerateInputDevices() -> [AudioDeviceID] {
        enumerationFailed = true
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &address, 0, nil, &size) == noErr else { return [] }
        enumerationFailed = false
        guard size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &ids) == noErr else {
            enumerationFailed = true
            return []
        }
        return ids.filter { hasInputChannels($0) }
    }

    /// Whether the device has input channels. A failed read leaves the device out and
    /// marks the list incomplete, since it may well be a microphone.
    private func hasInputChannels(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else {
            enumerationFailed = true
            return false
        }
        guard size > 0 else { return false }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer) == noErr else {
            enumerationFailed = true
            return false
        }
        let list = buffer.assumingMemoryBound(to: AudioBufferList.self)
        var channels: UInt32 = 0
        withUnsafePointer(to: &list.pointee.mBuffers) { pointer in
            for buffer in UnsafeBufferPointer(start: pointer, count: Int(list.pointee.mNumberBuffers)) {
                channels += buffer.mNumberChannels
            }
        }
        return channels > 0
    }

    /// UIDs are stable across reboots; AudioDeviceIDs are not, and the baseline has to
    /// survive in UserDefaults.
    private func uid(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFTypeRef?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private func name(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFTypeRef?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private func isMuteSettable(_ device: AudioDeviceID) -> Bool {
        var address = muteAddress()
        return isSettable(device, &address)
    }

    /// The master element covers every channel, so stop there when it is writable.
    /// Falls back to the virtual main volume, the only writable level on some USB and
    /// aggregate devices.
    private func volumeTargets(_ device: AudioDeviceID) -> [VolumeTarget] {
        var targets: [VolumeTarget] = []
        for channel: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = volumeAddress(VolumeTarget(selector: kAudioDevicePropertyVolumeScalar,
                                                     element: channel))
            guard isSettable(device, &address) else { continue }
            targets.append(VolumeTarget(selector: kAudioDevicePropertyVolumeScalar,
                                        element: channel))
            if channel == kAudioObjectPropertyElementMain { break }
        }
        guard targets.isEmpty else { return targets }

        var address = AudioObjectPropertyAddress(mSelector: Self.virtualMainVolume,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        if isSettable(device, &address) {
            targets.append(VolumeTarget(selector: Self.virtualMainVolume,
                                        element: kAudioObjectPropertyElementMain))
        }
        return targets
    }

    private func isSettable(_ device: AudioDeviceID,
                            _ address: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr
            && settable.boolValue
    }

    // MARK: - Listeners

    private func observeDeviceList() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main
        ) { [weak self] _, _ in
            guard let self else { return }
            self.reconcileDevices()
            self.onInputActivityChange?()
        }
    }

    private func reconcileDevices() {
        let before = Self.topology(order.compactMap { cache[$0] })
        refreshCache()
        if Self.topology(order.compactMap { cache[$0] }) != before { snapshotEpoch += 1 }
        Log.write("device list: \(order.compactMap { cache[$0]?.name })")
        // A device plugged in while muted must be muted too, or it hands back a
        // live microphone the user believes is off.
        engine.adoptNewDevices()
        refreshActivityListeners()
        refreshInputActivity()
        // A headset plugged in while nothing records still gets its full listing.
        logSnapshot("devices changed", onlyIfChanged: true)
    }

    private func refreshActivityListeners() {
        let devices = Set(order)
        for (device, block) in activityListeners where !devices.contains(device) {
            var address = runningAddress()
            AudioObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
            activityListeners.removeValue(forKey: device)
        }
        for device in devices where activityListeners[device] == nil {
            var address = runningAddress()
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                self.woke("running")
                self.refreshInputActivity()
                self.onInputActivityChange?()
            }
            if AudioObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block) == noErr {
                activityListeners[device] = block
            }
        }
        refreshMuteListeners(devices)
        refreshLevelListeners(devices)
    }

    private func observeProcesses() {
        guard #available(macOS 14.0, *) else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        // Without this one, a process starting to record is never heard of: the playback
        // filter stays off, and every running device counts.
        processListWatched = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main
        ) { [weak self] _, _ in
            self?.woke("processList")
            self?.refreshProcessListeners()
            self?.processInputChanged()
        } == noErr
        if !processListWatched { Log.write("capture: the audio process list cannot be listened to, playback filter off", level: .error, console: "the audio process list cannot be listened to") }
        refreshProcessListeners()
    }

    private func refreshProcessListeners() {
        guard #available(macOS 14.0, *) else { return }
        // A failed read says nothing about which processes are gone: keep listening, but
        // the list being watched may be out of date.
        guard let list = Self.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        else {
            processWatchComplete = false
            return
        }
        let processes = Set(list)
        // Only a process that no longer exists is let go: removing and adding again on a
        // live object risks a listener CoreAudio does not take back.
        for (process, listeners) in processListeners where !processes.contains(process) && !Self.exists(process) {
            for listener in listeners {
                var address = listener.address
                AudioObjectRemovePropertyListenerBlock(process, &address, DispatchQueue.main, listener.block)
            }
            processListeners.removeValue(forKey: process)
        }
        let watched = [(kAudioProcessPropertyIsRunningInput, kAudioObjectPropertyScopeGlobal),
                       (kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput)]
        defer {
            processWatchComplete = processListWatched
                && processes.allSatisfy { (processListeners[$0]?.count ?? 0) == watched.count }
        }
        for process in processes where (processListeners[process]?.count ?? 0) < watched.count {
            var listeners = processListeners[process] ?? []
            for (selector, scope) in watched where !listeners.contains(where: { $0.address.mSelector == selector }) {
                var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                         mElement: kAudioObjectPropertyElementMain)
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    self?.woke("processInput")
                    self?.processInputChanged()
                }
                if AudioObjectAddPropertyListenerBlock(process, &address, DispatchQueue.main, block) == noErr {
                    listeners.append((block, address))
                }
            }
            processListeners[process] = listeners
        }
    }

    /// Whether the object is still there: a read of its class fails once it is gone.
    private static func exists(_ object: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyClass, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = AudioClassID(0)
        var size = UInt32(MemoryLayout<AudioClassID>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }

    /// Only a duplex device's capture can turn on this way; the rest change their own
    /// running state, which is listened to already.
    private func processInputChanged() {
        let was = capturingDevices
        refreshInputActivity()
        if capturingDevices != was { onInputActivityChange?() }
    }

    private func refreshLevelListeners(_ devices: Set<UInt32>) {
        for (key, listener) in levelListeners where !devices.contains(listener.device) && !Self.exists(listener.device) {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(listener.device, &address, DispatchQueue.main, listener.block)
            levelListeners.removeValue(forKey: key)
        }
        for device in devices {
            for control in confirmationControls(device) {
                let key = "\(device):\(control.mSelector):\(control.mScope):\(control.mElement)"
                guard levelListeners[key] == nil else { continue }
                var address = control
                let membership = control.mSelector == kAudioAggregateDevicePropertyActiveSubDeviceList
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    self?.woke(membership ? "membership" : "level")
                    // A member joining or leaving can change what is recording, too.
                    if membership { self?.processInputChanged() }
                    self?.levelChanged()
                }
                if AudioObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block) == noErr {
                    levelListeners[key] = (device, block, address)
                }
            }
        }
    }

    /// Meeting apps ride input gain constantly; one redraw per burst is plenty.
    private func levelChanged() {
        guard !levelRenderPending else { return }
        levelRenderPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.levelRenderPending = false
            self?.onMuteChange?()
        }
    }

    /// Watches the mute property of every input device, and puts back a mute of ours
    /// that something else took off.
    ///
    /// Nothing else here would notice a device losing its mute to someone else — a
    /// driver resetting on a format change, a headset switching profile, another app —
    /// and that is exactly the case where the icon stays red while the microphone is
    /// open. The decision lives in `MuteEngine.reassertMute`; this only relays.
    private func refreshMuteListeners(_ devices: Set<UInt32>) {
        for (device, block) in muteListeners where !devices.contains(device) {
            var address = muteAddress()
            AudioObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
            muteListeners.removeValue(forKey: device)
        }
        for device in devices where muteListeners[device] == nil {
            var address = muteAddress()
            guard AudioObjectHasProperty(device, &address) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                let name = self.cache[device]?.name ?? "#\(device)"
                let mute = self.mute(of: device)
                let value: String = mute.map { String($0) } ?? "nil"
                Log.write("mute property: \(name) -> \(value) (app muted=\(self.engine.isMuted))")
                let inUse = self.capturingDevices.contains(device)
                switch self.engine.reassertMute(device, now: ProcessInfo.processInfo.systemUptime) {
                case .notNeeded:
                    // None of our own writes mutes a device in use while the app says
                    // live — an unmute opens it, and isMuted is already true by the time
                    // a mute's notification lands here — so this came from outside.
                    if inUse, mute == true, !self.engine.isMuted { self.onSilencedWhileLive?() }
                case .remuted, .fellBackToVolume:
                    self.logSnapshot("after putting back the mute on \(name)", after: 0.3, full: true)
                    if inUse { self.onReopenedWhileMuted?() }
                case .failed:
                    self.logSnapshot("mute lost on \(name)", full: true)
                    self.onMuteLost?()
                }
                self.onMuteChange?()
            }
            if AudioObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block) == noErr {
                muteListeners[device] = block
            }
        }
    }

    // MARK: - Diagnostics

    /// Writes what the input devices actually hold right now, read from the HAL rather
    /// than from anything the app remembers. The line to look for is a capturing device
    /// marked LIVE while the app says muted: that is being heard. Its mirror, SILENT
    /// while the app says live, is a call that cannot hear you under a green icon.
    ///
    /// One line about the microphones in use, unless `full`, verbose logging, a ⚠︎, a
    /// change in the devices since the last one, or not knowing which are in use calls for
    /// every device (`SnapshotFormat`). `onlyIfChanged`: nothing written unless the devices
    /// changed or one does not match; they are read either way.
    ///
    /// A reading overtaken by a mute or capture change while it was being taken says so,
    /// and its ⚠︎ is not an error: it compares the hardware with a state already gone.
    ///
    /// The list is taken here on the main thread, where the cache lives, and the reads
    /// happen elsewhere so a slow Bluetooth device never lands on the keypress. `done`
    /// runs on the main thread once the line is queued for the log.
    func logSnapshot(_ reason: String, after delay: TimeInterval = 0, full: Bool = false,
                     onlyIfChanged: Bool = false, done: ((SnapshotFormat.Reading) -> Void)? = nil) {
        let devices = order.compactMap { cache[$0] }
        let capturing = capturingDevices
        let captureKnown = !activityReadFailed && !enumerationFailed
        let muted = engine.isMuted
        let baseline = engine.baseline
        let deaf = engine.deafDevices
        let verbose = Settings.verboseLoggingUntil != nil
        let epoch = snapshotEpoch
        let known = Set(cache.keys)
        snapshotQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            let read: [SnapshotFormat.Device] = devices.map { device in
                let id = device.info.id
                // Read once, for what the line shows and for its verdict alike.
                let mute = Self.readMute(id)
                // Silence judged as the icon judges it, every channel and every device inside
                // an aggregate, so the log's ⚠︎ and the icon agree.
                return SnapshotFormat.Device(
                    id: id, name: device.name, uid: device.info.uid,
                    mute: mute, volume: Self.readVolume(id, device.volumeTargets),
                    muteSettable: device.info.muteSettable, volumeWritable: device.info.hasWritableVolume,
                    capturing: capturing.contains(id), ignoresWrites: deaf.contains(device.info.uid),
                    hasBaseline: baseline[device.info.uid] != nil,
                    confirmedSilent: Self.confirmedSilent(id, known: known, mute: .some(mute)))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let reading = SnapshotFormat.Reading(reason: reason, appMuted: muted, devices: read,
                                                     captureKnown: captureKnown, superseded: self.snapshotEpoch != epoch)
                let signature = SnapshotFormat.signature(read)
                let warning = SnapshotFormat.hasWarning(read, appMuted: muted)
                let changed = signature != self.lastSnapshotSignature
                // An overtaken reading may hold devices already gone: it does not set what
                // the next one is compared with.
                if !reading.superseded { self.lastSnapshotSignature = signature }
                if !onlyIfChanged || changed || warning {
                    let line = SnapshotFormat.render(reading, full: full || verbose || warning || changed)
                    if warning && !reading.superseded {
                        Log.write(line, level: .error, console: "a microphone does not match the app's mute")
                    } else {
                        Log.write(line)
                    }
                }
                done?(reading)
            }
        }
    }

    /// The same as `SnapshotFormat.signature`, from the cache, without reading a device:
    /// whether a device change was a change in the set. (A snapshot still reads them all,
    /// even when it is not: a mismatch is reported either way.)
    private static func topology(_ devices: [CachedDevice]) -> String {
        SnapshotFormat.signature(devices.map {
            SnapshotFormat.Device(id: $0.info.id, name: $0.name, uid: $0.info.uid, mute: nil, volume: nil,
                                  muteSettable: $0.info.muteSettable, volumeWritable: $0.info.hasWritableVolume,
                                  capturing: false, ignoresWrites: false, hasBaseline: false)
        })
    }

    /// nil when the HAL did not answer.
    /// The devices some process is recording from right now, from macOS's per-process
    /// audio objects, with the devices under any aggregate it records through. A process
    /// that only plays can still list a duplex device for input, so only one whose input
    /// is running counts. nil when this cannot be read; running alone decides then.
    private func devicesRecorded() -> Set<UInt32>? {
        guard #available(macOS 14.0, *), processWatchComplete else { return nil }
        guard let processes = Self.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        else { return nil }
        // Every process in this very list must be listened to, or one that starts recording
        // on a device already playing would go unheard.
        guard processes.allSatisfy({ (processListeners[$0]?.count ?? 0) == 2 }) else { return nil }
        var devices: Set<UInt32> = []
        for process in processes {
            var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running)
            // Gone between the list and this read: not recording. Any other failure leaves
            // the picture incomplete, and an incomplete picture must never read as idle.
            if status == kAudioHardwareBadObjectError { continue }
            guard status == noErr else { return nil }
            guard running != 0 else { continue }
            guard let used = Self.objects(process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)
            else { return nil }
            if used.isEmpty {
                // Input running through no device it names. corespeechd ("Hey Siri") does
                // this all the time, measured; anything else doing it is unknown.
                if Self.bundleID(of: process) == "com.apple.CoreSpeech" { continue }
                return nil
            }
            for device in used {
                devices.insert(device)
                guard let aggregate = Self.isAggregate(device) else { return nil }
                if aggregate {
                    guard let inside = Self.objects(device, kAudioAggregateDevicePropertyActiveSubDeviceList) else { return nil }
                    devices.formUnion(inside)
                }
            }
        }
        return devices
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

    private static func bundleID(of process: AudioObjectID) -> String? {
        guard #available(macOS 14.0, *) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// Whether the device has streams in `scope`; nil when that does not read.
    private static func streams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return nil }
        return size > 0
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard out.isEmpty || AudioObjectGetPropertyData(object, &address, 0, nil, &size, &out) == noErr else { return nil }
        return out
    }

    private func hasStreams(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private func runningState(_ device: AudioDeviceID) -> Bool? {
        var address = runningAddress()
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr
        else { return nil }
        return value != 0
    }

    // MARK: - Addresses

    private func muteAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                   mScope: kAudioDevicePropertyScopeInput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func volumeAddress(_ target: VolumeTarget) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: target.selector,
                                   mScope: kAudioDevicePropertyScopeInput,
                                   mElement: target.element)
    }

    private func runningAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
