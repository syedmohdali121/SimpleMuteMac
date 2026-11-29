import Foundation
import SimpleMuteCore

/// One end-to-end check. `run` throws `Skip` when this Mac cannot do it (no permission, no
/// second input), and records failures in the context rather than stopping at the first.
struct Scenario {
    let name: String
    let summary: String
    let run: (Context) throws -> Void
}

struct Skip: Error { let reason: String }

final class Context {
    let quick: Bool
    private(set) var failures: [String] = []
    private(set) var notes: [String] = []
    private var capture: Capture?

    init(quick: Bool) { self.quick = quick }

    func expect(_ condition: Bool, _ what: @autoclosure () -> String) {
        if !condition { failures.append(what()) }
    }

    func note(_ text: String) { notes.append(text) }

    var state: Hook.State { get throws { try Hook.state() } }

    // MARK: The microphone, as a meeting app uses it

    /// Starts recording from `device` (or the default input) and waits for the app to notice.
    @discardableResult
    func startCall(on device: InputDevice? = nil) throws -> InputDevice {
        if capture == nil { capture = try Capture(device: device) }
        guard let device = capture?.device else { throw Skip(reason: "no default input device") }
        expect(waitFor(6) { (try? Hook.state().capturing(device.uid)) == true },
               "the app did not see \(device) start capturing")
        return device
    }

    /// Records from `device` if it can be recorded from here, trying twice: some devices
    /// stop at once (a meeting app's virtual device with its app closed, an aggregate
    /// still settling). Whether recording works is this Mac's business, not the app's.
    func tryCall(on device: InputDevice) -> Bool {
        for _ in 0..<2 {
            endCall()
            capture = try? Capture(device: device)
            if waitFor(2, { (try? Hook.state().capturing(device.uid)) == true }) {
                Thread.sleep(forTimeInterval: 0.5)
                if (try? Hook.state().capturing(device.uid)) == true { return true }
            }
        }
        endCall()
        return false
    }

    func endCall() {
        capture?.stop()
        capture = nil
    }

    /// The longest sound may keep arriving after a mute: what was already captured when it
    /// landed. Measured with the built-in microphone (SPEC, Phase 5a baseline).
    static let muteLatency: TimeInterval = 0.25

    /// Muted means the device says so, the app says so, and nothing but zeros arrives once
    /// the audio already on its way is through. Called right after the action that mutes.
    func expectSilent(_ device: InputDevice, _ when: String, since acted: Date = Date(),
                      allowing latency: TimeInterval = Context.muteLatency) throws {
        expect(waitFor(2) { device.muted == true }, "\(when): \(device) is not muted (mute=\(String(describing: device.muted)))")
        expect(try state.muted, "\(when): the app does not say muted")
        guard let capture else { return }
        guard let heard = capture.silence(since: acted, watching: 1.5) else {
            return expect(false, "\(when): no audio arrived at all")
        }
        latencies.append(heard.lastSound)
        expect(heard.lastSound <= latency,
               String(format: "%@: sound kept arriving %.0f ms after the mute", when, heard.lastSound * 1000))
    }

    /// How long after each mute sound still arrived, for the report.
    private(set) var latencies: [TimeInterval] = []

    func expectLive(_ device: InputDevice, _ when: String) throws {
        expect(waitFor(2) { device.muted == false }, "\(when): \(device) is still muted")
        expect(try !state.muted, "\(when): the app still says muted")
        if let capture {
            let heard = capture.peak(over: 1)
            expect(heard.peak > 0.0002, "\(when): nothing audible arrived (peak \(heard.peak)); a silent room?")
        }
    }

    /// Every scenario starts and ends unmuted, with no call.
    func reset() {
        endCall()
        if let state = try? Hook.state(), state.muted { _ = try? Hook.menu() }
        _ = waitFor(2) { (try? Hook.state().muted) == false }
    }
}

