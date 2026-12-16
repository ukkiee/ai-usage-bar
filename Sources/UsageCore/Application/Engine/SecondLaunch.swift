import Foundation

/// Whether this copy of the app should end at launch, before it makes a
/// Menu-Bar Item. Of every copy with this bundle id, this one included, the one
/// launched first stays (the lower pid when two launched at the same moment) and
/// every other copy ends. Each copy works this out from the same list, so two
/// copies that start together and see each other leave exactly one running.
/// An unbundled run (`swift run`) has no bundle id and passes this check.
///
/// The list can differ between copies (each reads it once, as it starts), so
/// the check that decides is `holdStateFolder`: of every process using one
/// state folder, bundled or not, a process that finds its lock held by
/// another ends.
public enum SecondLaunch {
    public struct RunningApp: Equatable, Sendable {
        public var bundleIdentifier: String?
        public var processIdentifier: Int32
        /// nil when the system does not know it; such a copy counts as launched
        /// before any copy with a known launch time.
        public var launchDate: Date?

        public init(bundleIdentifier: String?, processIdentifier: Int32, launchDate: Date? = nil) {
            self.bundleIdentifier = bundleIdentifier
            self.processIdentifier = processIdentifier
            self.launchDate = launchDate
        }
    }

    /// `replaced`: the process an update's waiter said this copy replaces
    /// (`replacedProcess(in:)`). It has ended, but the list may not show that yet.
    public static func shouldQuit(bundleIdentifier: String?, processIdentifier: Int32, launchDate: Date? = nil, running: [RunningApp], replaced: Int32? = nil) -> Bool {
        guard let bundleIdentifier else { return false }
        var copies = running.filter { $0.bundleIdentifier == bundleIdentifier && $0.processIdentifier != replaced }
        if !copies.contains(where: { $0.processIdentifier == processIdentifier }) {
            copies.append(RunningApp(bundleIdentifier: bundleIdentifier, processIdentifier: processIdentifier, launchDate: launchDate))
        }
        let first = copies.min { ($0.launchDate ?? .distantPast, $0.processIdentifier) < ($1.launchDate ?? .distantPast, $1.processIdentifier) }
        return first?.processIdentifier != processIdentifier
    }

    /// What the update's waiter puts before the pid of the app it replaced,
    /// in the arguments it opens the new copy with (`UpdateSwap`).
    public static let replacedFlag = "--replaced-process"

    /// The pid after `replacedFlag`, when it is there and reads as one.
    public static func replacedProcess(in arguments: [String]) -> Int32? {
        guard let at = arguments.firstIndex(of: replacedFlag), at + 1 < arguments.count else { return nil }
        let text = arguments[at + 1]
        guard (1...10).contains(text.utf8.count), text.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              let pid = Int32(text), pid > 1 else { return nil }
        return pid
    }

    /// What became of `instance.lock` in the state folder.
    public enum StateFolderHold {
        /// Taken for as long as the process keeps the lock.
        case held(any HeldLock)
        /// Another process holds it: this copy ends before it makes a Menu-Bar Item.
        case heldElsewhere
        /// It could not be made or opened (a state folder that cannot be
        /// written, say, or a pipe in its place). This copy runs but renews no login, since nothing
        /// keeps a second process from renewing the same one.
        case unavailable

        public var endsThisCopy: Bool {
            if case .heldElsewhere = self { return true }
            return false
        }

        /// Whether this run may start Claude Code or ask for a Codex token;
        /// passed to `UsageEngine`.
        public var renewsLogins: Bool {
            if case .held = self { return true }
            return false
        }
    }

    /// `instance.lock` in the state folder, made when it is not there. Of the
    /// runs on one state folder, only the one holding it renews logins, so the
    /// Delegated Refresh attempts and their 30-minute limit have one writer
    /// across processes; their own locks work within one process only. A run
    /// without it (`unavailable`) may run beside that one and still writes
    /// readings and settings, but starts no Claude Code and sends no refresh
    /// token.
    public static func holdStateFolder(_ environment: Environment) -> StateFolderHold {
        let path = environment.stateDirectory + "/instance.lock"
        do {
            try environment.files.createDirectory(atPath: environment.stateDirectory)
            if let held = try environment.files.lockCreating(atPath: path) { return .held(held) }
            environment.log.log("launch: another copy of the app holds \(path); ending this one")
            return .heldElsewhere
        } catch {
            environment.log.log("launch: could not lock \(path) (\(error)); running without renewing any login")
            return .unavailable
        }
    }
}
