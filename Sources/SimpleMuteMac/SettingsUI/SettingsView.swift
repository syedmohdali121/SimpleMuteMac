import SwiftUI
import SimpleMuteCore

extension SettingsPane {
    var title: String {
        switch self {
        case .general: return "General"
        case .sound: return "Sound"
        case .permissions: return "Permissions"
        case .troubleshooting: return "Troubleshooting"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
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
        case .sound: return .pink
        case .permissions: return .green
        case .troubleshooting: return .orange
        case .about: return .blue
        }
    }
}

/// The Settings window: a sidebar of panes, in the style of System Settings.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .frame(minWidth: 640, minHeight: 420)
    }

    private var sidebar: some View {
        List(selection: Binding<SettingsPane?>(
            get: { model.pane },
            set: { if let pane = $0 { model.pane = pane } })) {
            Section {
                ForEach(SettingsPane.allCases, id: \.self) { pane in
                    HStack(spacing: 8) {
                        Image(systemName: pane.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 22, height: 22)
                            .background(RoundedRectangle(cornerRadius: 6).fill(pane.tint.gradient))
                        Text(pane.title)
                        Spacer()
                        if model.needingAttention.contains(pane) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 8, height: 8)
                                .accessibilityLabel("Needs attention")
                        }
                    }
                    .tag(pane)
                }
            } header: {
                brand
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                Button { NSApp.terminate(nil) } label: {
                    Label("Quit SimpleMuteMac", systemImage: "power")
                }
                .buttonStyle(.borderless)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    /// The app's icon, name and version, at the top of the sidebar.
    private var brand: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            Text("SimpleMuteMac")
                .font(.headline)
                .foregroundColor(.primary)
            Text("Version \(AppInfo.version)")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .textCase(nil)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var detail: some View {
        switch model.pane {
        case .general: GeneralPane(model: model)
        case .sound: SoundPane(model: model)
        case .permissions: PermissionsPane(model: model)
        case .troubleshooting: TroubleshootingPane(model: model)
        case .about: AboutPane(model: model)
        }
    }
}

// MARK: - General

/// Everything most people ever change: the keys, and whether the app starts at login.
struct GeneralPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Text("Press \(model.shortcut.displayString) to mute or unmute from any app. "
                     + "Closing this window leaves SimpleMuteMac running.")
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Text("The menu bar icon only appears while an app is using the microphone, "
                     + "or while something is muted. To come back here, open SimpleMuteMac "
                     + "again from Spotlight or Applications.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                LabeledContent("Mute shortcut") { ShortcutField(model: model) }
                if !model.shortcutRegistered {
                    AttentionRow(message: "\(model.shortcut.displayString) could not be registered: "
                                 + "macOS or another app already uses it. Choose another.",
                                 color: .red)
                }
                Picker(selection: Binding(get: { model.singleKey },
                                          set: { model.setSingleKey($0) })) {
                    Text("None").tag(SingleKey?.none)
                    ForEach(SingleKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(SingleKey?.some(key))
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Single key")
                        InfoButton("Tap the key on its own to mute or unmute; it acts when "
                                   + "the key comes back up. Pressed with another key, a click, "
                                   + "a drag or a scroll it stays an ordinary modifier.\n\n"
                                   + "Not recommended where Right ⌥ types characters (AltGr "
                                   + "layouts), with Sticky Keys, or if a remapper already uses "
                                   + "the key.\n\nNeeds Input Monitoring. The shortcut keeps "
                                   + "working without it.")
                    }
                }
                singleKeyStatus
            } footer: {
                Text("The shortcut works from any app and needs at least one modifier, or a "
                     + "function key.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("Hold the shortcut (\(model.shortcut.displayString))", isOn: Binding(
                    get: { model.holdToTalk }, set: { model.setHoldToTalk($0) }))
                Toggle(isOn: Binding(get: { model.singleKeyHold && model.singleKey != nil },
                                     set: { model.setSingleKeyHold($0) })) {
                    HStack(spacing: 4) {
                        Text(model.singleKey.map { "Hold \($0.displayName) alone" }
                             ?? "Hold the single key alone")
                        InfoButton("Off by default: a modifier is held all the time while you "
                                   + "decide on a shortcut, and with this on that would open a "
                                   + "muted microphone after 0.4 s.")
                    }
                }
                .disabled(model.singleKey == nil)
            } header: {
                Text("Hold to Talk")
            } footer: {
                Text("Tap to toggle, as usual. Hold and the microphone only changes while the "
                     + "key is down: push-to-talk while muted, push-to-mute while live.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("Launch at Login", isOn: Binding(
                    get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                LabeledContent("Welcome") {
                    Button("Show Welcome Again") { model.showWelcome() }
                }
            }
        }
        .formStyle(.grouped)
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

