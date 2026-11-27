import AppKit

enum AppInfo {
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    static var versionString: String { "\(version) (build \(build))" }

    static let repository = URL(string: "https://github.com/syedmohdali121/SimpleMuteMac")!
    static let newIssue = URL(string: "https://github.com/syedmohdali121/SimpleMuteMac/issues/new")!
    static let changelog = URL(string: "https://github.com/syedmohdali121/SimpleMuteMac/blob/main/CHANGELOG.md")!
    static let license = URL(string: "https://github.com/syedmohdali121/SimpleMuteMac/blob/main/LICENSE")!
    static let upstream = URL(string: "https://github.com/TuanBT/MacMute")!

    static let inputMonitoringSettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
    static let accessibilitySettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
}
