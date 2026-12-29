import AppKit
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

/// A carried-forward issue, checked on every run: reported, never counted as a failure.
struct KnownIssue: Error { let reproduced: Bool; let what: String }

final class Context {
    let quick: Bool
    /// The real Teams and Zoom, rather than the stand-ins.
    let real: Bool
    private(set) var failures: [String] = []
    private(set) var notes: [String] = []
    private var capture: Capture?

    init(quick: Bool, real: Bool) { self.quick = quick; self.real = real }

    func expect(_ condition: Bool, _ what: @autoclosure () -> String) {
        if !condition { failures.append(what()) }
    }

    func note(_ text: String) { notes.append(text) }

    /// Another scenario that was chosen too and needs the same meeting: run in it, rather
    /// than starting a second one.
    var sharesMeeting = false
    struct Part {
        let seconds: TimeInterval
        let failures: [String], notes: [String]
        let issue: KnownIssue?, skip: Skip?
    }
    private(set) var part: Part?

    /// What `run` records is its own, not this scenario's.
    func part(_ run: () throws -> Void) {
        let started = Date(), failuresBefore = failures.count, notesBefore = notes.count
        var issue: KnownIssue?, skip: Skip?
        do { try run() } catch let known as KnownIssue { issue = known } catch let why as Skip { skip = why }
        catch { expect(false, "\(error)") }
        part = Part(seconds: Date().timeIntervalSince(started), failures: Array(failures[failuresBefore...]),
                    notes: Array(notes[notesBefore...]), issue: issue, skip: skip)
        failures.removeSubrange(failuresBefore...)
        notes.removeSubrange(notesBefore...)
    }

    var state: Hook.State { get throws { try Hook.state() } }

    // MARK: The microphone, as a meeting app uses it

    /// Starts recording from `device` (or the default input) and waits for the app to notice.
    @discardableResult
    func startCall(on device: InputDevice? = nil) throws -> InputDevice {
        if capture == nil { capture = try Capture(device: device) }
        guard let capture, let device = capture.device else { throw Skip(reason: "no default input device") }
        guard capture.arriving(within: 4) else { throw E2EError("no audio arrives from \(device): cannot test here") }
        expect(waitFor(6) { (try? Hook.state().capturing(device.uid)) == true },
               "audio arrives from \(device), yet the app does not see it in use")
        return device
    }

    /// Records from `device` if it can be recorded from here, trying twice: some devices
    /// stop at once (a meeting app's virtual device with its app closed). Whether audio
    /// arrives is the runner's own evidence, never the app's answer: once it does, the app
    /// must see the device in use. False: not testable on this Mac right now.
    func tryCall(on device: InputDevice) -> Bool {
        for _ in 0..<2 {
            endCall()
            capture = try? Capture(device: device)
            guard capture?.arriving(within: 2) == true else { continue }
            expect(waitFor(6) { (try? Hook.state().capturing(device.uid)) == true },
                   "audio arrives from \(device), yet the app does not see it in use")
            return true
        }
        endCall()
        return false
    }

    var isRecording: Bool { capture != nil }

    func endCall() {
        capture?.stop()
        capture = nil
    }

    /// The longest sound may keep arriving after a mute: what was already captured when it
    /// landed. Measured with the built-in microphone (SPEC, Phase 5a baseline).
    static let muteLatency: TimeInterval = 0.25