// MARK: - Sound

struct SoundPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker("Feedback sound", selection: Binding(get: { model.sound },
                                                            set: { model.setSound($0) })) {
                    Text("Off").tag(Feedback.Pack?.none)
                    ForEach(Feedback.Pack.allCases, id: \.self) { pack in
                        Text(pack.title).tag(Feedback.Pack?.some(pack))
                    }
                }
                LabeledContent {
                    Button("Preview") { model.previewSound() }
                        .disabled(model.sound == nil)
                } label: {
                    Text(model.sound?.detail ?? "No sound when you mute or unmute.")
                        .foregroundColor(.secondary)
                }
            } footer: {
                Text("Plays when you mute or unmute: in every sound, mute falls and unmute rises. "
                     + "Also in the menu bar menu under Sound.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Permissions

struct PermissionsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 10) {
                        PermissionBadge(allowed: model.inputMonitoringAllowed,
                                        neutral: model.singleKey == nil && !model.inputMonitoringAllowed
                                            ? "Not needed" : nil)
                        if !model.inputMonitoringAllowed {
                            Button("Open System Settings…") { model.openInputMonitoringSettings() }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Input Monitoring")
                        Text("Only for the single key, to tell it tapped alone from used in a shortcut.")
                            .font(.callout).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.singleKeyStatus == .needsPermission {
                    Text("If SimpleMuteMac is not in the list, add it with +, then choose Quit & Reopen.")
                        .font(.callout).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section {
                LabeledContent {
                    HStack(spacing: 10) {
                        PermissionBadge(allowed: model.accessibilityAllowed)
                        if !model.accessibilityAllowed {
                            Button("Allow…") { model.requestAccessibility() }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility")
                        Text("Used to keep Teams' Mute button in sync.")
                            .font(.callout).foregroundColor(.secondary)
                    }
                }
            } footer: {
                Text("Muting itself needs no permission. Without these, the shortcut still mutes "
                     + "the microphone.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Troubleshooting

struct TroubleshootingPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Button(model.forceUnmuteSent ? "Unmute Sent to Every Device" : "Force Unmute All Devices") {
                        model.forceUnmute()
                    }
                    .disabled(model.forceUnmuteSent)
                } label: {
                    HStack(spacing: 4) {
                        Text("Silent microphone")
                        InfoButton("Clears the mute on every input device, whatever put it "
                                   + "there, sets any input level left at zero back to full, and "
                                   + "asks Teams to unmute. For a microphone that is silent with "
                                   + "nothing in macOS to explain it.")
                    }
                }
            }

            Section {
                LabeledContent("Log file") {
                    Text((Log.file.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent {
                    HStack {
                        Button("Show in Finder") { model.showLog() }
                        Button("Report a Problem…") { model.open(AppInfo.newIssue) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Report a problem")
                        InfoButton("If you were heard while muted, or anything else went wrong, "
                                   + "open a GitHub issue and attach the log file, with the time "
                                   + "it happened.\n\nThe log holds device names and IDs, mute "
                                   + "states, timestamps and settings, never audio or anything "
                                   + "you type. Look it over before posting it publicly.")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About

struct AboutPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SimpleMuteMac").font(.title2.weight(.semibold))
                        Text("Version \(AppInfo.versionString)")
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                        Text("One shortcut to mute your microphone from anywhere on macOS.")
                            .font(.callout).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                LabeledContent {
                    Button("Check for Updates…") {}.disabled(true)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Updates")
                        Text("Coming soon").font(.callout).foregroundColor(.secondary)
                    }
                }
                Toggle("Automatically check for updates", isOn: .constant(false))
                    .disabled(true)
            }

            Section {
                LabeledContent("Source code") {
                    Button("GitHub") { model.open(AppInfo.repository) }
                }
                LabeledContent("What's new") {
                    Button("Changelog") { model.open(AppInfo.changelog) }
                }
                LabeledContent("License") {
                    Button("MIT License") { model.open(AppInfo.license) }
                }
            } footer: {
                HStack(spacing: 4) {
                    Text("Based on")
                    Button("MacMute by TuanBT") { model.open(AppInfo.upstream) }
                        .buttonStyle(.link)
                }
                .font(.callout).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
