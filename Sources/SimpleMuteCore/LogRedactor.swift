import Foundation

/// Takes personal details out of log text before it leaves the Mac.
///
/// - The home folder (which holds the account name) becomes `~`, another one `/Users/…`.
/// - The account's names (the whole short name, digits and all, and each word of the full
///   name) become `…` wherever they stand as a word, in any case: "AirPods de Syed",
///   "syed's iPhone". Never a word the log itself uses for a state: a "True" in a full name
///   must not turn `muted=true` into `muted=…`.
/// - Capitalised words before 's ("Anne-Marie's AirPods") become "…'s", for a device
///   named after someone else.
/// - Bluetooth addresses, which device IDs carry, become `BT-1`, `BT-2`…, the same alias
///   for the same address throughout one redactor's output.
///
/// It is a pattern, not a guarantee: a name it cannot recognise stays.
/// Not thread-safe: one redactor per export, or per queue.
public final class LogRedactor {
    private let home: String
    private let names: NSRegularExpression?
    private var addresses: [String: String] = [:]

    /// What the log writes for states and devices, never taken for a name.
    static let vocabulary: Set<String> = [
        "true", "false", "nil", "none", "unknown", "live", "mute", "muted", "unmute", "unmuted",
        "silent", "capturing", "idle", "active", "on", "off", "app", "audio", "input", "output",
        "device", "devices", "microphone", "default", "volume", "sound", "teams", "zoom", "meet",
        "whatsapp", "bridge", "snapshot", "baseline", "engine", "capture", "macbook", "pro", "air",
    ]

    /// `names`: each is matched whole, and so is each of its words. Only words with a letter
    /// in them (a number would rewrite timestamps), of three characters or more, as shorter
    /// ones are too often ordinary words; two will do in a script other than Latin ("李雷").
    public init(home: String, names: [String] = []) {
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
        let candidates = names + names.flatMap { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init) }
        let words = Set(candidates.map { $0.trimmingCharacters(in: .whitespaces) })
            .filter { word in
                word.contains(where: \.isLetter) && !Self.vocabulary.contains(word.lowercased())
                    && (word.count >= 3 || (word.count == 2 && word.unicodeScalars.allSatisfy { $0.value > 0x24F }))
            }
            .sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:))
        self.names = words.isEmpty ? nil : try? NSRegularExpression(
            pattern: "(?<![\\p{L}\\p{N}])(?:" + words.joined(separator: "|") + ")(?![\\p{L}\\p{N}])",
            options: [.caseInsensitive])
    }

    public func redact(_ text: String) -> String {
        var out = text
        if home.count > 1 {
            // Only the folder itself or a path under it: /Users/sam must not touch /Users/samuel.
            out = Self.replace(NSRegularExpression.escapedPattern(for: home) + "(?=/|$|[^\\p{L}\\p{N}._-])",
                               in: out, with: "~")
        }
        out = Self.replace("/Users/[^/\\s\"'’]+", in: out, with: "/Users/…")
        out = Self.replace("(?<![\\p{L}\\p{N}])\\p{Lu}[\\p{L}\\-]*(?:[ \\u00A0]\\p{Lu}[\\p{L}\\-]*)*['’]s(?![\\p{L}])",
                           in: out, with: "…'s")
        if let names {
            out = names.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "…")
        }
        return aliasAddresses(out)
    }

    private func aliasAddresses(_ text: String) -> String {
        guard let regex = Self.address else { return text }
        var out = ""
        var last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let key = text[range].uppercased().replacingOccurrences(of: ":", with: "-")
            let alias = addresses[key] ?? "BT-\(addresses.count + 1)"
            addresses[key] = alias
            out += text[last..<range.lowerBound] + alias
            last = range.upperBound
        }
        return out + text[last...]
    }

    private static let address = try? NSRegularExpression(
        pattern: "(?<![0-9A-Fa-f])[0-9A-Fa-f]{2}(?:[-:][0-9A-Fa-f]{2}){5}(?![0-9A-Fa-f])")

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range,
                                              withTemplate: NSRegularExpression.escapedTemplate(for: template))
    }
}
