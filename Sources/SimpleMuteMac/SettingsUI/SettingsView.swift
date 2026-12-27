import SwiftUI
import SimpleMuteCore

extension SettingsPane {
    var title: String {
        switch self {
        case .general: return "General"
        case .meetingApps: return "Meeting Apps"
        case .sound: return "Sound"
        case .permissions: return "Permissions"
        case .troubleshooting: return "Troubleshooting"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .meetingApps: return "video.fill"
        case .sound: return "speaker.wave.2.fill"
        case .permissions: return "hand.raised.fill"
        case .troubleshooting: return "wrench.and.screwdriver.fill"
        case .about: return "info.circle.fill"
        }
    }

    /// The tile behind the symbol, as in System Settings.
    var tint: Color {
        switch self {
        case .general: return .gray
        case .meetingApps: return .purple
        case .sound: return .pink
        case .permissions: return .green
        case .troubleshooting: return .orange
        case .about: return .blue
        }
    }
}

/// The Settings window, in the style of System Settings: a full-height sidebar with the
/// app's name at the top, and the chosen pane beside it under a large title.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    static let sidebarWidth: CGFloat = 220

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
                .frame(width: Self.sidebarWidth)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The window's title bar is transparent: the sidebar runs up under the traffic
        // lights, and the divider from the top of the window to the bottom.
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder private var detail: some View {
        switch model.pane {
        case .general: GeneralPane(model: model)
        case .meetingApps: MeetingAppsPane(model: model)
        case .sound: SoundPane(model: model)
        case .permissions: PermissionsPane(model: model)
        case .troubleshooting: TroubleshootingPane(model: model)
        case .about: AboutPane(model: model)
        }
    }
}

struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
                .padding(.horizontal, 20)
                // Clears the traffic lights.
                .padding(.top, 48)
                .padding(.bottom, 12)
            List(selection: Binding<SettingsPane?>(
                get: { model.pane },
                set: { if let pane = $0 { model.pane = pane } })) {
                ForEach(SettingsPane.allCases, id: \.self) { pane in
                    row(pane).tag(pane)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .ignoresSafeArea(.container, edges: .top)
            Divider()
                .padding(.horizontal, 12)
            Button { NSApp.terminate(nil) } label: {
                Label("Quit SimpleMuteMac", systemImage: "power")
            }
            .buttonStyle(.borderless)
            .foregroundColor(.secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(VisualEffect(material: .sidebar).ignoresSafeArea())
    }

    /// The app's icon, name and version.
    private var brand: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 52, height: 52)
                .padding(.leading, -4)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text("SimpleMuteMac")
                .font(.headline)
            Text("Version \(AppInfo.version)")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    private func row(_ pane: SettingsPane) -> some View {
        HStack(spacing: 8) {
            Image(systemName: pane.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(pane.tint.gradient))
            Text(pane.title)
            Spacer()
            if model.needingAttention.contains(pane) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("Needs attention")
            }
        }
    }
}

// MARK: - Building blocks

/// A pane: a large title and one line about it, then grouped sections, scrolling as
/// one when the window is short.
struct Pane<Content: View>: View {
    let pane: SettingsPane
    let summary: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        Form {
            // The title on its own, so the pane's sections below each keep their box.
            Section {} header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(pane.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.primary)
                    Text(summary)
                        .font(.body)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Clears the title bar, level with the sidebar's app name.
                .padding(.top, 36)
                .padding(.bottom, 2)
            }
            content()
        }
        .formStyle(.grouped)
        // Fixed spacing under the transparent title bar, rather than whatever safe area
        // the scroll view picks up, which varied between launches.
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// A section heading inside a pane.
struct GroupTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.headline)
            .foregroundColor(.primary)
            .textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One setting: its name with an optional ⓘ and a caption underneath, and its control
/// on the right.
struct SettingRow<Control: View>: View {
    let title: String
    var caption: String?
    var info: String?
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(title)
                    if let info { InfoButton(info) }
                }
                if let caption {
                    Text(caption)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Controls keep their full size; the caption wraps instead.
            control()
                .fixedSize()
        }
        // Every row as tall as one with a caption: the grouped form estimated rows of
        // mixed heights wrongly, squashing some and shifting the pane down.
        .frame(minHeight: 36)
        .padding(.vertical, 2)
    }
}

/// A switch for the right-hand side of a row.
struct RowSwitch: View {
    let title: String
    let isOn: Binding<Bool>

