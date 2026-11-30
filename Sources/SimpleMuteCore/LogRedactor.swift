import Foundation

/// Takes personal details out of log text before it leaves the Mac.
///
/// Two things: the home folder (which holds the account name) becomes `~`, and the
/// owner's name in a device name ("Syed's AirPods", "Syed Ali’s iPhone Microphone")
/// becomes "…'s". Device IDs, mute states and times stay: they are what a report needs.
public struct LogRedactor {
    private let home: String

    public init(home: String) {
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
    }

    public func redact(_ text: String) -> String {
        var out = text
        if home.count > 1 {
            // Only the folder itself or a path under it: /Users/sam must not touch /Users/samuel.
            let pattern = NSRegularExpression.escapedPattern(for: home) + "(?=/|$|[^\\p{L}\\p{N}._-])"
            out = Self.replace(pattern, in: out, with: "~")
        }
        // Another account's home folder, should one ever be logged.
        out = Self.replace("/Users/[^/\\s\"'’]+", in: out, with: "/Users/…")
        // One or more capitalised words straight before 's, which is how macOS names a
        // device after its owner. Log messages themselves are lower case.
        out = Self.replace("(?<![\\p{L}\\p{N}])\\p{Lu}[\\p{L}\\-]*(?:[ \\u00A0]\\p{Lu}[\\p{L}\\-]*)*['’]s(?![\\p{L}])",
                           in: out, with: "…'s")
        return out
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range,
                                              withTemplate: NSRegularExpression.escapedTemplate(for: template))
    }
}