    /// Muted means the device says so, the app says so, and nothing but zeros arrives once
    /// the audio already on its way is through. Called right after the action that mutes.
    func expectSilent(_ device: InputDevice, _ when: String, since acted: Date = Hook.lastAction,
                      allowing latency: TimeInterval = Context.muteLatency) throws {
        expect(waitFor(2) { device.muted == true }, "\(when): \(device) is not muted (mute=\(String(describing: device.muted)))")
        expect(try state.muted, "\(when): the app does not say muted")
        guard let capture else { return }
        guard let heard = capture.silence(since: acted, watching: 1.5), heard.buffers >= 5 else {
            return expect(false, "\(when): no fresh audio arrived to check")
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
        Scenario(name: "meet", summary: "Google Meet through the extension, in headless Chromium against a stand-in page", run: meet),
        Scenario(name: "scaler", summary: "a Scaler class through the extension: it lets go of the microphone while muted, and the call holds", run: scaler),
        Scenario(name: "bosscoder", summary: "a Bosscoder Academy session through the extension: joined muted it records nothing, and the call holds", run: bosscoder),
        Scenario(name: "zoom", summary: "a solo Zoom meeting: the shortcut and Zoom's own mute, both ways", run: zoom),
        Scenario(name: "teams", summary: "a solo Teams meeting: the shortcut and Teams' own mute, both ways", run: teams),
        Scenario(name: "teams-race", summary: "a mute inside Teams right after a shortcut unmute stands", run: teamsRace),
        Scenario(name: "two-meetings", summary: "Teams, then Zoom on top: the last joined follows, and Teams takes over when it is left", run: twoMeetings),
        Scenario(name: "handover-mute", summary: "a mute made in one meeting app just as the other's meeting ends stands (stand-ins only)", run: handoverMute),
        Scenario(name: "late-label", summary: "Teams mutes the microphone itself, and shows it late: not reopened (stand-ins only)", run: lateLabel),
        Scenario(name: "outside-unmute", summary: "something else unmutes the device while muted: put back", run: outsideUnmute),
        Scenario(name: "input-switch", summary: "the default input changes mid-call while muted", run: inputSwitch),
        Scenario(name: "sleep-wake", summary: "sleep and wake notifications while muted", run: sleepWake),
        Scenario(name: "quit-restores", summary: "quit while muted in a call: the microphone is given back", run: quitRestores),
        Scenario(name: "crash-recovers", summary: "killed while muted: mid-call relaunch keeps the mute; after the call, gives it back", run: crashRecovers),
        Scenario(name: "logs", summary: "a log file per launch, old ones pruned, compact and verbose snapshots, a redacted diagnostics zip", run: logs),
        Scenario(name: "update", summary: "a signed update from a local feed: bad ones refused, never mid-call, rollback, relaunch as new", run: update),
    ]

    static func idleCPU(_ c: Context) throws {
        let pid = try c.state.pid
        Thread.sleep(forTimeInterval: 3)
        let wokeBefore = try c.state.raw["wakeups"] as? [String: Int] ?? [:]
        let seconds: TimeInterval = c.quick ? 5 : 15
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
            if other.silentByControls {
                c.expect(now.unconfirmed.isEmpty, "\(other) is silent by its controls, yet the app calls it unconfirmed")
            } else {
                c.expect(now.unconfirmed.contains(other.name), "\(other) is not silent by its controls, yet the app does not say so")
            }
            try Hook.menu()
            c.endCall()
        }
    }

