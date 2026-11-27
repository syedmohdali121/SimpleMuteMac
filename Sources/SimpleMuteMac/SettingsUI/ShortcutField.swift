import AppKit
import SwiftUI
import SimpleMuteCore

/// Records the next key combination pressed in one window, with the same rules the
/// old panel had:
/// - nothing is recorded until Change… is clicked, so ⌘W pressed to close the window
///   cannot become the global mute shortcut;
/// - Esc cancels; ⌘W and ⌘Q keep their usual meaning and end the recording;
/// - only keys meant for this window count, so an alert keeps its own Return and Esc;
///   every other key pressed while recording is swallowed;
/// - every recording is numbered, so a key captured by one that has since ended cannot
///   apply in a later one;
/// - the single key is suspended while recording, as it is part of the shortcut, and
///   recording ends as soon as the window is minimised or the app loses focus, so the
///   single key is never left off behind the user's back.
final class ShortcutRecording: ObservableObject {

    enum Display: Equatable {
        case idle
        /// The modifiers held so far, e.g. "⌃⌥".
        case listening(String)
        case captured(String)
        case rejected(String)
    }

    @Published private(set) var display = Display.idle
    @Published private(set) var isRecording = false

    /// The window the field is in. Set once it is on screen.
    weak var window: NSWindow?
    private weak var model: SettingsModel?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var recording = 0

    func attach(_ model: SettingsModel) { self.model = model }

    func start() {
        guard !isRecording, let model else { return }
        recording += 1
        isRecording = true
        display = .listening("")
        model.setRecording(true)
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.preview(event)
                return event
            },
        ].compactMap { $0 }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                               queue: .main) { [weak self] _ in self?.stop() },
            center.addObserver(forName: NSWindow.willMiniaturizeNotification, object: window,
                               queue: .main) { [weak self] _ in self?.stop() },
        ]
    }

    /// Ends the recording without applying anything.
    func stop() {
        guard isRecording else { return }
        recording += 1
        endListening()
        model?.setRecording(false)
        display = .idle
    }

    /// Back to the standard shortcut; also retries it when it could not be registered.
    func reset() {
        stop()
        model?.setShortcut(.standard)
    }

    deinit {
        if isRecording { model?.setRecording(false) }
        endListening()
    }

    private func endListening() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isRecording = false
    }

    private func preview(_ event: NSEvent) {
        guard event.window === window, case .listening = display else { return }
        display = .listening(Self.symbols(event.modifierFlags))
    }

    /// Returns the event to let it through, nil to swallow it.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.window === window, window != nil else { return event }
        if event.keyCode == 53 {  // Escape
            stop()
            return nil
        }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods == .command, ["w", "q"].contains(event.charactersIgnoringModifiers?.lowercased()) {
            stop()
            return event
        }
        guard let shortcut = Shortcut.from(event: event) else {
            display = .rejected("Needs a modifier")
            announce("Needs a modifier")
            let captured = recording
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.recording == captured, case .rejected = self.display else { return }
                self.display = .listening("")
            }
            return nil
        }
        capture(shortcut)
        return nil
    }

    /// Applies the shortcut at once, so neither a pane switch nor Done can lose it or
    /// apply it late; the green keycap is only feedback, shown afterwards.
    private func capture(_ shortcut: Shortcut) {
        recording += 1
        endListening()
        display = .captured(shortcut.displayString)
        // One turn later, so an alert saying the shortcut is taken is not run from
        // inside the event monitor. The single key is resumed first: nothing is being
        // recorded any more, and the alert may sit there while the user is in a call.
        DispatchQueue.main.async { [weak self, weak model] in
            model?.setRecording(false)
            let applied = model?.setShortcut(shortcut) ?? false
            guard let self else { return }
            guard applied else {
                self.display = .idle
                return
            }
            self.announce("Shortcut set to \(shortcut.displayString)")
            let shown = self.recording
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.recording == shown, !self.isRecording else { return }
                self.display = .idle
            }
        }
    }

    /// For VoiceOver, which does not notice a label changing under it.
    private func announce(_ text: String) {
        NSAccessibility.post(element: window as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
        var out = ""
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option)  { out += "⌥" }
        if flags.contains(.shift)   { out += "⇧" }
        if flags.contains(.command) { out += "⌘" }
        return out
    }
}

/// The shortcut as a keycap, with Change… and Reset.
struct ShortcutField: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var recording = ShortcutRecording()
    var showsReset = true

    var body: some View {
        HStack(spacing: 8) {
            keycap
            Button(recording.isRecording ? "Cancel" : "Change…") {
                if recording.isRecording { recording.stop() } else { recording.start() }
            }
            if showsReset {
                // Also a retry when the shortcut could not be registered, even if it is
                // already the standard one.
                Button("Reset") { recording.reset() }
                    .disabled(recording.isRecording
                              || (model.shortcut == .standard && model.shortcutRegistered))
                    .help("Back to \(Shortcut.standard.displayString)")
            }
        }
        .background(WindowReader { recording.window = $0 })
        .onAppear { recording.attach(model) }
        .onDisappear { recording.stop() }
    }

    private var keycap: some View {
        let (text, color): (String, Color) = {
            switch recording.display {
            case .idle: return (model.shortcut.displayString, .primary)
            case .listening(let mods): return (mods.isEmpty ? "Type shortcut…" : "\(mods)…", .secondary)
            case .captured(let value): return (value, .green)
            case .rejected(let message): return (message, .red)
            }
        }()
        return Text(text)
            .font(.system(.body, design: .rounded).weight(.medium))
            .monospacedDigit()
            .foregroundColor(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .frame(minWidth: 90)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(recording.isRecording ? Color.accentColor : .clear, lineWidth: 1.5))
            .accessibilityElement()
            .accessibilityLabel("Mute shortcut")
            .accessibilityValue(recording.isRecording ? "Recording. \(text)" : text)
    }
}

/// Reports the window a SwiftUI view ends up in.
struct WindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Reader(onWindow: onWindow) }
    func updateNSView(_ view: NSView, context: Context) {
        (view as? Reader)?.onWindow = onWindow
    }

    private final class Reader: NSView {
        var onWindow: (NSWindow?) -> Void
        init(onWindow: @escaping (NSWindow?) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow(window)
        }
    }
}
