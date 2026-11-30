import Foundation

/// Takes personal details out of log text before it leaves the Mac.
///
/// - The home folder (which holds the account name) becomes `~`, another one `/Users/…`.
/// - The account's names (short name, and each word of the full name) become `…` wherever
///   they stand as a word, in any case: "AirPods de Syed", "syed's iPhone".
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

    public init(home: String, names: [String] = []) {
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
        // Words of three letters or more: shorter ones are too often ordinary words.
        let words = Set(names.flatMap { $0.split(whereSeparator: { !$0.isLetter && $0 != "-" }) }
            .map(String.init).filter { $0.count >= 3 })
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