    /// macOS keeps a process's input marked running while it still plays to the same duplex
    /// device after it stops recording, so only the start is checked (SPEC, Phase 5a).
    static func playbackOnly(_ c: Context) throws {
        // macOS 13 has no per-process input state: the app counts a running duplex device
        // as in use there, on purpose.
        guard #available(macOS 14.0, *) else { throw Skip(reason: "needs macOS 14 (per-process audio state)") }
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
        if !c.tryCall(on: duplex) { c.note("\(duplex) cannot be recorded from here right now: recording not checked") }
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

    static func meet(_ c: Context) throws {
        try c.startCall()
        try playwright(c, "meet.e2e.js", name: "Meet")
    }

    /// Scaler stops recording while muted. The stand-in page says when it would start or
    /// stop (`@capture on|off`), and the runner records or stops for it, so the app sees the
    /// microphone go idle mid-class exactly as with the real site.
    static func scaler(_ c: Context) throws {
        try playwright(c, "scaler.e2e.js", name: "Scaler")
    }

    /// A Bosscoder Academy session joined muted records nothing until the first unmute, like
    /// a Scaler class; after that, muting keeps recording. The stand-in page asks for both.
    static func bosscoder(_ c: Context) throws {
        try playwright(c, "bosscoder.e2e.js", name: "Bosscoder Academy")
    }

    /// Runs a Playwright script in Tests/E2E/meet against the running app, reporting its
    /// ✔ and ✖ lines as it goes and carrying out its `@capture` requests.
    static func playwright(_ c: Context, _ script: String, name: String) throws {
        let folder = URL(fileURLWithPath: "Tests/E2E/meet")
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("node_modules/playwright").path) else {
            throw Skip(reason: "Playwright is not installed: cd Tests/E2E/meet && npm install && npx playwright install chromium")
        }
        let app = URL(fileURLWithPath: AppProcess.bundle)
        let node = Process()
        node.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        node.arguments = ["node", script]
        node.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        env["E2E_HOOK"] = Hook.socketPath
        env["E2E_EXT"] = app.appendingPathComponent("Contents/Resources/BrowserExtension").path
        env["E2E_RELAY"] = app.appendingPathComponent("Contents/MacOS/SimpleMuteBridge").path
        node.environment = env
        let out = Pipe()
        node.standardOutput = out
        node.standardError = out
        try node.run()
        func handle(_ line: String) {
            switch line {
            case "@capture on":
                do { _ = try c.startCall() } catch { c.expect(false, "could not record for the page: \(error)") }
            case "@capture off":
                c.endCall()
            case _ where line.hasPrefix("✖"): c.expect(false, String(line.dropFirst(2)))
            case _ where line.hasPrefix("✔"): c.note(String(line.dropFirst(2)))
            case "": break
            default: c.note(line)
            }
        }
        // Line by line as the script runs: a capture request is answered while it waits.
        let reader = out.fileHandleForReading
        var pending = Data()
        while case let chunk = reader.availableData, !chunk.isEmpty {
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                handle(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...newline)
            }
        }
        if !pending.isEmpty { handle(String(decoding: pending, as: UTF8.self)) }
        node.waitUntilExit()
        c.expect(node.terminationStatus == 0 || !c.failures.isEmpty, "the \(name) script exited \(node.terminationStatus)")
    }

    /// Waits until the app is done with the meeting app: nothing pressed or being checked for
    /// `quiet`, which is also longer than Teams takes to follow the device's own mute (about
    /// 1 s). Acting sooner is the race `teams-race` is about.
    static func settle(_ c: Context, quiet: TimeInterval = 1.2) {
        var since: Date?
        let settled = waitFor(8) {
            guard (try? Hook.state().checking) == false else { since = nil; return false }
            if since == nil { since = Date() }
            return Date().timeIntervalSince(since!) >= quiet
        }
        c.expect(settled, "the app was still pressing or checking the meeting app after 8 s")
    }

    /// The checks every meeting app gets once its meeting is up: `muted` reads the app's
    /// own control (nil: not found), `press` presses it.
    static func inMeeting(_ c: Context, _ name: String, muted: @escaping () -> Bool?, press: () -> Bool) throws {
        guard wait(25, every: 0.5, { muted() }) != nil else { throw Skip(reason: "\(name)'s meeting did not start (signed out?)") }
        guard waitFor(15, { (try? Hook.state().platform.contains(name)) == true }) else {
            return c.expect(false, "\(name) is in a meeting, yet the app does not see it")
        }
        guard let mic = InputDevice.defaultInput else { throw Skip(reason: "no default input") }
        let shortcut = try c.state.shortcut
        // Every check below counts presses from live: from muted, each would be one out.
        guard muted() == false else { return c.expect(false, "\(name) did not start live") }
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        c.expect(wait(4, every: 0.3) { muted() == true ? true : nil } ?? false, "\(name) did not follow the shortcut's mute")
        c.expect(mic.muted == true && (try? c.state.muted) == true, "the shortcut did not mute \(mic)")
        settle(c)
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        c.expect(wait(4, every: 0.3) { muted() == false ? true : nil } ?? false, "\(name) did not follow the shortcut's unmute")
        c.expect(waitFor(2) { mic.muted == false }, "the shortcut did not unmute \(mic)")
        settle(c)
        c.expect(press(), "could not press \(name)'s own mute")
        c.expect(waitFor(4) { (try? Hook.state().muted) == true && mic.muted == true }, "a mute inside \(name) did not mute the microphone")
        settle(c)
        c.expect(press(), "could not press \(name)'s own unmute")
        c.expect(waitFor(4) { (try? Hook.state().muted) == false && mic.muted == false }, "an unmute inside \(name) did not unmute the microphone")
    }

    static func zoom(_ c: Context) throws {
        try inZoomMeeting(c) { muted, press in
            try inMeeting(c, "Zoom", muted: muted, press: press)
            guard c.failures.isEmpty else { return }
            settle(c)
            try race(c, "Zoom", showsLate: true, muted: muted, press: press)
            guard c.failures.isEmpty else { return }
            try talkKey(c, "Zoom", muted: muted)
        }
    }

    /// A meeting in the stand-in for `name`, with the runner recording as the real app would.
    static func inStandIn(_ c: Context, _ name: String, _ run: (_ muted: @escaping () -> Bool?, _ press: @escaping () -> Bool) throws -> Void) throws {
        // Next to another meeting, the microphone is that one's to stop.
        let first = !c.isRecording
        try c.startCall()
        defer { if first { c.endCall() } }
        let app = try StandIn(name)
        defer {
            app.leave()
            c.expect(waitFor(10) { (try? Hook.state()).map { !$0.platform.contains(name) } == true },
                     "\(name)'s meeting was left, yet the app still sees it")
        }
        try app.join()
        c.note("\(name): stand-in")
        guard waitFor(15, { (try? Hook.state().platform.contains(name)) == true }) else {
            return c.expect(false, "\(name) is in a meeting, yet the app does not see it")
        }
        try run({ app.muted }, { app.press() })
    }

    /// A solo Zoom meeting, camera off. `run` gets Zoom's own mute reading and press; the
    /// meeting is ended and Zoom quit (if started here) afterwards.
    static func inZoomMeeting(_ c: Context, _ run: (_ muted: @escaping () -> Bool?, _ press: @escaping () -> Bool) throws -> Void) throws {
        guard Keys.trusted else { throw Skip(reason: "this terminal needs Accessibility") }
        guard c.real else { return try inStandIn(c, "Zoom", run) }
        let zoom = try AXApp.open(c, "Zoom", "us.zoom.xos")
        let item = { (title: String) in zoom.find(inMenus: true) { $0.role == "AXMenuItem" && $0.title == title } }
        // Zoom's Meeting menu says what a press would do: "Unmute audio" while muted.
        let muted = { () -> Bool? in
            zoom.find(inMenus: true) { $0.role == "AXMenuItem" && ($0.title == "Mute audio" || $0.title == "Unmute audio") }
                .map { $0.title == "Unmute audio" }
        }
        // A cold start lists the menu item before it is signed in and ready to use it.
        guard let start = wait(zoom.launchedHere ? 40 : 5, every: 0.5, { item("Start meeting").flatMap { $0.enabled ? $0 : nil } })
        else { throw Skip(reason: "Zoom is not ready to start a meeting (signed out?)") }
        guard muted() == nil, item("Join audio") == nil, item("Join Audio") == nil
        else { throw Skip(reason: "Zoom is already in a meeting, which may be yours") }
        // Zoom may ask how the last meeting was well after it ended. In a Zoom of yours, a
        // dialog may be yours too.
        if zoom.launchedHere { zoom.closeDialogs() }
        start.press()
        c.note("Zoom: Start meeting")
        // A meeting still open on Zoom's side is in the way. Never ended from here: which
        // meeting it is cannot be checked, and it may be yours, on another device.
        let endOther = { (e: AXApp.Element) in e.role == "AXButton" && (e.title == "End other meeting" || e.label == "End other meeting") }
        if zoom.await(5, endOther) != nil {
            zoom.find { $0.role == "AXButton" && ($0.title == "Cancel" || $0.label == "Cancel") }?.press()
            throw Skip(reason: "Zoom says a meeting is already in progress: end it in Zoom (a test meeting left open, "
                       + "or yours), then run again")
        }
        // The preview: camera off, then Start. Zoom skips it when the preview is turned off.
        if let video = zoom.await(15, { $0.role == "AXButton" && $0.label.hasPrefix("Video, turn off") }) {
            video.press()
            c.note("Zoom: video off")
        }
        if let go = zoom.await(10, { $0.role == "AXButton" && $0.label == "Start" && $0.enabled }) {
            go.press()
            c.note("Zoom: preview Start")
        }
        defer {
            // Closing the meeting's window asks whether to end it for everyone: yes. By the
            // window's own button: Window › Close is greyed out while a small untitled panel of
            // Zoom's is the active window, which comes and goes.
            // In it as long as any sign says so: without computer audio the mute item is
            // "Join audio", and SimpleMuteMac does not see it.
            let inMeeting = { muted() != nil || item("Join audio") != nil || item("Join Audio") != nil
                || (try? Hook.state().platform.contains("Zoom")) != false }
            zoom.endMeeting(c, "Zoom", platform: "Zoom", inMeeting: inMeeting) {
                zoom.activate()
                zoom.windows.map(AXApp.Element.init).first { $0.title == "Zoom Meeting" && $0.subrole == "AXStandardWindow" }?
                    .closeButton?.press()
                if let end = zoom.await(5, { $0.identifier == "zm.meeting.leavemeeting.endMeetingButton" }) { end.press() }
                else { c.note("Zoom did not ask to end the meeting; its windows: \(zoom.describeWindows())") }
            }
            zoom.closeDialogs()
        }
        let press = { (item("Mute audio") ?? item("Unmute audio"))?.press() ?? false }
        try run(muted, press)
    }

    /// A solo Teams meeting, started through Accessibility with Teams in front, the camera
    /// off and the invite dialog closed. `run` gets Teams' own mute reading and press;
    /// the meeting is left and Teams quit (if started here) afterwards.
    static func inTeamsMeeting(_ c: Context, _ run: (_ muted: @escaping () -> Bool?, _ press: () -> Bool) throws -> Void) throws {
        guard Keys.trusted else { throw Skip(reason: "this terminal needs Accessibility") }
        guard c.real else { return try inStandIn(c, "Teams") { try run($0, $1) } }
        let teams = try AXApp.open(c, "Teams", "com.microsoft.teams2", enhanced: true)
        let button = { (title: String) in teams.find { $0.role == "AXButton" && $0.title == title } }
        let muted = { () -> Bool? in
            teams.find { $0.role == "AXButton" && ($0.title == "Mute mic" || $0.title == "Unmute mic") }
                .map { $0.title == "Unmute mic" }
        }
        // Meet now is on the Calendar. A cold start takes about 20 s before it is built.
        var meetNow = teams.await(teams.launchedHere ? 35 : 8) { $0.role == "AXButton" && $0.title == "Meet now" }
        if meetNow == nil {
            teams.find { ["AXCheckBox", "AXButton", "AXRadioButton"].contains($0.role) && $0.title == "Calendar" }?.press()
            meetNow = teams.await(15) { $0.role == "AXButton" && $0.title == "Meet now" }
        }
        guard let meetNow else { throw Skip(reason: "no Meet now in Teams (signed out?)") }
        guard muted() == nil, button("Leave") == nil else { throw Skip(reason: "Teams is already in a meeting, which may be yours") }
        // In front, as a person would have it: in the background Teams drops presses.
        teams.activate()
        defer {
            teams.endMeeting(c, "Teams", platform: "Teams",
                             inMeeting: { button("Leave") != nil || muted() != nil
                                 || (try? Hook.state().platform.contains("Teams")) != false }) { button("Leave")?.press() }
        }
        // Teams drops a press that comes before its next screen is ready, enabled or not:
        // each step is pressed until the screen after it shows.
        let titled = { (title: String) in { (e: AXApp.Element) in e.role == "AXButton" && e.title == title && e.enabled } }
        func step(_ title: String, _ first: AXApp.Element?, until next: @escaping (AXApp.Element) -> Bool) -> Bool {
            for attempt in 1...3 {
                guard let button = attempt == 1 ? (first ?? teams.await(15, titled(title))) : teams.find(titled(title))
                else { break }
                button.press()
                c.note("Teams: \(title)\(attempt > 1 ? " again" : "")")
                if teams.await(12, next) != nil { return true }
            }
            return teams.find(next) != nil
        }
        guard step("Meet now", meetNow, until: titled("Start meeting")) else { throw Skip(reason: "Teams showed no Start meeting") }
        guard step("Start meeting", nil, until: titled("Join now")) else { throw Skip(reason: "Teams showed no Join now") }
        guard let join = teams.find(titled("Join now")) else { throw Skip(reason: "Teams showed no Join now") }
        if let camera = teams.find({ $0.role == "AXCheckBox" && $0.title.hasPrefix("Turn camera off") }) {
            camera.press()
            c.note("Teams: camera off")
        }
        // In the meeting once the pre-join screen's Join now is gone.
        _ = step("Join now", join, until: { e in e.role == "AXButton" && (e.title == "Leave" || e.title == "Close") })
        // A new meeting opens with "Invite people to join you" over its controls, which
        // hides them: closed (its ✕) as soon as it shows.
        if let close = teams.await(10, { e in muted() == nil && e.role == "AXButton" && e.title == "Close" }) {
            close.press()
            c.note("Teams: closed the invite dialog")
        }
        guard wait(25, every: 0.5, { muted() }) != nil else { throw Skip(reason: "Teams's meeting did not start (signed out?)") }
        guard waitFor(15, { (try? Hook.state().platform.contains("Teams")) == true }) else {
            return c.expect(false, "Teams is in a meeting, yet the app does not see it")
        }
        // Teams joins with the microphone as you last joined, and remembers only that: turned
        // on here rather than before joining, so your next meeting starts as you left it.
        if muted() == true {
            guard waitFor(5, { (try? Hook.state().muted) == true }) else {
                return c.expect(false, "Teams joined muted, yet the app did not follow it")
            }
            settle(c)
            button("Unmute mic")?.press()
            guard waitFor(5, { muted() == false && (try? Hook.state().muted) == false }) else {
                return c.expect(false, "Teams joined muted, and an unmute inside it did not take")
            }
            c.note("Teams: joined muted, unmuted inside")
            settle(c)
        }
        try run(muted) { (button("Mute mic") ?? button("Unmute mic"))?.press() ?? false }
    }

    static func teams(_ c: Context) throws {
        try inTeamsMeeting(c) { muted, press in
            try inMeeting(c, "Teams", muted: muted, press: press)
            if c.failures.isEmpty { settle(c); try talkKey(c, "Teams", muted: muted) }
            guard c.sharesMeeting, c.failures.isEmpty else { return }
            settle(c)
            c.part { try races(c, muted: muted, press: press) }
        }
    }

    /// Issue #23: muting inside Teams right after a shortcut unmute, before the app has
    /// checked its press. The app took it for a press that was lost, and pressed the user
    /// back to live.
    static func teamsRace(_ c: Context) throws {
        try inTeamsMeeting(c) { muted, press in try races(c, muted: muted, press: press) }
    }

    /// Reads a microphone's mute every 10 ms from the moment it is made, on its own: finding a
    /// meeting app's button takes longer than what is being timed.
    final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var running = true, first: TimeInterval?, wasOpen = false
        /// How long until it was muted.
        var silent: TimeInterval? { lock.withLock { first } }
        /// Open again after that for over 0.1 s: longer than putting back a mute takes.
        var reopened: Bool { lock.withLock { wasOpen } }
        func stop() { lock.withLock { running = false } }

        init(_ mic: InputDevice) {
            let began = Date()
            Thread.detachNewThread { [self] in
                var openSince: Date?
                while lock.withLock({ running }) {
                    let muted = mic.muted == true, now = Date()
                    lock.withLock {
                        if muted { first = first ?? now.timeIntervalSince(began); openSince = nil }
                        else if first != nil {
                            openSince = openSince ?? now
                            if now.timeIntervalSince(openSince!) > 0.1 { wasOpen = true }
                        }
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
        }
    }

    static func races(_ c: Context, muted: () -> Bool?, press: () -> Bool) throws {
        try race(c, "Teams", muted: muted, press: press)
        try race(c, "Teams", late: true, muted: muted, press: press)
        try race(c, "Teams", behind: true, muted: muted, press: press)
    }

    /// Mutes in the app 0.3 s after the shortcut's unmute: the app checks its press after
    /// 0.5 s in Teams and 1.5 s in Zoom. It must not press again, and the mute must stand.
    ///
    /// Teams took about half of these back by itself (issue #54), which muting the microphone at
    /// once prevents: that is timed, and it must not reopen. `late` holds that mute back 0.6 s,
    /// so that Teams does it nearly every time, and must then be pressed back to muted.
    /// `behind`: another app is in front at the shortcut, and Teams is brought forward to mute in it.
    /// `showsLate`: the menu shows even the unmute too late to wait for (Zoom, about 1 s).
    static func race(_ c: Context, _ name: String, showsLate: Bool = false, late: Bool = false, behind: Bool = false,
                     muted: () -> Bool?, press: () -> Bool) throws {
        guard let mic = InputDevice.defaultInput else { throw Skip(reason: "no default input") }
        let shortcut = try c.state.shortcut
        // The real apps can be late. A stand-in is not, so there it is the app that failed.
        let standIn = StandIn.inMeeting(name)
        let tooLate = { (why: String) in Skip(reason: "the race was not exercised: \(why)") }
        let notExercised = { (why: String) -> Error in standIn == nil ? tooLate(why) : E2EError(why) }
        guard muted() == false else { throw notExercised("\(name) did not start live") }
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        guard wait(4, every: 0.3, { muted() == true ? true : nil }) != nil else { throw notExercised("the shortcut's mute did not reach \(name)") }
        settle(c)
        if late { _ = try Hook.send(["do": "delayFollow", "seconds": 0.6]) }
        defer { if late { _ = try? Hook.send(["do": "delayFollow"]) } }
        if behind, let standIn {
            try standIn.setBehind(true)
        } else if behind {
            // Whichever open app agrees to come forward; Finder with no window does not.
            let others = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && !$0.isHidden }.compactMap(\.bundleIdentifier)
                .filter { $0 != "com.microsoft.teams2" && $0 != "com.apple.finder" }
            guard let front = others.first(where: { AXApp.bringForward($0, within: 1) }) else { throw notExercised("no other app could be brought in front") }
            c.note("\(name) behind \(front)")
            Thread.sleep(forTimeInterval: 0.3)
        }
        let unmuted = Date()
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        Thread.sleep(forTimeInterval: max(0, 0.3 - Date().timeIntervalSince(unmuted)))
        if behind, let standIn { try standIn.setBehind(false) }
        else if behind { _ = AXApp.bringForward("com.microsoft.teams2") }
        guard showsLate || wait(behind ? 1.5 : 0.15, every: 0.02, { muted() == false ? true : nil }) != nil else {
            throw notExercised("\(name) did not show the unmute in time")
        }
        let mutedInside = AppProcess.logMark(), microphone = Watch(mic)
        defer { microphone.stop() }
        guard press() else { throw notExercised("\(name)'s own mute could not be pressed") }
        let pressed = Date(), at = pressed.timeIntervalSince(unmuted)
        c.note(String(format: "muted inside \(name) %.2f s after the shortcut's unmute", at))
        guard at < (behind ? 1.9 : showsLate ? 1.4 : 0.5) else { throw tooLate("that was past the app's check") }
        // Any press by the app after the mute: a first one too, and one that may have timed out.
        let undone = { AppProcess.logSince(mutedInside).contains {
            $0.contains("\(name.lowercased()): press") && ($0.contains("pressed \"unmute") || $0.contains("press on \"unmute"))
        } }
        guard showsLate || wait(0.2, every: 0.02, { muted() == true ? true : nil }) != nil || undone() else {
            throw notExercised("\(name) did not take its own mute")
        }
        Thread.sleep(forTimeInterval: max(0, 2 - Date().timeIntervalSince(pressed)))
        settle(c)
        microphone.stop()
        let state = try c.state, shows = muted(), device = mic.muted, silent = microphone.silent
        c.note("\(name): microphone muted " + (silent.map { String(format: "%.2f s after", $0) } ?? "never"))
        if late {
            let tookBack = AppProcess.logSince(mutedInside).contains { $0.contains("again right after it was muted there") }
            c.note("\(name) took the mute back, and was muted again: \(tookBack ? "yes" : "not this time")")
            // The real one does so nearly every time, the stand-in always.
            c.expect(tookBack || standIn == nil, "\(name) took the mute back, and the app did not see it")
        }
        let pressedOver = undone()
        // Left live, as found.
        if muted() == true {
            _ = press()
            // Seen by the app too: a shortcut before that would act on the mute.
            c.expect(waitFor(4) { muted() == false && (try? Hook.state().muted) == false }, "an unmute inside \(name) after the race did not take")
            settle(c)
        }
        guard !pressedOver else { return c.expect(false, "the app pressed \(name) back to live over the mute made inside it") }
        c.expect(!microphone.reopened, "the microphone was open again after the mute made inside \(name)")
        if !showsLate && !late {
            c.expect((silent ?? .infinity) < 0.25, "the microphone was not muted at once after the mute made inside \(name)")
        }
        if shows == true {
            return c.expect(state.muted && device == true,
                            "\(name) stayed muted, yet the app says \(state.muted ? "muted" : "live") and \(mic) mute=\(String(describing: device))")
        }
        c.expect(false, shows == false ? "\(name) went live again after the mute made inside it, and was left so"
                                       : "\(name)'s mute could not be read afterwards")
    }

    /// Hold to Talk in a meeting: heard in the app while the key is down, muted once it is up,
    /// and a tap still a tap.
    static func talkKey(_ c: Context, _ name: String, muted: @escaping () -> Bool?) throws {
        guard let mic = InputDevice.defaultInput else { throw Skip(reason: "no default input") }
        let shortcut = try c.state.shortcut
        _ = try Hook.send(["do": "setHoldToTalk", "on": true])
        defer { _ = try? Hook.send(["do": "setHoldToTalk"]) }
        let agree = { (want: Bool) in waitFor(5) { muted() == want && mic.muted == want && (try? Hook.state().muted) == want } }
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        c.expect(agree(true), "Hold to Talk on: a tap did not mute \(name) and \(mic)")
        settle(c)
        for attempt in 1...3 {
            let mark = AppProcess.logMark()
            var opened = false, stayed = false
            try Keys.holdShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers) {
                opened = agree(false)
                Thread.sleep(forTimeInterval: 2)
                stayed = try muted() == false && !c.state.muted
            }
            // The app checks that the modifier keys are down. Someone using the Mac meanwhile
            // clears the ones held here, and that ends the hold.
            if attempt < 3, AppProcess.logSince(mark).contains(where: { $0.contains("modifiers up without a release event") }) {
                c.note("\(name): the hold was cut short, by the keyboard or mouse in use? Held again")
                c.expect(agree(true), "a hold cut short did not mute \(name) and \(mic) again")
                settle(c)
                continue
            }
            c.expect(opened, "holding the shortcut did not open \(name) and \(mic)")
            c.expect(stayed, "\(name) did not stay live while the shortcut was held")
            break
        }
        c.expect(agree(true), "letting the shortcut go did not mute \(name) and \(mic) again")
        settle(c)
        Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
        c.expect(agree(false), "Hold to Talk on: a tap did not unmute \(name) and \(mic)")
        settle(c)
        c.note("\(name): held to talk, let go, tapped")
    }

    /// Zoom joined after Teams, so Zoom is the one kept in step; when it is left while muted,
    /// Teams takes over, is muted to match, and follows the shortcut from then on.
    static func twoMeetings(_ c: Context) throws {
        try inTeamsMeeting(c) { teamsMuted, _ in
            let shortcut = try c.state.shortcut
            let press = { Keys.pressShortcut(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers) }
            // Teams follows the microphone by itself, and would match whatever the app does.
            // Not here, so that only the app can bring it in step.
            let standIn = StandIn.inMeeting("Teams")
            standIn?.stopFollowing()
            try inZoomMeeting(c) { zoomMuted, _ in
                guard waitFor(20, { zoomMuted() == false && (try? Hook.state().platform.contains("Zoom")) == true })
                else { throw Skip(reason: "Zoom did not start live next to Teams") }
                settle(c)
                press()
                c.expect(waitFor(5) { zoomMuted() == true }, "Zoom, joined last, did not follow the shortcut's mute")
                c.expect(try c.state.muted, "the shortcut did not mute with two meetings on")
                settle(c)
                c.expect(standIn == nil || teamsMuted() == false, "Teams was pressed while Zoom was the one kept in step")
            }
            c.expect(waitFor(15) { (try? Hook.state().platform.contains("Teams")) == true }, "Teams did not take over once Zoom was left")
            c.expect(waitFor(8) { teamsMuted() == true }, "Teams took over, yet was not muted to match")
            settle(c)
            c.expect(try c.state.muted, "leaving Zoom opened the microphone")
            press()
            c.expect(waitFor(5) { teamsMuted() == false }, "Teams, kept in step again, did not follow the shortcut's unmute")
            settle(c)
            c.expect(teamsMuted() == false && (try? c.state.muted) == false, "the unmute did not stand in Teams")
        }
    }

    /// Issue #56: muted in the app about to be kept in step again, not yet read when it is. The
    /// app used to press it back to live, to match the microphone. The app under test is kept from
    /// reading the mute until the other meeting is gone: read before, it was always followed.
    static func handoverMute(_ c: Context) throws {
        guard !c.real else { throw Skip(reason: "the moment cannot be hit with the real apps") }
        for (older, newer) in [("Zoom", "Teams"), ("Teams", "Zoom")] {
            try inStandIn(c, older) { muted, press in
                guard let mic = InputDevice.defaultInput else { throw Skip(reason: "no default input") }
                let joined = try StandIn(newer)
                defer { joined.leave() }
                try joined.join()
                guard waitFor(12, { (try? c.state.platform.contains(newer)) == true }) else { throw E2EError("\(newer) is in a meeting, yet the app does not see it") }
                settle(c)
                let mark = AppProcess.logMark()
                _ = try Hook.send(["do": "holdReads", "app": older])
                c.expect(press(), "could not press \(older)'s own mute")
                c.expect(waitFor(2) { muted() == true }, "\(older) did not show its own mute")
                joined.leave()
                c.expect(waitFor(5) { AppProcess.logSince(mark).contains { $0.contains("\(older) is kept in step again") } },
                         "\(older) did not take over once \(newer) was left")
                Thread.sleep(forTimeInterval: 2.5)
                let log = AppProcess.logSince(mark)
                c.expect(!log.contains { $0.contains("is kept in step again and shows muted") },
                         "\(older)'s mute was read before \(newer) had left: not tested")
                let undone = log.contains { $0.contains("\(older.lowercased()): pressed \"unmute") }
                c.expect(!undone && muted() == true, "\(older) was taken back to live over the mute made in it")
                c.expect(try mic.muted == true && c.state.muted, "the mute made in \(older) did not mute \(mic)")
            }
            c.reset()
        }
        // Read before the other had left, and followed at the hand-over: Teams going live by
        // itself right after (issue #54) is no unmute of the user's.
        try inStandIn(c, "Teams") { muted, press in
            guard let mic = InputDevice.defaultInput else { throw Skip(reason: "no default input") }
            let joined = try StandIn("Zoom")
            defer { joined.leave() }
            try joined.join()
            guard waitFor(12, { (try? c.state.platform.contains("Zoom")) == true }) else { throw E2EError("Zoom is in a meeting, yet the app does not see it") }
            settle(c)
            let mark = AppProcess.logMark()
            c.expect(press(), "could not press Teams' own mute")
            c.expect(waitFor(3) { AppProcess.logSince(mark).contains { $0.contains("Teams changed, but Zoom") } }, "the app did not read Teams' mute")
            joined.leave()
            c.expect(waitFor(5) { mic.muted == true }, "Teams took over muted, and \(mic) was not muted")
            c.expect(AppProcess.logSince(mark).contains { $0.contains("Teams is kept in step again and shows muted") }, "Teams' mute was not followed at the hand-over: not tested")
            Thread.sleep(forTimeInterval: 0.3)
            let watch = Watch(mic)
            c.expect(press(), "could not take back Teams' mute")
            Thread.sleep(forTimeInterval: 2.5)
            watch.stop()
            c.expect(!watch.reopened, "\(mic) was opened as Teams went live by itself after the hand-over")
            c.expect(try muted() == true && mic.muted == true && c.state.muted, "Teams going live by itself after the hand-over was not muted again")
        }
    }

    /// Issue #55: Teams behind another app mutes the microphone at once and shows it 1.2 s late.
    /// The app read "live" meanwhile, and opened the microphone over the mute. One silenced by
    /// something else, with Teams live, is still opened.
    static func lateLabel(_ c: Context) throws {
        guard !c.real else { throw Skip(reason: "Teams cannot be made to do this on demand") }
        try inStandIn(c, "Teams") { muted, _ in
            guard let mic = InputDevice.defaultInput, let teams = StandIn.inMeeting("Teams") else { throw Skip(reason: "no default input") }
            settle(c)
            try teams.setBehind(true)
            let mark = AppProcess.logMark()
            c.expect(teams.press(muting: true), "could not press Teams' own mute")
            c.expect(waitFor(1) { mic.muted == true }, "the stand-in did not mute \(mic)")
            Thread.sleep(forTimeInterval: 4)
            // From the log, which misses no opening however short.
            c.expect(!AppProcess.logSince(mark).contains { $0.contains("engine: opened") || $0.contains("mute property: \(mic.name) -> false") }, "\(mic) was opened again over the mute made in Teams")
            c.expect(try muted() == true && mic.muted == true && c.state.muted, "the mute made in Teams did not stand")
            c.expect(teams.press(), "could not press Teams' own unmute")
            c.expect(waitFor(5) { muted() == false && mic.muted == false && (try? c.state.muted) == false }, "an unmute inside Teams did not take")
            settle(c)
            // Followed, the stand-in would mute itself, and there would be nothing to open.
            teams.stopFollowing()
            let silenced = Date()
            c.expect(mic.setMuted(true), "could not mute \(mic) from outside")
            c.expect(waitFor(4) { mic.muted == false }, "\(mic), silenced by something else while Teams was live, was not opened again")
            c.note(String(format: "silenced from outside, opened again %.1f s later", Date().timeIntervalSince(silenced)))
        }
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
        if c.tryCall(on: other) {
            Thread.sleep(forTimeInterval: 0.5)
            let state = try c.state
            c.expect(state.muted, "after switching to \(other): the app no longer says muted")
            c.note("on \(other): device mute=\(String(describing: other.muted)), app summary \"\(state.summary)\"")
            c.expect(state.unconfirmed.contains(other.name) == !other.silentByControls,
                     "on \(other) (silent by its controls: \(other.silentByControls)): the app says \"\(state.summary)\"")
        } else {
            c.note("\(other) cannot be recorded from here right now: the switch to it not checked")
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
        c.expect(waitFor(3) { mic.muted == false } && (try? Hook.state().muted) == false,
                 "relaunched after the call: \(mic) was not given back (visible=\(visible))")
        // Cleanup, separate from the verdict above.
        if mic.muted == true { _ = mic.setMuted(false) }
    }
}
