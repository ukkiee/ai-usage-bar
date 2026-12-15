import Foundation

/// The language every on-screen string is written in. The app picks it once at
/// launch from macOS's first preferred language and keeps it while it runs.
public enum AppLanguage: Sendable, Equatable {
    case korean
    case english

    /// Korean only when the first preferred language is Korean. A Korean entry
    /// further down the list still means English; Bundle localization would pick
    /// it instead, which is why strings are not looked up through Bundle (ADR 0008).
    public static func from(preferredLanguages: [String]) -> AppLanguage {
        guard let first = preferredLanguages.first else { return .english }
        let code = first.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() }
        return code == "ko" ? .korean : .english
    }

    /// What strings are drawn in now: the task's override, else the launch choice.
    public static var current: AppLanguage { override ?? launch.value }

    /// For tests that need English: set for their own task only, so the tests
    /// running beside them keep the default.
    @TaskLocal public static var override: AppLanguage?

    /// Called by the app before it draws anything. Korean until then, the
    /// language the tests' expected strings are written in.
    public static func useAtLaunch(_ language: AppLanguage) {
        launch.value = language
    }

    private static let launch = LaunchLanguage()
}

private final class LaunchLanguage: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = AppLanguage.korean

    var value: AppLanguage {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// The string in the current language. Both are required, so no string can
/// ship in one language only.
public func localized(_ korean: String, en english: String) -> String {
    AppLanguage.current == .korean ? korean : english
}