    var body: some View {
        Toggle(title, isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

/// The translucent material behind the sidebar.
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

// MARK: - General

/// Everything most people ever change: the keys, and whether the app starts at login.
struct GeneralPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Pane(pane: .general,
             summary: "Press \(model.shortcut.displayString) to mute or unmute from any app. "
                + "The menu bar icon appears while the microphone is in use or muted.") {
            Section {
            SettingRow(title: "Mute shortcut",
                       caption: "Works from any app.") {
                ShortcutField(model: model)
            }
            if !model.shortcutRegistered {
                AttentionRow(message: "\(model.shortcut.displayString) could not be registered: "
                             + "macOS or another app already uses it. Choose another.",
                             color: .red)
            }
            SettingRow(title: "Single key",
                       caption: "Mute with a single key press.",
                       info: "It acts when the key comes back up. Pressed with another key, a "
                           + "click, a drag or a scroll it stays an ordinary modifier.\n\n"
                           + "Not recommended where Right ⌥ types characters (AltGr layouts), "
                           + "with Sticky Keys, or if a remapper already uses the key.\n\n"
                           + "Needs Input Monitoring. The shortcut keeps working without it.") {
                Picker("Single key", selection: Binding(get: { model.singleKey },
                                                        set: { model.setSingleKey($0) })) {
                    Text("None").tag(SingleKey?.none)
                    ForEach(SingleKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(SingleKey?.some(key))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            singleKeyStatus
            }

            Section {
                SettingRow(title: "Hold the shortcut",
                           caption: "Hold \(model.shortcut.displayString) to talk while muted.",
                           info: "Tap to toggle, as usual. Hold and the microphone only "
                               + "changes while the keys are down: push-to-talk while muted, "
                               + "push-to-mute while live.") {
                    RowSwitch(title: "Hold the shortcut", isOn: Binding(
                        get: { model.holdToTalk }, set: { model.setHoldToTalk($0) }))
                }
                SettingRow(title: model.singleKey.map { "Hold \($0.displayName) alone" }
                               ?? "Hold the single key alone",
                           caption: model.singleKey == nil ? "Choose a single key first."
                               : "The same, for the single key.",
                           info: "Off by default: a modifier is held all the time while you "
                               + "decide on a shortcut, and with this on that would open a "
                               + "muted microphone after 0.4 s.") {
                    RowSwitch(title: "Hold the single key", isOn: Binding(
                        get: { model.singleKeyHold && model.singleKey != nil },
                        set: { model.setSingleKeyHold($0) }))
                        .disabled(model.singleKey == nil)
                }
            } header: {
                GroupTitle("Hold to Talk")
            }

            Section {
                SettingRow(title: "Launch at Login",
                           caption: "Starts quietly in the background.") {
                    RowSwitch(title: "Launch at Login", isOn: Binding(
                        get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                }
                SettingRow(title: "Welcome", caption: "The first-run setup.") {
                    Button("Show Again") { model.showWelcome() }
                }
            } header: {
                GroupTitle("Startup")
            }
        }
    }

    /// Only shown when the key cannot work.
    @ViewBuilder private var singleKeyStatus: some View {
        let meanwhile = model.shortcutRegistered ? " The shortcut works meanwhile." : ""
        switch model.singleKeyStatus {
        case .off, .active:
            EmptyView()
        case .needsPermission:
            AttentionRow(message: "Needs Input Monitoring. Switch SimpleMuteMac on, or add it "
                         + "with + if it is not listed, then choose Quit & Reopen." + meanwhile,
                         buttonTitle: "Open System Settings…") { model.openInputMonitoringSettings() }
        case .unavailable:
            AttentionRow(message: "Could not watch the key. Quit and reopen SimpleMuteMac." + meanwhile)
        }
    }
}

// MARK: - Meeting apps

struct MeetingAppsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Pane(pane: .meetingApps,
             summary: "SimpleMuteMac presses the app's own Mute button too, so others see you "
                + "muted, and follows a mute you make inside the app.") {
            Section {
                ForEach(model.meetingApps.filter { !$0.app.isBrowser }, id: \.app) { row($0) }
            } header: {
                HStack(spacing: 4) {
                    GroupTitle("Apps")
                        .fixedSize()
                    InfoButton("With more than one of these apps in a meeting, the one noticed joining most "
                               + "recently is kept in step. The shortcut still mutes the microphone "
                               + "for all of them, but the others' own buttons keep their own setting.")
                    Spacer()
                }
            }
            if !model.accessibilityAllowed {
                AttentionRow(message: "Needs Accessibility to read and press the apps' Mute buttons.",
                             buttonTitle: "Allow…") { model.requestAccessibility() }
            }
            Section {
                ForEach(model.meetingApps.filter(\.app.isBrowser), id: \.app) { row($0) }
                SettingRow(title: "Browser extension", caption: extensionCaption,
                           info: "The extension keeps the Mute button of a web meeting in step: Google Meet "
                               + "and the other sites it supports, in Edge, Chrome, Brave or Chromium. It talks "
                               + "only to SimpleMuteMac on this Mac. "
                               + "To add it, choose Install. Edge Add-ons opens its store page in Microsoft "
                               + "Edge, Chrome Web Store in Chrome or Brave; the store keeps it up to date. "
                               + "From a Folder… works in any of these "
                               + "browsers, Edge included: it shows the extension's folder and copies its "
                               + "path; in the browser, open its Extensions page, turn on Developer mode, "
                               + "choose Load unpacked, and pick that folder (⌘⇧G, then paste). Once is "
                               + "enough; SimpleMuteMac updates the folder when it updates, and says here "
                               + "when to reload the extension. Keep one copy per browser profile. Reload "
                               + "any meeting tab open while you add or reload it. "
                               + "Meet's English labels are recognised; in another language a Meet meeting "
                               + "is not detected and only the microphone is muted.") {
                    Menu("Install") {
                        Button("Edge Add-ons (Microsoft Edge)") { model.openEdgeAddOns() }
                        Button("Chrome Web Store (Chrome or Brave)") { model.openChromeWebStore() }
                        Button("From a Folder… (Edge, Chrome, Brave or Chromium)") { model.installExtension() }
                    }
                    .menuStyle(.button)
                    .fixedSize()
                }
                if !model.doubledBrowsers.isEmpty {
                    AttentionRow(message: "\(model.doubledBrowsers.joined(separator: " and ")) has more than one "
                                     + "copy of the extension connected. Nothing to do if they are in different "
                                     + "profiles; in one profile each acts on every meeting tab, so keep one.")
                }
            } header: {
                GroupTitle("Browser")
            }
        }
    }

    private var extensionCaption: String {
        let connected = model.browsers.isEmpty ? "Not connected." : "Connected: \(model.browsers.joined(separator: ", "))."
        guard !model.outdatedBrowsers.isEmpty else { return connected }
        // Said whether or not any browser is connected: an extension too old to talk to the
        // app at all is the commonest case after an update.
        return connected + " An update is ready: reload the extension in \(model.outdatedBrowsers.joined(separator: ", ")), "
            + "then reload any meeting tab."
    }

    private func row(_ status: SyncController.AppStatus) -> some View {
        SettingRow(title: status.app.displayName, caption: caption(status)) {
            RowSwitch(title: status.app.displayName, isOn: Binding(
                get: { status.enabled }, set: { model.setSync(status.app, $0) }))
        }
    }

    private func caption(_ status: SyncController.AppStatus) -> String {
        guard status.enabled else { return "Not synced." }
        let noun = status.app.sessionNoun
        if status.inMeeting {
            guard status.keptInStep else {
                return "In a \(noun) · not kept in step: another app's meeting or call started more recently."
            }
            switch status.agrees {
            case true?: return "In a \(noun) · in sync."
            case false?: return "In a \(noun) · shows \(status.shows == true ? "muted" : "live"), "
                + "microphone \(status.shows == true ? "live" : "muted")."
            case nil: return "In a \(noun)."
            }
        }
        if status.app.isBrowser {
            return status.running ? "No \(noun) detected." : "Needs the browser extension, below."
        }
        return status.running ? "Running · no \(noun) detected." : "Not running."
    }
}

// MARK: - Sound

struct SoundPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Pane(pane: .sound,
             summary: "A short tone confirms each mute and unmute: in every sound, mute falls "
                + "and unmute rises. Also in the menu bar menu under Sound.") {
            Section {
            SettingRow(title: "Feedback sound",
                       caption: model.sound?.detail ?? "No sound when you mute or unmute.") {
                Picker("Feedback sound", selection: Binding(get: { model.sound },
                                                            set: { model.setSound($0) })) {
                    Text("Off").tag(Feedback.Pack?.none)
                    ForEach(Feedback.Pack.allCases, id: \.self) { pack in
                        Text(pack.title).tag(Feedback.Pack?.some(pack))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow(title: "Preview", caption: "Plays the mute tone, then the unmute tone.") {
                Button("Play") { model.previewSound() }
                    .disabled(model.sound == nil)
            }
            }
        }
    }
}

// MARK: - Permissions

struct PermissionsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Pane(pane: .permissions,
             summary: "Muting needs no permission. These are only for the extras; without "
                + "them the shortcut still mutes the microphone.") {
            Section {
            if let updated = model.updated,
               (updated.lostAccessibility && !model.accessibilityAllowed)
                || (updated.lostInputMonitoring && !model.inputMonitoringAllowed) {
                AttentionRow(message: "Updated to \(updated.to), which macOS took for a new app, so it "
                             + "asks again. In each list below that needs it, remove the old "
                             + "SimpleMuteMac entry with –, then allow it again. From 1.0.2 on, "
                             + "updates keep these permissions.")
            }
            SettingRow(title: "Input Monitoring",
                       caption: "For the single key: to tell it tapped alone from used in a "
                           + "shortcut. Key presses are never stored or logged.") {
                HStack(spacing: 10) {
                    PermissionBadge(allowed: model.inputMonitoringAllowed,
                                    neutral: model.singleKey == nil && !model.inputMonitoringAllowed
                                        ? "Not needed" : nil)
                    if !model.inputMonitoringAllowed {
                        Button("Open…") { model.openInputMonitoringSettings() }
                    }
                }
            }
            if model.singleKeyStatus == .needsPermission {
                AttentionRow(message: "If SimpleMuteMac is not in the list, add it with +, then "
                             + "choose Quit & Reopen.")
            }
            SettingRow(title: "Accessibility",
                       caption: "For meeting app sync: to press and read the Mute button "
                           + "in Teams, Zoom and WhatsApp.") {
                HStack(spacing: 10) {
                    PermissionBadge(allowed: model.accessibilityAllowed)
                    if !model.accessibilityAllowed {
                        Button("Allow…") { model.requestAccessibility() }
                    }
                }
            }
            if !model.accessibilityAllowed {
                AttentionRow(message: "Already switched on in System Settings? That entry is "
                             + "from an older build. Remove it with −, then click Allow… again.",
                             color: .secondary)
            }
            }
        }
    }
}

extension AboutPane {
    private var updateCaption: String {
        switch model.update {
        case .idle: return "You have \(AppInfo.version)."
        case .checking: return "Checking…"
        case .upToDate: return "\(AppInfo.version) is the latest version."
        case .downloading(let version, let fraction):
            return "Downloading \(version)… \(Int(fraction * 100))%"
        case .ready(let version):
            if model.microphoneInUse {
                return "\(version) is ready. Install it once the call is over: the app quits and reopens."
            }
            if model.muted {
                return "\(version) is ready. Unmute first: installing restarts SimpleMuteMac, which lifts the mute."
            }
            return "\(version) is ready. The app quits and reopens, in a second or two."
        case .installing: return "Installing…"
        case .needsNewerSystem(let version, let system):
            return "\(version) needs macOS \(system) or later."
        case .failed: return "Could not update."
        }
    }

    @ViewBuilder private var updateControl: some View {
        switch model.update {
        case .checking, .installing:
            ProgressView().controlSize(.small)
        case .downloading(_, let fraction):
            ProgressView(value: fraction).frame(width: 90)
        case .ready(let version):
            HStack(spacing: 8) {
                Button("Release Notes") { model.open(Updater.releaseNotes(version: version)) }
                Button("Install and Relaunch") { model.installUpdate() }
                    .disabled(model.microphoneInUse || model.muted)
            }
        default:
            Button("Check Now") { model.checkForUpdates() }
        }
    }
}

// MARK: - Troubleshooting

struct TroubleshootingPane: View {
    @ObservedObject var model: SettingsModel
    @State private var reportWindow = DiagnosticsWindow.today

    private static let until: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    var body: some View {
        Pane(pane: .troubleshooting,
             summary: "For a microphone that will not behave, and for reporting a problem.") {
            Section {
            SettingRow(title: "Force unmute",
                       caption: "For a silent microphone.",
                       info: "For a microphone that is silent with nothing in macOS to "
                           + "explain it.\n\n"
                           + "Clears the mute on every input device, whatever put it there, "
                           + "sets any input level left at zero back to full, and asks the meeting apps "
                           + "to unmute.") {
                Button(model.forceUnmuteSent ? "Sent to Every Device" : "Force Unmute All") {
                    model.forceUnmute()
                }
                .disabled(model.forceUnmuteSent)
            }
            }

            Section {
                SettingRow(title: "Report a problem",
                           caption: "Saves a diagnostics zip of the span you choose, to attach to a "
                               + "new GitHub issue.",
                           info: "Choose a span that covers when it happened.\n\n"
                               + "The zip holds the log from that span and a summary of your "
                               + "settings, permissions and devices: device names, mute states, "
                               + "timestamps, never audio or anything you type. Your home folder, your "
                               + "name and Bluetooth addresses are taken out where they can be found, "
                               + "which is not a guarantee: look it over before posting it publicly.") {
                    HStack(spacing: 8) {
                        Picker("Covering", selection: $reportWindow) {
                            ForEach(DiagnosticsWindow.allCases, id: \.self) { window in
                                Text(window.title).tag(window)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button(model.reporting ? "Saving…" : "Save Zip") { model.report(reportWindow) }
                            .disabled(model.reporting)
                    }
                }
                if let report = model.report {
                    SettingRow(title: "Saved", caption: report.coverage) {
                        HStack(spacing: 8) {
                            Button("Show Zip") { model.showReport() }
                            Button("Open Issue…") { model.openIssue() }
                        }
                    }
                }
                if let problem = model.reportProblem {
                    AttentionRow(message: problem, color: .red, buttonTitle: "Open Issue…") { model.openIssue() }
                }
                SettingRow(title: "Verbose logging",
                           caption: model.verboseUntil.map { "On until \(Self.until.string(from: $0)), then off by itself." }
                               ?? "For reproducing a problem.",
                           info: "Writes every input device after each change, not just the "
                               + "microphones in use. Turns itself off after a day.") {
                    RowSwitch(title: "Verbose logging",
                              isOn: Binding(get: { model.verboseUntil != nil },
                                            set: { model.setVerboseLogging($0) }))
                }
                SettingRow(title: "Log files",
                           caption: (Log.directory.path as NSString).abbreviatingWithTildeInPath,
                           info: "One file per launch. Each goes a week after it was last written, "
                               + "and the oldest go once they pass 20 MB together.") {
                    Button("Show in Finder") { model.showLog() }
                }
            } header: {
                GroupTitle("Logs")
            }
        }
    }
}

// MARK: - About

struct AboutPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Pane(pane: .about,
             summary: "One shortcut to mute your microphone from anywhere on macOS.") {
            Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SimpleMuteMac").font(.title3.weight(.semibold))
                    Text("Version \(AppInfo.versionString)")
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 4)
            }

            Section {
                if let updated = model.updated {
                    Label("Updated to \(updated.to), from \(updated.from).", systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                }
                SettingRow(title: "Check for updates", caption: updateCaption) {
                    updateControl
                }
                if case .failed(let reason) = model.update {
                    // The list, not a release remembered from an earlier check: the newest
                    // one, which this check could not use, is at its top.
                    AttentionRow(message: reason, buttonTitle: "Releases") { model.open(Updater.releasesPage) }
                }
                SettingRow(title: "Automatically check for updates",
                           caption: "Once a day. An update is downloaded, then installed when you choose.",
                           info: "Asks GitHub for the latest release once a day, as a web page "
                               + "request, with this app's version. Nothing else is sent.\n\n"
                               + "An update is installed only if it is signed with SimpleMuteMac's "
                               + "update key, and never while a microphone is in use.") {
                    RowSwitch(title: "Automatically check for updates",
                              isOn: Binding(get: { model.autoCheckUpdates },
                                            set: { model.setAutoCheckUpdates($0) }))
                }
            } header: {
                GroupTitle("Updates")
            }

            Section {
                SettingRow(title: "Source code", caption: "Issues, ideas and contributions welcome.") {
                    Button("GitHub") { model.open(AppInfo.repository) }
                }
                if let release = model.whatsNew {
                    SettingRow(title: "What's new",
                               caption: release.version == AppInfo.version
                                   ? "The main changes in this version."
                                   : "The main changes in \(release.version).") {
                        Button("Show…") { model.showWhatsNew(release) }
                    }
                } else {
                    SettingRow(title: "What's new") {
                        Button("Changelog") { model.open(AppInfo.changelog) }
                    }
                }
                // The full notice, with every copyright holder, is bundled as LICENSE.txt.
                SettingRow(title: "License", caption: "MIT License") {
                    Button("View") { model.open(AppInfo.license) }
                }
            } header: {
                GroupTitle("Links")
            }
        }
    }
}
