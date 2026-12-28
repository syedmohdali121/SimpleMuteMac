import SwiftUI
import SimpleMuteCore

/// What changed, in a few cards. Opens by itself after an update worth mentioning, and from
/// Settings › About.
struct WhatsNewView: View {
    let points: [WhatsNew.Point]
    let version: String
    /// The version updated from, when it opened after an update and that is known.
    var from: String?
    var seeAll: () -> Void
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ViewThatFits(in: .vertical) {
                cards
                VStack(spacing: 0) {
                    ScrollView { cards }
                    Divider()
                }
            }
            Spacer(minLength: 0)
            footer
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text("What’s new in SimpleMuteMac").font(.title2.weight(.semibold))
                Text("Version \(version)" + (from.map { " · updated from \($0)" } ?? ""))
                    .font(.callout).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        // Clears the traffic lights.
        .padding(.top, 36)
    }

    private var cards: some View {
        VStack(spacing: 10) {
            ForEach(Array(points.enumerated()), id: \.offset) { card($0.element) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private func card(_ point: WhatsNew.Point) -> some View {
        HStack(spacing: 14) {
            Image(systemName: point.kind.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(point.kind.color))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(point.title).font(.headline)
                Text(point.detail).font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack {
            Button("See All Changes…", action: seeAll)
            Spacer()
            Button("Done", action: done)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 18)
    }
}

private extension WhatsNew.Point.Kind {
    var symbol: String {
        switch self {
        case .new: return "sparkles"
        case .meetings: return "video.fill"
        case .browser: return "puzzlepiece.extension.fill"
        case .updates: return "arrow.triangle.2.circlepath"
        case .fix: return "checkmark"
        }
    }

    var color: Color {
        switch self {
        case .new: return .blue
        case .meetings: return .purple
        case .browser: return .orange
        case .updates: return .pink
        case .fix: return .green
        }
    }
}
