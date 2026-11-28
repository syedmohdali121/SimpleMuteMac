import SwiftUI
import SimpleMuteCore

/// Shown once, on the first launch made by hand: the few choices worth making up front,
/// each one optional.
struct WelcomeView: View {
    @ObservedObject var model: SettingsModel
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                Section {
                    LabeledContent {
                        ShortcutField(model: model, showsReset: false)
                    } label: {
                        step(1, "Mute shortcut", "Mutes or unmutes from any app.")
                    }
                    if !model.shortcutRegistered {
                        AttentionRow(message: "\(model.shortcut.displayString) is already used by "
                                     + "macOS or another app. Choose another.", color: .red)
                    }
                }
                Section {
                    LabeledContent {
                        Picker("Single key", selection: Binding(get: { model.singleKey },
                                                                set: { model.setSingleKey($0) })) {
                            Text("None").tag(SingleKey?.none)
                            ForEach(SingleKey.allCases, id: \.self) { key in
                                Text(key.displayName).tag(SingleKey?.some(key))
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    } label: {
                        step(2, "Single key (optional)",
                             "Mute with a single key press. Needs Input Monitoring.")
                    }
                    switch model.singleKeyStatus {
                    case .needsPermission:
                        AttentionRow(message: "Needs Input Monitoring.",
                                     buttonTitle: "Open System Settings…") {
                            model.openInputMonitoringSettings()
                        }
                    case .unavailable:
                        AttentionRow(message: "Could not watch the key. Quit and reopen SimpleMuteMac.")
                    case .off, .active:
                        EmptyView()
                    }
                }
                Section {
                    LabeledContent {
                        Toggle("Launch at Login", isOn: Binding(
                            get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    } label: {
                        step(3, "Launch at Login", "Starts quietly in the background.")
                    }
                }
                Section {
                    LabeledContent {
                        if model.accessibilityAllowed {
                            PermissionBadge(allowed: true)
                        } else {
                            Button("Allow…") { model.requestAccessibility() }
                        }
                    } label: {
                        step(4, "Meeting app sync (optional)",
                             "Keeps the Mute button in Teams, Zoom and WhatsApp in step. Needs Accessibility.")
                    }
                }
            }
            .formStyle(.grouped)
            footer
        }
        .frame(minWidth: 480, minHeight: 520)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text("Welcome to SimpleMuteMac").font(.title2.weight(.semibold))
                Text("The menu bar icon appears while the microphone is in use or muted. "
                     + "Open SimpleMuteMac again from Spotlight to change anything later.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 24)
        // Clears the traffic lights.
        .padding(.top, 36)
    }

    private var footer: some View {
        HStack {
            Button("Open Settings…") { model.openSettings() }
            Spacer()
            Button("Done", action: done)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundColor(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