enum Scenarios {
    static let all: [Scenario] = [
        Scenario(name: "idle-cpu", summary: "no call: about 0% CPU", run: idleCPU),
        Scenario(name: "toggle", summary: "mute and unmute in a call, through the menu path", run: toggle),
        Scenario(name: "shortcut-keys", summary: "the shortcut, pressed as real keys, both ways", run: shortcutKeys),
        Scenario(name: "single-key", summary: "the single key, tapped as a real key, both ways", run: singleKey),
        Scenario(name: "amber-unconfirmed", summary: "muted, recording from another input: red only if the hardware confirms it", run: amberUnconfirmed),
        Scenario(name: "playback-only", summary: "playing to a duplex device is not a microphone in use; recording on it is", run: playbackOnly),
        Scenario(name: "trigger-broken", summary: "a way to mute stops working: badge until the menu is seen; menu says why", run: triggerBroken),
        Scenario(name: "outside-unmute", summary: "something else unmutes the device while muted: put back", run: outsideUnmute),
        Scenario(name: "input-switch", summary: "the default input changes mid-call while muted", run: inputSwitch),
        Scenario(name: "sleep-wake", summary: "sleep and wake notifications while muted", run: sleepWake),
        Scenario(name: "quit-restores", summary: "quit while muted in a call: the microphone is given back", run: quitRestores),
        Scenario(name: "crash-recovers", summary: "killed while muted: mid-call relaunch keeps the mute; after the call, gives it back", run: crashRecovers),
    ]

    static func idleCPU(_ c: Context) throws {
        let pid = try c.state.pid
        Thread.sleep(forTimeInterval: 3)
        let wokeBefore = try c.state.raw["wakeups"] as? [String: Int] ?? [:]
        let seconds: TimeInterval = c.quick ? 10 : 60
        guard let before = AppProcess.cpuSeconds(pid) else { throw Skip(reason: "cannot read the app's CPU time") }
        Thread.sleep(forTimeInterval: seconds)
        let used = (AppProcess.cpuSeconds(pid) ?? before) - before
        let percent = used / seconds * 100
        c.note(String(format: "%.3f%% CPU over %.0f s (%.3f s used)", percent, seconds, used))
        let woke = (try c.state.raw["wakeups"] as? [String: Int] ?? [:]).map { ($0.key, $0.value - (wokeBefore[$0.key] ?? 0)) }
            .filter { $0.1 > 0 }.sorted { $0.0 < $1.0 }
        c.note("listener wakeups: " + (woke.isEmpty ? "none" : woke.map { "\($0.0) \($0.1)" }.joined(separator: ", ")))
        c.expect(percent < 0.5, String(format: "idle CPU %.2f%% is over 0.5%%", percent))
    }

    static func toggle(_ c: Context) throws {
        let mic = try c.startCall()
        try Hook.menu()
        try c.expectSilent(mic, "after mute")
        try Hook.menu()
        try c.expectLive(mic, "after unmute")
    }

    static func shortcutKeys(_ c: Context) throws {
        guard Keys.trusted else { throw Skip(reason: "this terminal needs Accessibility to post keys") }
        let shortcut = try c.state.shortcut
        let mic = try c.startCall()
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        try c.expectSilent(mic, "after the shortcut")
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        try c.expectLive(mic, "after the shortcut again")
    }

    static func singleKey(_ c: Context) throws {
        guard Keys.trusted else { throw Skip(reason: "this terminal needs Accessibility to post keys") }
        guard let key = SingleKey(rawValue: try c.state.singleKey) else { throw Skip(reason: "no single key set") }
        let mic = try c.startCall()
        Keys.tap(key)
        try c.expectSilent(mic, "after a tap of \(key.rawValue)")
        Thread.sleep(forTimeInterval: 0.5)
        Keys.tap(key)
        try c.expectLive(mic, "after another tap")
    }

    /// Red only when every input in use confirms the mute; amber, naming it, otherwise.
    /// Each device gets its own call, muted inside it: a call that ends clears the mute.
    static func amberUnconfirmed(_ c: Context) throws {
        guard let mic = InputDevice.defaultInput else { throw Skip(reason: "no default input") }
        // An aggregate has no mute of its own: silent because the microphone inside is.
        let aggregate = try Aggregate(around: mic)
        defer { aggregate.destroy() }
        if c.tryCall(on: aggregate.device) {
            try Hook.menu()
            try c.expectSilent(mic, "recording through \(aggregate.device)")
            let state = try c.state
            c.note("through \(aggregate.device): app \"\(state.summary)\"")
            c.expect(state.unconfirmed.isEmpty, "an aggregate around a muted \(mic) is called unconfirmed (\"\(state.summary)\")")
            try Hook.menu()
            c.endCall()
        } else {
            c.note("could not record through \(aggregate.device) here: not checked")
        }
        try c.startCall()
        try Hook.menu()
        try c.expectSilent(mic, "muted on \(mic)")
        c.expect(try c.state.unconfirmed.isEmpty, "\(mic) confirms the mute, yet the app calls it unconfirmed")
        try Hook.menu()
        c.endCall()
        // A device that does not take the mute, where one can be recorded from here.
        for other in InputDevice.all() where other.uid != mic.uid && other.uid != aggregate.device.uid
            && !other.uid.hasPrefix("CADefaultDeviceAggregate") {
            guard c.tryCall(on: other) else {
                c.note("\(other) stops at once when recorded from here (its app is not running?): not checked")
                continue
            }
            try Hook.menu()
            Thread.sleep(forTimeInterval: 0.5)
            let now = try c.state
            c.note("recording from \(other): device mute=\(String(describing: other.muted)), app \"\(now.summary)\"")
            if other.muted == true {
                c.expect(now.unconfirmed.isEmpty, "\(other) is muted, yet the app calls it unconfirmed")
            } else {
                c.expect(now.unconfirmed.contains(other.name), "\(other) is not muted, yet the app does not say so")
            }
            try Hook.menu()
            c.endCall()
        }
    }

