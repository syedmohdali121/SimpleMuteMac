import Foundation

/// The short notes shown after an update, from `Resources/WhatsNew.json`: a few points per
/// version, written for this rather than cut from the changelog.
public struct WhatsNew: Decodable, Equatable, Sendable {
    public struct Point: Decodable, Equatable, Sendable {
        /// Picks the card's icon and colour.
        public enum Kind: String, Decodable, CaseIterable, Sendable {
            case new, meetings, browser, updates, fix
        }
        public let kind: Kind
        public let title: String
        public let detail: String
    }

    public struct Release: Decodable, Equatable, Sendable {
        public let version: String
        /// Empty for a release with nothing worth opening a window for.
        public let points: [Point]
    }

    public let releases: [Release]

    /// The last version without these notes, assumed for a copy that never recorded one.
    public static let lastVersionWithout = "1.4.0"
    public static let mostPoints = 6

    public init(json: Data) throws {
        self = try JSONDecoder().decode(WhatsNew.self, from: json)
    }

    /// Everything new after `seen`, up to `current`, newest first.
    public func points(after seen: String, upTo current: String) -> [Point] {
        guard let seen = AppVersion.numbers(seen) else { return [] }
        let missed = upTo(current).filter { AppVersion.compareParts($0.numbers, seen) > 0 }
        return Array(missed.flatMap(\.release.points).prefix(Self.mostPoints))
    }

    /// The newest release up to `current` that has something to show.
    public func latest(upTo current: String) -> Release? {
        upTo(current).first { !$0.release.points.isEmpty }?.release
    }

    private func upTo(_ current: String) -> [(numbers: [Int], release: Release)] {
        guard let current = AppVersion.numbers(current) else { return [] }
        return releases
            .compactMap { release in AppVersion.numbers(release.version).map { ($0, release) } }
            .filter { AppVersion.compareParts($0.0, current) <= 0 }
            .sorted { AppVersion.compareParts($0.0, $1.0) > 0 }
    }

    /// Whether `release`, opened by hand, showed everything still waiting after `seen`, so
    /// it need not open by itself as well. False with nothing waiting.
    public func settles(_ release: Release, seen: String?, current: String) -> Bool {
        let waiting = seen.map { points(after: $0, upTo: current) } ?? []
        return !waiting.isEmpty && waiting.allSatisfy(release.points.contains)
    }

    // MARK: - Opening by itself

    public enum Opening: Equatable, Sendable {
        /// Leave the record as it is: nothing newer, or not the moment to say so.
        case none
        /// A newer version with nothing worth showing: only record it.
        case settle
        case show([Point])
    }

    /// What opening the app does with the notes. `seen` is the last version whose notes were
    /// settled. A launch at login is silent, a first run gets the welcome, and something
    /// that needs attention in Settings, such as a permission lost in the update, comes
    /// first; the notes wait for the next open.
    public func opening(seen: String?, current: String, launchedAtLogin: Bool = false,
                        welcomeSeen: Bool, needsAttention: Bool = false) -> Opening {
        guard !launchedAtLogin, welcomeSeen, !needsAttention,
              let seen, let before = AppVersion.numbers(seen), let now = AppVersion.numbers(current),
              AppVersion.compareParts(now, before) > 0 else { return .none }
        let points = points(after: seen, upTo: current)
        return points.isEmpty ? .settle : .show(points)
    }
}
