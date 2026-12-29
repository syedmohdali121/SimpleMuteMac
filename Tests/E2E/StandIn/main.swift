import AppKit
import CoreAudio
import Foundation

// A stand-in for Teams or Zoom (`Tests/E2E/README.md`): the one control SimpleMuteMac reads and
// presses, behaving as measured on the real app. No Dock icon, an invisible window, never in
// front. The runner starts it and talks to it over standard input and output, one JSON object
// a line; it quits when that ends.
//
//   SimpleMuteStandIn teams|zoom

struct Behaviour {
    /// How long after a change the control shows it. Teams: about 0.1 s in front, up to 1.2 s
    /// behind another app. Zoom's menu: 1.0 s either way.
    var label: TimeInterval
    /// How long after the device is muted or unmuted by someone else the app follows; nil never.
    /// Teams follows a mute in 0.17 s and an unmute up to 0.54 s later, over a mute made in it
    /// meanwhile (#54). Zoom only goes live, 0.09 s after the device does.
    var followsMute: TimeInterval?
    var followsUnmute: TimeInterval?
    /// Unmuting inside the app unmutes the device as well (Teams). Teams writes its mutes into
    /// it too, sometimes: only when the runner asks, so that a silent microphone is otherwise
    /// always SimpleMuteMac's doing.
    var opensDevice: Bool

    static let teams = Behaviour(label: 0.05, followsMute: 0.17, followsUnmute: 0.5, opensDevice: true)
    static let zoom = Behaviour(label: 1, followsMute: nil, followsUnmute: 0.09, opensDevice: false)
}

enum Device {
    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static var input: AudioObjectID {
        var address = address(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal)
        var id = AudioObjectID(0), size = UInt32(4)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }
    static var muted: Bool {
        var address = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput), value = UInt32(0), size = UInt32(4)
        AudioObjectGetPropertyData(input, &address, 0, nil, &size, &value)
        return value == 1
    }
    static func set(muted: Bool) {
        var address = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput), value = UInt32(muted ? 1 : 0)
        AudioObjectSetPropertyData(input, &address, 0, nil, 4, &value)
    }
    static func onMuteChange(_ handler: @escaping () -> Void) {
        var address = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput)
        AudioObjectAddPropertyListenerBlock(input, &address, .main) { _, _ in handler() }
    }
}

final class StandIn: NSObject, NSApplicationDelegate {
    let isTeams: Bool
    var behaviour: Behaviour
    var muted = false
    /// What the control says, a little behind `muted`; nil outside a meeting.
    private var shown: Bool?
    /// Numbers the changes, so a slow label never replaces a newer one.
    private var changes = 0, lastShown = 0
    private var wentLive = -TimeInterval.infinity
    private var window: NSWindow?
    private var button: NSButton?
    private var meeting: NSMenuItem?
    private var item: NSMenuItem?

    init(isTeams: Bool) {
        self.isTeams = isTeams
        behaviour = isTeams ? .teams : .zoom
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu(), app = NSMenuItem()
        app.submenu = NSMenu(title: "Stand-in")
        main.addItem(app)
        if !isTeams {
            meeting = NSMenuItem(title: "Meeting", action: nil, keyEquivalent: "")
            let menu = NSMenu(title: "Meeting")
            menu.autoenablesItems = false
            item = NSMenuItem(title: "", action: #selector(pressed), keyEquivalent: "")
            item?.target = self
            menu.addItem(item!)
            meeting?.submenu = menu
        }
        NSApp.mainMenu = main
        Device.onMuteChange { [weak self] in self?.deviceChanged() }
        Thread.detachNewThread { [weak self] in
            while let line = readLine() {
                let command = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
                let reply = DispatchQueue.main.sync { self?.handle(command) ?? [:] }
                if let data = try? JSONSerialization.data(withJSONObject: reply) {
                    print(String(decoding: data, as: UTF8.self))
                    fflush(stdout)
                }
            }
            exit(0)
        }
    }

    private func handle(_ command: [String: Any]) -> [String: Any] {
        switch command["do"] as? String {
        case "join": join()
        case "leave": leave()
        case "press":
            change(!muted)
            if muted, command["device"] as? Bool == true { Device.set(muted: true) }
        case "stopFollowing": (behaviour.followsMute, behaviour.followsUnmute) = (nil, nil)
        case "label": behaviour.label = command["after"] as? Double ?? behaviour.label
        default: break
        }
        return shown.map { ["shows": $0] } ?? [:]
    }

    private func join() {
        muted = false
        if isTeams {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "Meeting stand-in"
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            let button = NSButton(title: "", target: self, action: #selector(pressed))
            button.frame = NSRect(x: 20, y: 15, width: 160, height: 30)
            window.contentView?.addSubview(button)
            window.orderBack(nil)
            self.window = window
            self.button = button
        } else if let meeting, meeting.menu == nil {
            NSApp.mainMenu?.addItem(meeting)
        }
        show(muted)
    }

    private func leave() {
        shown = nil
        window?.close()
        window = nil
        button = nil
        if let meeting, meeting.menu != nil { NSApp.mainMenu?.removeItem(meeting) }
    }

    @objc private func pressed() { change(!muted) }

    private func change(_ muted: Bool) {
        self.muted = muted
        if !muted { wentLive = ProcessInfo.processInfo.systemUptime }
        changes += 1
        let change = changes
        if !muted && behaviour.opensDevice && Device.muted { Device.set(muted: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + behaviour.label) { [weak self] in
            guard let self, self.shown != nil, change > self.lastShown else { return }
            self.lastShown = change
            self.show(muted)
        }
    }

    private func show(_ muted: Bool) {
        shown = muted
        button?.title = muted ? "Unmute mic" : "Mute mic"
        item?.title = muted ? "Unmute audio" : "Mute audio"
    }

    /// Follows what the device is by then, as Teams was seen to: one muted again in time is not
    /// followed to live. Nor is a mute right after its own unmute: SimpleMuteMac mutes the device
    /// again within 0.02 s of Teams opening it, until it has seen why, and Teams stays live.
    private func deviceChanged() {
        let to = Device.muted
        guard !to || ProcessInfo.processInfo.systemUptime - wentLive > 0.1 else { return }
        guard shown != nil, let after = to ? behaviour.followsMute : behaviour.followsUnmute else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self, self.shown != nil, Device.muted == to, self.muted != to else { return }
            self.change(to)
        }
    }
}

let standIn = StandIn(isTeams: CommandLine.arguments.dropFirst().first != "zoom")
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.delegate = standIn
NSApplication.shared.run()