    /// macOS keeps a process's input marked running while it still plays to the same duplex
    /// device after it stops recording, so only the start is checked (SPEC, Phase 5a).
    static func playbackOnly(_ c: Context) throws {
        guard let duplex = InputDevice.all().first(where: { $0.hasOutput && !$0.uid.hasPrefix("CADefaultDeviceAggregate") })
        else { throw Skip(reason: "no input device here also plays") }
        let player = try Playback(to: duplex)
        defer { player.stop() }
        Thread.sleep(forTimeInterval: 2)
        let state = try c.state
        c.note("playing to \(duplex): app \"\(state.summary)\"")
        c.expect(!state.capturing(duplex.uid) && !state.inputActive, "playing to \(duplex) counted as the microphone in use")
        // Recording starts on a device already running for playback: nothing about the
        // device changes, only the process's input.
        try c.startCall(on: duplex)
        c.endCall()
    }

    static func triggerBroken(_ c: Context) throws {
        guard Keys.trusted else { throw Skip(reason: "this terminal needs Accessibility to post keys") }
        defer { _ = try? Hook.send(["do": "repairTriggers"]) }
        var state = try c.state
        c.expect(state.triggerProblems.isEmpty && !state.badge, "starting with a problem already: \(state.triggerProblems)")
        c.expect(!state.visible, "the icon is shown with nothing listening")
        let shortcut = state.shortcut

        _ = try Hook.send(["do": "breakTrigger", "what": "shortcut"])
        state = try c.state
        c.note("shortcut broken: \(state.triggerProblems)")
        c.expect(state.badge && state.visible, "the shortcut stopped working, yet no badge on a visible icon")
        c.expect(state.triggerProblems.first?.hasPrefix("Shortcut") == true, "the menu does not name the shortcut")
        let mic = try c.startCall()
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        Thread.sleep(forTimeInterval: 0.5)
        c.expect(try !c.state.muted && mic.muted == false, "the broken shortcut still muted")
        c.endCall()
        Thread.sleep(forTimeInterval: 0.5)

        _ = try Hook.send(["do": "menuOpened"])
        state = try c.state
        c.expect(!state.badge, "the badge stayed after the menu was opened")
        c.expect(!state.triggerProblems.isEmpty, "the problem is gone from the menu while still broken")

        if !state.singleKey.isEmpty {
            _ = try Hook.send(["do": "breakTrigger", "what": "singleKey"])
            state = try c.state
            c.note("single key broken too: \(state.triggerProblems)")
            c.expect(state.badge, "a second problem did not bring the badge back")
            c.expect(state.triggerProblems.count == 2, "both problems are not listed: \(state.triggerProblems)")
        }

        _ = try Hook.send(["do": "repairTriggers"])
        state = try c.state
        c.expect(state.triggerProblems.isEmpty && !state.badge, "repaired, yet still reported: \(state.triggerProblems)")
        try c.startCall()
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        try c.expectSilent(mic, "the repaired shortcut")
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        try c.expectLive(mic, "the repaired shortcut again")
    }

    static func outsideUnmute(_ c: Context) throws {
        let mic = try c.startCall()
        try Hook.menu()
        try c.expectSilent(mic, "after mute")
        let opened = Date()
        c.expect(mic.setMuted(false), "could not unmute \(mic) from outside")
        let back = waitFor(3) { mic.muted == true }
        c.expect(back, "the outside unmute of \(mic) was not put back within 3 s")
        c.note(String(format: "device mute put back %.0f ms after the outside unmute", Date().timeIntervalSince(opened) * 1000))
        // Sound is heard from the outside unmute until the mute is back, plus what is on its way.
        try c.expectSilent(mic, "after the outside unmute", since: opened, allowing: 0.5)
    }

