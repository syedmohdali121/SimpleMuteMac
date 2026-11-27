import SwiftUI

/// An ⓘ button that shows a longer explanation in a popover, so the form itself stays
/// one line per setting.
struct InfoButton: View {
    let text: String
    @State private var shown = false

    init(_ text: String) { self.text = text }

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle")
                .foregroundColor(.secondary)
        }
        .buttonStyle(.borderless)
        .help("More about this")
        .accessibilityLabel("More information")
        .popover(isPresented: $shown, arrowEdge: .trailing) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
                .padding(14)
        }
    }
}

/// A row that only appears when something needs doing: an orange or red message, with
/// an optional button.
struct AttentionRow: View {
    let message: String
    var color: Color = .orange
    var buttonTitle: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(color)
            Text(message)
                .font(.callout)
                .foregroundColor(color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let buttonTitle {
                Button(buttonTitle, action: action)
            }
        }
    }
}

/// A permission's state as a short word with a coloured symbol.
struct PermissionBadge: View {
    let allowed: Bool
    var neutral: String?

    var body: some View {
        if let neutral {
            Text(neutral).foregroundColor(.secondary)
        } else if allowed {
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
        } else {
            Label("Not allowed", systemImage: "exclamationmark.circle.fill")
                .foregroundColor(.orange)
        }
    }
}