    static func inputSwitch(_ c: Context) throws {
        guard let original = InputDevice.defaultInput else { throw Skip(reason: "no default input") }
        guard let other = InputDevice.all().first(where: { $0.uid != original.uid && !$0.uid.hasPrefix("CADefaultDeviceAggregate") })
        else { throw Skip(reason: "only one input device on this Mac") }
        defer { _ = InputDevice.setDefaultInput(original) }
        try c.startCall()
        try Hook.menu()
        try c.expectSilent(original, "muted on \(original)")
        c.endCall()
        c.expect(InputDevice.setDefaultInput(other), "could not make \(other) the default input")
        try c.startCall()
        Thread.sleep(forTimeInterval: 1)
        let state = try c.state
        c.expect(state.muted, "after switching to \(other): the app no longer says muted")
        c.note("on \(other): device mute=\(String(describing: other.muted)), app summary \"\(state.summary)\"")
        if state.capturing(other.uid), other.muted != true {
            c.expect(state.unconfirmed.contains(other.name), "on \(other), not muted: the app shows a confirmed mute")
        }
        c.endCall()
        c.expect(InputDevice.setDefaultInput(original), "could not switch back to \(original)")
        try c.startCall()
        try c.expectSilent(original, "back on \(original)")
        try Hook.menu()
        try c.expectLive(original, "after unmute")
    }

    static func sleepWake(_ c: Context) throws {
        let mic = try c.startCall()
        try Hook.menu()
        try c.expectSilent(mic, "after mute")
        for name in ["NSWorkspaceWillSleepNotification", "NSWorkspaceScreensDidSleepNotification", "NSWorkspaceDidWakeNotification"] {
            try Hook.notify(name)
        }
        Thread.sleep(forTimeInterval: 3)
        try c.expectSilent(mic, "after sleep and wake")
        try Hook.menu()
        try c.expectLive(mic, "after unmute")
    }

    static func quitRestores(_ c: Context) throws {
        let mic = try c.startCall()
        try Hook.menu()
        try c.expectSilent(mic, "after mute")
        let pid = try c.state.pid
        c.expect(AppProcess.signal(pid, SIGTERM), "the app did not quit on SIGTERM")
        c.expect(waitFor(2) { mic.muted == false }, "after quitting, \(mic) was left muted")
        c.endCall()
        _ = try AppProcess.launch()
    }

    static func crashRecovers(_ c: Context) throws {
        let mic = try c.startCall()
        try Hook.menu()
        try c.expectSilent(mic, "after mute")
        // Killed mid-call, and relaunched while the call goes on.
        c.expect(AppProcess.signal(try c.state.pid, SIGKILL), "the app did not die on SIGKILL")
        c.note("right after the kill: \(mic) mute=\(String(describing: mic.muted))")
        var state = try AppProcess.launch()
        Thread.sleep(forTimeInterval: 2)
        state = try c.state
        c.note("relaunched in the call: app muted=\(state.muted), \(mic) mute=\(String(describing: mic.muted)), \"\(state.summary)\"")
        // The user was muted: a relaunch must not open the microphone mid-call.
        try c.expectSilent(mic, "relaunched in the call")
        c.expect(state.raw["visible"] as? Bool ?? false, "relaunched in the call: the muted icon is not shown")
        try Hook.shortcut()
        try c.expectLive(mic, "the kept mute, unmuted with the shortcut")
        try Hook.shortcut()
        try c.expectSilent(mic, "muted again")
        state = try c.state
        // Killed again, and relaunched after the call ended.
        c.expect(AppProcess.signal(state.pid, SIGKILL), "the app did not die on the second SIGKILL")
        c.endCall()
        state = try AppProcess.launch()
        Thread.sleep(forTimeInterval: 2)
        state = try c.state
        let visible = state.raw["visible"] as? Bool ?? false
        c.note("relaunched after the call: app muted=\(state.muted) leftover=\(state.raw["leftover"] ?? "?") visible=\(visible), \(mic) mute=\(String(describing: mic.muted))")
        c.expect(mic.muted == false || visible,
                 "relaunched after the call: \(mic) is muted and nothing on screen says so")
        if mic.muted == true { _ = mic.setMuted(false) }
    }
}
