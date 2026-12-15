import Foundation

/// A link the new folder gets: `<folder>/<name>` pointing at `destination`,
/// written exactly as the account it was copied from wrote it.
public struct PlannedLink: Equatable, Sendable {
    public var name: String
    public var destination: String

    public init(name: String, destination: String) {
        self.name = name
        self.destination = destination
    }
}

public struct SkippedLink: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Nothing is at the destination.
        case targetMissing
        /// The folder already holds something by that name; it is left alone.
        case alreadyInFolder
        /// `.claude.json` carries the user's own MCP servers (and the login's
        /// email), which belong to one Account.
        case userMCP
        /// A login file: linking it would make the new Account a copy of another.
        case login
    }

    public var name: String
    public var destination: String
    public var reason: Reason

    public init(name: String, destination: String, reason: Reason) {
        self.name = name
        self.destination = destination
        self.reason = reason
    }
}

/// What making a new Account will do, worked out before anything is made.
public struct AccountCreationPlan: Equatable, Sendable {
    public var provider: Provider
    /// The new home, `<home>/.claude-<name>` or `<home>/.codex-<name>`.
    public var folder: String
    /// false: a folder without a login is already there and is used as it is.
    public var createsFolder: Bool
    public var links: [PlannedLink]
    public var skipped: [SkippedLink]
    /// The secondary Account whose links are copied ("claude-sub"), or nil for
    /// the default list.
    public var sharedFrom: String?
}

/// The new-account sheet as drawn.
public struct AddAccountSheet: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case editing
        /// The CLI is running: "Finish signing in in your browser" and Cancel.
        case running
        /// A login left under the folder's name is being signed out before
        /// anything is made: "Clearing the previous login…", "Continue" off.
        case clearingLeftoverLogin
        case failed(String)
    }

    public static var title: String { localized("새 계정 로그인", en: "Sign In to a New Account") }
    public static var providerTitle: String { localized("서비스", en: "Service") }
    public static var nameTitle: String { localized("이름", en: "Name") }
    public static var logInTitle: String { localized("브라우저로 로그인", en: "Sign In with Browser") }
    public static var cancelTitle: String { localized("취소", en: "Cancel") }
    public static var waitingText: String { localized("브라우저에서 로그인을 마쳐 주세요", en: "Finish signing in in your browser") }
    public static var nameRule: String { localized("이름은 영문·숫자·-·_만 쓸 수 있어요", en: "Names may use only letters, digits, - and _") }
    public static var alreadyLoggedIn: String { localized("이미 로그인된 폴더예요", en: "This folder is already signed in") }
    public static var notAFolder: String { localized("같은 이름의 파일이 있어요", en: "A file with that name exists") }
    public static var folderFailed: String { localized("폴더를 만들지 못했어요", en: "Couldn't create the folder") }
    public static var folderUnknown: String { localized("폴더를 확인하지 못했어요", en: "Couldn't check the folder") }
    public static var planChanged: String { localized("폴더 상태가 바뀌었어요. 확인하고 다시 눌러 주세요", en: "The folder changed. Check it and press again") }
    /// Under the name while a press waits for the try before to end.
    public static var earlierFlowText: String { localized("이전 시도를 정리하는 중…", en: "Cleaning up the previous attempt…") }
    /// Under the name while a login left at the path is signed out.
    public static var clearingLeftoverText: String { localized("이전 로그인을 정리하는 중…", en: "Clearing the previous login…") }
    /// The sign-out of a left login did not count: no CLI login starts.
    public static var leftoverNotCleared: String { localized("이전 로그인을 지우지 못했어요", en: "Couldn't clear the previous login") }

    public static func commandMissing(_ provider: Provider) -> String {
        localized(provider.rawValue + " 명령을 찾지 못했어요", en: "Couldn't find the " + provider.rawValue + " command")
    }

    static func folderLine(_ path: String) -> String { localized("폴더: ", en: "Folder: ") + path }

    /// A failed try's reason that the problem repeats is shown once, as the problem.
    mutating func showingRepeatedFailureOnce() {
        if case .failed(let reason) = phase, reason == problem { phase = .editing }
    }

    /// "Sign In to a New Account", or "Sign In to <name> Again" for an Account logged in again.
    public var title: String = Self.title
    /// No service picker and no name field: the folder is the Account's.
    public var isRelogin = false
    public var provider: Provider
    public var name: String
    /// "Folder: ~/.claude-work".
    public var folderText: String
    public var hint: String
    /// The warning under the name: why the button is off, or that the press
    /// found the folder changed and made nothing. Nil for a blank name.
    public var problem: String?
    public var canLogIn: Bool
    public var phase: Phase
    /// Nil when the name or the folder is refused.
    public var plan: AccountCreationPlan?
    /// A press waits for the try before of the same folder: "Continue" is off.
    public var waitsForEarlierFlow = false

    public init(provider: Provider, name: String, folderText: String, hint: String, problem: String?, canLogIn: Bool, phase: Phase = .editing, plan: AccountCreationPlan? = nil) {
        self.provider = provider
        self.name = name
        self.folderText = folderText
        self.hint = hint
        self.problem = problem
        self.canLogIn = canLogIn
        self.phase = phase
        self.plan = plan
    }
}

extension AddAccountSheet {
    /// "Sign In Again" of an Account: the same CLI login into its own folder.
    public static func relogin(_ account: AccountSnapshot, homeDirectory: String, commandFound: Bool, phase: Phase = .running) -> AddAccountSheet {
        let folder = account.home.hasPrefix(homeDirectory + "/") ? "~" + account.home.dropFirst(homeDirectory.count) : account.home
        var sheet = AddAccountSheet(
            provider: account.provider, name: account.name, folderText: folderLine(folder), hint: "",
            problem: commandFound ? nil : commandMissing(account.provider), canLogIn: commandFound, phase: commandFound ? phase : .editing
        )
        switch AppLanguage.current {
        case .korean: sheet.title = account.name + " " + PanelWarning.reloginTitle
        case .english: sheet.title = "Sign In to " + account.name + " Again"
        }
        sheet.isRelogin = true
        return sheet
    }
}

/// "Sign In to a New Account": checks the name, plans the folder and its links, makes them.
/// The login itself is `CLILogin`; the app writes no login (ADR 0001).
public struct AccountCreation: Sendable {
    /// Taken from `.claude-sub` and `.codex-work` as measured: the
    /// settings and records that are not tied to one login.
    public static let defaultLinks: [Provider: [String]] = [
        .claude: ["settings.json", "plugins", "projects", "skills", "output-styles"],
        .codex: ["config.toml", "AGENTS.md", "hooks.json", "rules", "skills", "plugins", "sessions", "archived_sessions", "session_index.jsonl", "history.jsonl"],
    ]
    static let loginFiles: Set<String> = [".credentials.json", "auth.json"]
    static let userMCPFile = ".claude.json"

    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    /// The sheet for what is typed. `accounts` in the user's order, Hidden ones
    /// included: the first secondary Account of the Provider lends its links.
    /// A failed try's reason that this check finds again is shown once, as the
    /// problem.
    public func sheet(provider: Provider, name: String, accounts: [AccountSnapshot], phase: AddAccountSheet.Phase = .editing) async -> AddAccountSheet {
        var sheet = await checked(provider: provider, name: name, accounts: accounts, phase: phase)
        sheet.showingRepeatedFailureOnce()
        return sheet
    }

    private func checked(provider: Provider, name: String, accounts: [AccountSnapshot], phase: AddAccountSheet.Phase) async -> AddAccountSheet {
        var sheet = Self.preview(provider: provider, name: name, accounts: accounts, phase: phase)
        guard Self.isValidName(name) else { return sheet }
        switch await plan(provider: provider, name: name, accounts: accounts) {
        case .failure(let refusal):
            sheet.problem = refusal.message
            return sheet
        case .success(let plan):
            sheet.plan = plan
        }
        guard CLILogin(environment: environment).findCommand(provider) != nil else {
            sheet.problem = AddAccountSheet.commandMissing(provider)
            return sheet
        }
        sheet.canLogIn = true
        return sheet
    }

    /// What the input alone decides, with the button off: the folder, the hint
    /// and the name rule. Nothing on disk is looked at.
    public static func preview(provider: Provider, name: String, accounts: [AccountSnapshot], phase: AddAccountSheet.Phase = .editing) -> AddAccountSheet {
        let sharer = secondary(of: provider, in: accounts).map { ($0.home as NSString).lastPathComponent }.map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
        var hint: String
        switch AppLanguage.current {
        case .korean:
            hint = "설정·스킬·플러그인은 " + (sharer.map { $0 + "처럼 " } ?? "") + "기본 계정과 공유해요."
            if provider == .claude { hint += " 사용자 MCP는 따로 등록해야 해요." }
        case .english:
            hint = "Settings, skills and plugins are shared with the default account" + (sharer.map { ", as with " + $0 } ?? "") + "."
            if provider == .claude { hint += " User MCP servers must be added separately." }
        }
        return AddAccountSheet(
            provider: provider, name: name, folderText: AddAccountSheet.folderLine("~/." + provider.rawValue + "-" + name), hint: hint,
            problem: name.isEmpty || isValidName(name) ? nil : AddAccountSheet.nameRule, canLogIn: false, phase: phase
        )
    }

    /// The name the name screen starts with: the first number from 2 up whose
    /// folder `~/.<service>-<n>` is not there (a dangling link or one that
    /// cannot be looked at counts as there) and is no listed Account's folder
    /// name. Empty past 999.
    public func nextFreeName(_ provider: Provider, accounts: [AccountSnapshot]) -> String {
        let taken = Set(accounts.map { ($0.home as NSString).lastPathComponent.lowercased() })
        for number in 2...999 {
            let folder = "." + provider.rawValue + "-" + String(number)
            guard !taken.contains(folder.lowercased()), environment.files.presence(atPath: environment.homeDirectory + "/" + folder) == .absent else { continue }
            return String(number)
        }
        return ""
    }

    /// `<home>/.claude-<name>` or `<home>/.codex-<name>`.
    public func folder(_ provider: Provider, name: String) -> String {
        environment.homeDirectory + "/." + provider.rawValue + "-" + name
    }

    /// ASCII letters, digits, `-` and `_`: the names discovery takes as an Account.
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", "-", "_": true
            default: false
            }
        }
    }

    struct Refusal: Error, Equatable {
        let message: String
    }

    /// The one check both the sheet and the press go through. A folder that
    /// may hold a login of either service, or that is a listed Account's real
    /// folder under another name, is refused: the CLI would log in over it.
    func plan(provider: Provider, name: String, accounts: [AccountSnapshot]) async -> Result<AccountCreationPlan, Refusal> {
        await plan(provider: provider, name: name, accounts: accounts, again: true)
    }

    /// `again`: a folder gone while the Keychain answered is planned once more,
    /// as it is now.
    private func plan(provider: Provider, name: String, accounts: [AccountSnapshot], again: Bool) async -> Result<AccountCreationPlan, Refusal> {
        let folder = folder(provider, name: name)
        let files = environment.files
        let secondary = Self.secondary(of: provider, in: accounts)
        let exists: Bool
        switch files.presence(atPath: folder) {
        case .absent: exists = false
        case .present: exists = true
        case .unknown: return .failure(Refusal(message: AddAccountSheet.folderUnknown))
        }
        if exists {
            guard files.isDirectory(atPath: folder) else {
                // "<folder>/." is looked up through a link at the name, so a target
                // that cannot be looked at answers unknown, and a file not a folder.
                let unknown = files.presence(atPath: folder + "/.") == .unknown
                return .failure(Refusal(message: unknown ? AddAccountSheet.folderUnknown : AddAccountSheet.notAFolder))
            }
            if let refusal = loginRefusal(folder: folder, accounts: accounts) { return .failure(refusal) }
            switch await keychainAnswer(existing: folder) {
            case .mayHold: return .failure(Refusal(message: AddAccountSheet.alreadyLoggedIn))
            case .gone:
                guard again else { return .failure(Refusal(message: AddAccountSheet.folderUnknown)) }
                return await plan(provider: provider, name: name, accounts: accounts, again: false)
            case .none: break
            }
        }

        var wanted: [PlannedLink]
        var skipped: [SkippedLink] = []
        if let secondary {
            let entries = ((try? files.contentsOfDirectory(atPath: secondary.home)) ?? []).sorted()
            wanted = []
            for entry in entries {
                guard let destination = files.symbolicLinkDestination(atPath: secondary.home + "/" + entry) else { continue }
                if Self.loginFiles.contains(entry) {
                    skipped.append(SkippedLink(name: entry, destination: destination, reason: .login))
                } else if provider == .claude, entry == Self.userMCPFile {
                    skipped.append(SkippedLink(name: entry, destination: destination, reason: .userMCP))
                } else {
                    wanted.append(PlannedLink(name: entry, destination: destination))
                }
            }
        } else {
            let base = environment.homeDirectory + "/." + provider.rawValue + "/"
            wanted = Self.defaultLinks[provider, default: []].map { PlannedLink(name: $0, destination: base + $0) }
        }

        var links: [PlannedLink] = []
        for link in wanted {
            let at = folder + "/" + link.name
            if exists, files.mayExist(atPath: at) {
                skipped.append(SkippedLink(name: link.name, destination: link.destination, reason: .alreadyInFolder))
                continue
            }
            // A relative destination is read from the new folder, where the link will be.
            // Read lexically: the folder may not exist yet.
            let target = URL(fileURLWithPath: link.destination, relativeTo: URL(fileURLWithPath: folder + "/")).standardized.path
            if files.fileExists(atPath: target) {
                links.append(link)
            } else {
                skipped.append(SkippedLink(name: link.name, destination: link.destination, reason: .targetMissing))
            }
        }
        let sharer = secondary.map { ($0.home as NSString).lastPathComponent }.map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
        return .success(AccountCreationPlan(provider: provider, folder: folder, createsFolder: !exists, links: links, skipped: skipped, sharedFrom: sharer))
    }

    /// What refuses an existing folder without asking the Keychain: either
    /// service's login file may be there (read or not, a link to nowhere, or a
    /// folder that may not be searched), or the folder is a listed Account's
    /// real folder under another name.
    private func loginRefusal(folder: String, accounts: [AccountSnapshot]) -> Refusal? {
        let files = environment.files
        if Self.loginFiles.contains(where: { files.mayExist(atPath: folder + "/" + $0) }) {
            return Refusal(message: AddAccountSheet.alreadyLoggedIn)
        }
        let real = files.resolvingSymlinks(inPath: folder)
        if accounts.contains(where: { files.resolvingSymlinks(inPath: $0.home) == real }) {
            return Refusal(message: AddAccountSheet.alreadyLoggedIn)
        }
        return nil
    }

    /// Why a new Account's CLI may not start in `folder` now: a login of
    /// either service is there, as a login file or a Claude Keychain item
    /// under the folder's name, or the folder is the real folder of an Account
    /// listed by then (`accounts`, asked last). Nil for a folder that is not
    /// there yet. The Keychain may take seconds to answer: the login files are
    /// looked at again after every wait, so nothing is awaited between that
    /// last look and the CLI's start.
    func loginRefusal(inFolder folder: String, accounts: @Sendable () async -> [AccountSnapshot]) async -> String? {
        let files = environment.files
        guard files.presence(atPath: folder) != .absent else { return nil }
        if Self.loginFiles.contains(where: { files.mayExist(atPath: folder + "/" + $0) }) { return AddAccountSheet.alreadyLoggedIn }
        if await keychainMayHoldLogin(existing: folder) {
            return AddAccountSheet.alreadyLoggedIn
        }
        let listed = await accounts()
        return loginRefusal(folder: folder, accounts: listed)?.message
    }

    /// Whether Claude's Keychain may hold a login for a folder that is there.
    /// A folder gone or replaced while the Keychain answered is not.
    func keychainMayHoldLogin(existing folder: String) async -> Bool {
        await keychainAnswer(existing: folder) == .mayHold
    }

    /// Claude's Keychain asked about an existing folder under every name it
    /// may have been logged in by (`keychainNames(existing:)`), each only
    /// while the path is still the folder first looked at.
    func keychainAnswer(existing folder: String) async -> KeychainNamesAnswer {
        let files = environment.files
        let real = files.resolvingSymlinks(inPath: folder)
        let folders = environment.folders
        let identity = folders.folderIdentity(following: folder)
        return await Self.keychainMayHoldLogin(names: keychainNames(existing: folder), store: ClaudeCredentialStore(environment: environment)) {
            files.presence(atPath: folder) != .absent && files.resolvingSymlinks(inPath: folder) == real
                && (identity == nil || folders.folderIdentity(following: folder) == identity)
        }
    }

    /// The names a Claude Keychain item of an existing folder may be under:
    /// the name typed, its real path as Foundation spells it, and its physical
    /// path as `realpath(3)` spells it. The item's name is hashed from the
    /// exact spelling the CLI was given, and the two real-path spellings differ
    /// under /tmp and /var (Foundation drops the /private that `realpath` keeps).
    func keychainNames(existing folder: String) -> [String] {
        var names = [folder, environment.files.resolvingSymlinks(inPath: folder)]
        if let physical = environment.folders.physicalPath(folder) { names.append(physical) }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    enum KeychainNamesAnswer: Equatable {
        /// No name has an item.
        case none
        /// Some name has, or may have, an item.
        case mayHold
        /// The folder went, or was replaced, before every name was asked.
        case gone
    }

    /// Asks Claude's Keychain about `names` one at a time, each only while
    /// `stillThere` says the folder is still the one asked about: the
    /// Keychain may take seconds to answer, and a folder gone meanwhile is
    /// asked about no more.
    static func keychainMayHoldLogin(names: [String], store: ClaudeCredentialStore, stillThere: () -> Bool) async -> KeychainNamesAnswer {
        for name in names {
            guard stillThere() else { return .gone }
            if await store.keychainMayHoldLogin(home: name) { return .mayHold }
        }
        return .none
    }

    /// The press's last look, after the Keychain answered and just before the
    /// first link: a login file, or an Account listed by then (`accounts`), that
    /// appeared while the press was checked refuses it. A folder the plan makes
    /// needs no look, since making it fails when anything is there by then.
    /// What appears between this look and the first link is not seen.
    /// Whether a new Claude Account's path holds a login left behind with no
    /// folder: nothing is at the path, and Claude's Keychain has,
    /// or may have, an item under the path as written. Codex keeps its login
    /// only in the folder, so it never has one.
    public func leftoverLogin(_ plan: AccountCreationPlan) async -> Bool {
        guard plan.provider == .claude, plan.createsFolder, environment.files.presence(atPath: plan.folder) == .absent else { return false }
        return await ClaudeCredentialStore(environment: environment).keychainMayHoldLogin(home: plan.folder)
    }

    public func refusalBeforeMaking(_ plan: AccountCreationPlan, accounts: [AccountSnapshot]) -> String? {
        plan.createsFolder ? nil : loginRefusal(folder: plan.folder, accounts: accounts)?.message
    }

    /// Makes the planned folder and links. Something that appeared since the plan
    /// stops it with an error rather than being replaced.
    public func make(_ plan: AccountCreationPlan, with maker: any AccountFolderMaker) throws {
        if plan.createsFolder {
            try maker.createDirectory(atPath: plan.folder)
        } else {
            try maker.useExistingFolder(atPath: plan.folder)
        }
        for link in plan.links {
            try maker.createSymbolicLink(atPath: plan.folder + "/" + link.name, withDestinationPath: link.destination)
        }
    }

    static func secondary(of provider: Provider, in accounts: [AccountSnapshot]) -> AccountSnapshot? {
        accounts.first { $0.provider == provider && !$0.isDefault }
    }
}

/// A folder a new-account flow made, held open from the moment it was made:
/// what it holds is looked at through that open folder, and its path is
/// matched to it again just before it goes to the Trash. Only an empty folder
/// that is no link is taken as made.
public final class MadeFolder: Equatable, @unchecked Sendable {
    public let path: String
    let identity: FolderIdentity
    /// The folder itself, held with the folder it was made in.
    private let held: any HeldFolderAtPath

    enum Look {
        /// Nothing inside keeps it; every folder in it (itself included).
        case looked(folders: Set<FolderIdentity>)
        case kept(String)
    }

    private struct Keep: Error {
        let reason: String
    }

    private init(path: String, identity: FolderIdentity, held: any HeldFolderAtPath) {
        self.path = path
        self.identity = identity
        self.held = held
    }

    public static func == (lhs: MadeFolder, rhs: MadeFolder) -> Bool { lhs === rhs }

    /// What is at `path` right after it was made, or nil when that is a link,
    /// not a folder, or a folder that already holds something. `holding`: a
    /// folder made by someone else for the flow (`claude auth logout` remakes
    /// one with `.claude.json` and `backups`) may hold things.
    static func open(_ path: String, holding: Bool = false, in folders: any FolderInspector) -> MadeFolder? {
        guard let held = folders.openFolder(atPath: path), let identity = held.identity,
              let names = held.names(), holding || names.isEmpty else { return nil }
        return MadeFolder(path: path, identity: identity, held: held)
    }

    /// The path still names this very folder, not one made again or a link.
    func isAtItsPath() -> Bool { held.isAtItsPath() }

    /// Where the open folder is now, as the file system names it.
    var currentPath: String? { held.currentPath }

    /// Looks at everything inside, at any depth, without following a link. A
    /// login file anywhere, under any case of its name, or anything that
    /// cannot be looked at, keeps it.
    func lookInside() -> Look {
        var folders: Set<FolderIdentity> = [identity]
        do {
            try Self.look(in: held, device: identity.device, folders: &folders)
            return .looked(folders: folders)
        } catch {
            return .kept((error as? Keep)?.reason ?? "\(error)")
        }
    }

    private static func look(in folder: any HeldFolder, device: Int64, folders: inout Set<FolderIdentity>) throws {
        // Asked of the file system as well as read off the names: a volume that
        // ignores case opens a login file under any case of its name.
        for login in AccountCreation.loginFiles {
            if folder.entry(named: login) != .missing { throw Keep(reason: "a login file may be there") }
        }
        guard let names = folder.names() else { throw Keep(reason: "could not list a folder inside") }
        for name in names {
            if AccountCreation.loginFiles.contains(name.lowercased()) { throw Keep(reason: "a login file may be there") }
            guard case .found(let identity, let isFolder) = folder.entry(named: name) else { throw Keep(reason: "could not look at \(name)") }
            guard isFolder else { continue }
            // Another volume mounted inside is not this folder's to move.
            guard identity.device == device else { throw Keep(reason: "another volume inside") }
            guard let inner = folder.openFolder(named: name) else { throw Keep(reason: "could not open \(name)") }
            guard inner.identity == identity else { throw Keep(reason: "\(name) changed") }
            folders.insert(identity)
            try look(in: inner, device: device, folders: &folders)
        }
    }
}

/// The new-account flows still running, or still judging their folder, by the
/// folder's path: a new press of the same name waits for the one before.
final class NewAccountFlows: @unchecked Sendable {
    static let shared = NewAccountFlows()
    private let lock = NSLock()
    private var open: [ObjectIdentifier: String] = [:]

    func add(_ flow: AnyObject, path: String) { lock.withLock { open[ObjectIdentifier(flow)] = path.lowercased() } }
    func remove(_ flow: AnyObject) { lock.withLock { _ = open.removeValue(forKey: ObjectIdentifier(flow)) } }
    func isOpen(_ path: String) -> Bool { lock.withLock { open.values.contains(path.lowercased()) } }
}

/// The maker of one new-account flow, and the one place that decides how its
/// CLI runs end: a login is told once, and only for a run
/// whose CLI exited 0 with a login in the folder; no CLI starts once the flow
/// has ended, or outside the folder and links prepared for it; the folder the
/// flow made goes to the Trash, never deleted, when the flow ends without a
/// login. Each CLI run is one `Run`: the first, then one per switch between
/// the browser and the device code. The latest run ending without a login
/// ends the flow; the folder is looked at once, after every run has ended its
/// CLI's group.
public final class NewAccountFolder: AccountFolderMaker, @unchecked Sendable {
    public struct Run: Sendable {
        fileprivate let number: Int
    }

    /// What the app does after a run: show the login once, show the flow's
    /// end, or nothing while another run of the flow goes on.
    public enum Step: Equatable, Sendable {
        case loggedIn
        /// The flow ended without a login with the latest run's outcome, and
        /// its folder was judged: `trashed` when it went to the Trash.
        case ended(CLILoginOutcome, trashed: Bool)
        case continues
    }

    /// The folder a run's CLI starts in, as this try prepared it.
    private struct Prepared {
        let path: String
        let identity: FolderIdentity
        /// Used as it was: a link at its name is followed to it.
        let follows: Bool
        /// The links this try made in it.
        var links: [PlannedLink] = []
    }

    /// How long a press waits for an earlier flow of the same folder to end.
    static let earlierFlowWait: Double = 10
    /// How many times the flow's end asks for the list again when it changed
    /// while the Keychain was asked, before it keeps the folder.
    static let listTries = 3

    private let creation: AccountCreation
    private let base: any AccountFolderMaker
    private let lock = NSLock()
    /// The folder this flow made; nil while it made none, or when what was at
    /// the path once made was not an empty folder: then nothing goes.
    private var made: MadeFolder?
    private var prepared: Prepared?
    private var latest = 0
    private var running = 0
    private var ending = false
    private var loggedIn = false
    private var told = false
    private var lastOutcome: CLILoginOutcome = .cancelled
    private var groupsEnded = true
    /// The folder a sign-out of a left login made at the plan's path, which
    /// `createDirectory` uses in place of making one.
    private var signedOut: MadeFolder?

    /// What clearing a left login before the folder is made came to.
    public enum LeftoverLogin: Equatable, Sendable {
        /// None was there: the plan goes on as it was.
        case none
        /// Signed out. The folder the CLI made, if any, is this flow's own.
        case cleared
        /// Not signed out: no CLI login may start. `trashed`: the folder the
        /// sign-out made went to the Trash.
        case notCleared(SignOutFailure, trashed: Bool)
    }

    public init(creation: AccountCreation, maker: any AccountFolderMaker) {
        self.creation = creation
        base = maker
    }

    /// The folder this flow made, for a later try of the same name to take on
    /// (`NewAccountForm`).
    public var madeFolder: MadeFolder? { lock.withLock { made } }

    /// Takes on a folder an earlier try of this flow made, before `make`.
    public func takeOn(_ folder: MadeFolder) {
        lock.withLock { if made == nil { made = folder } }
    }

    /// Makes the folder and takes it as this flow's only when what is at the
    /// path then is told to be the very folder made; otherwise throws
    /// `UnconfirmedFolder`, before any link.
    public func createDirectory(atPath path: String) throws {
        lock.withLock { prepared = nil }
        // A sign-out made the folder in place of this one: it is used as made.
        if let signedOut = lock.withLock({ signedOut }), signedOut.path == path, signedOut.isAtItsPath() {
            lock.withLock {
                made = signedOut
                prepared = Prepared(path: path, identity: signedOut.identity, follows: false)
            }
            return
        }
        try base.createDirectory(atPath: path)
        guard let opened = MadeFolder.open(path, in: creation.environment.folders) else { throw UnconfirmedFolder() }
        lock.withLock {
            if made.map({ !$0.isAtItsPath() }) ?? true { made = opened }
            prepared = Prepared(path: path, identity: opened.identity, follows: false)
        }
    }

    /// An existing folder is used under any name that leads to it, a link
    /// too, and only used: it is never taken as this flow's.
    public func useExistingFolder(atPath path: String) throws {
        lock.withLock { prepared = nil }
        try base.useExistingFolder(atPath: path)
        guard let identity = creation.environment.folders.folderIdentity(following: path) else { throw UnconfirmedFolder() }
        lock.withLock {
            if let made, made.path == path, !made.isAtItsPath() { self.made = nil }
            prepared = Prepared(path: path, identity: identity, follows: true)
        }
    }

    /// Only into the folder prepared, while its path still leads to it.
    public func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        guard let prepared = lock.withLock({ prepared }), (path as NSString).deletingLastPathComponent == prepared.path,
              identityNow(of: prepared) == prepared.identity else { throw UnconfirmedFolder() }
        try base.createSymbolicLink(atPath: path, withDestinationPath: destination)
        lock.withLock { self.prepared?.links.append(PlannedLink(name: (path as NSString).lastPathComponent, destination: destination)) }
    }

    public func folderIdentity(atPath path: String) -> FolderIdentity? { base.folderIdentity(atPath: path) }

    public func trashFolder(atPath path: String) throws { try base.trashFolder(atPath: path) }

    private func identityNow(of prepared: Prepared) -> FolderIdentity? {
        prepared.follows ? creation.environment.folders.folderIdentity(following: prepared.path) : base.folderIdentity(atPath: prepared.path)
    }

    /// Before anything of `plan` is made: a login left at its path
    /// (`AccountCreation.leftoverLogin`) is signed out through
    /// `claude auth logout` and counted the way a removal counts it
    /// (`CLISignOut`). `clearing` is told just before the CLI runs.
    ///
    /// The CLI remakes the missing folder. Signed out, that folder is the
    /// flow's, made by it: the usual rule moves it to the Trash if the flow
    /// ends without a login. Not signed out, it goes to the Trash at once when
    /// no login file is anywhere in it; the Keychain is not asked, since the
    /// item it may name was there before the flow.
    public func clearLeftoverLogin(before plan: AccountCreationPlan, clearing: @Sendable () async -> Void = {}) async -> LeftoverLogin {
        guard await creation.leftoverLogin(plan) else { return .none }
        await clearing()
        let path = plan.folder
        let log = creation.environment.log
        switch await CLISignOut(environment: creation.environment).run(.claude, home: path) {
        case .signedOut:
            if let folder = MadeFolder.open(path, holding: true, in: creation.environment.folders) {
                lock.withLock {
                    signedOut = folder
                    made = folder
                }
            }
            return .cleared
        case .failed(let failure):
            // No CLI login starts in this flow after a sign-out that did not count.
            lock.withLock { ending = true }
            guard let folder = MadeFolder.open(path, holding: true, in: creation.environment.folders) else { return .notCleared(failure, trashed: false) }
            let trashed = FolderLogins.shared.whileHeld { held -> Bool in
                guard folder.isAtItsPath(), !held.contains(where: { $0.lowercased() == path.lowercased() }) else { return false }
                guard case .looked = folder.lookInside() else {
                    log.log("add account: \(path) kept after the sign-out failed, a login file may be there")
                    return false
                }
                do {
                    try base.trashFolder(atPath: path)
                    return true
                } catch {
                    log.log("add account: \(path) kept after the sign-out failed: \(error)")
                    return false
                }
            }
            return .notCleared(failure, trashed: trashed)
        }
    }

    /// A CLI run of the flow is about to start. A switch takes its run before
    /// the running one is let go, so that one's end is not taken as the flow's.
    /// Nil once the flow has ended, with a login or without: no CLI may start
    /// in a folder on its way out, nor after the login.
    public func beginRun() -> Run? {
        lock.withLock {
            guard !ending, !loggedIn else { return nil }
            latest += 1
            running += 1
            if latest == 1, let prepared { NewAccountFlows.shared.add(self, path: prepared.path) }
            return Run(number: latest)
        }
    }

    /// Runs `run`'s CLI in the prepared folder, then ends the run.
    public func run(_ run: Run, provider: Provider, method: LoginMethod, cli: CLILogin,
                    accounts: @escaping @Sendable () async -> [AccountSnapshot], conversation: LoginConversation?) async -> Step {
        guard let home = lock.withLock({ prepared?.path }) else {
            return await runEnded(run, CLILogin.Ended(outcome: .failed(AddAccountSheet.folderUnknown)), provider: provider, accounts: accounts)
        }
        let ended = await cli.run(provider, home: home, method: method, accounts: accounts, conversation: conversation,
                                  mayStart: { self.refusalToStart(run) })
        return await runEnded(run, ended, provider: provider, accounts: accounts)
    }

    /// The last look before `run`'s CLI: the flow still takes runs, `run` is
    /// its latest, the folder prepared for it is still at its path, and every
    /// link this try made there still points where it was made to.
    func refusalToStart(_ run: Run) -> String? {
        let files = creation.environment.files
        return lock.withLock {
            guard !ending, !loggedIn, run.number == latest, let prepared, identityNow(of: prepared) == prepared.identity,
                  prepared.links.allSatisfy({ files.symbolicLinkDestination(atPath: prepared.path + "/" + $0.name) == $0.destination })
            else { return AddAccountSheet.planChanged }
            return nil
        }
    }

    /// `run` ended as `ended` says. The first login of any run is told once
    /// and keeps the folder. The latest run ending without one ends the flow,
    /// and the last run to end then moves the folder to the Trash unless
    /// something may use it. `accounts` gives the Accounts listed at that look.
    func runEnded(_ run: Run, _ ended: CLILogin.Ended, provider: Provider,
                  accounts: @Sendable () async -> [AccountSnapshot]) async -> Step {
        var outcome = ended.outcome
        // A switch cancels the run it replaces, which may have logged in just
        // before: that counts only for a CLI that exited 0, with a login in the
        // folder by then. A run cancelled before or while its CLI ran does not.
        let replaced = lock.withLock { run.number != latest ? prepared?.path : nil }
        if outcome != .loggedIn, let replaced,
           await ended.loggedInBeforeItsSwitch(provider, home: replaced, environment: creation.environment) {
            outcome = .loggedIn
        }
        let step: Step = lock.withLock {
            running -= 1
            if !ended.groupEnded { groupsEnded = false }
            if outcome == .loggedIn {
                loggedIn = true
            } else if run.number == latest {
                ending = true
                lastOutcome = outcome
            }
            if loggedIn {
                guard !told else { return .continues }
                told = true
                return .loggedIn
            }
            guard ending, running == 0, !told else { return .continues }
            told = true
            return .ended(lastOutcome, trashed: false)
        }
        switch step {
        case .continues:
            return step
        case .loggedIn:
            NewAccountFlows.shared.remove(self)
            return step
        case .ended(let last, _):
            let trashed = await trashIfUnused(accounts: accounts)
            NewAccountFlows.shared.remove(self)
            return .ended(last, trashed: trashed)
        }
    }

    /// The flow left without running a CLI (the name screen after a try that
    /// made its folder but not all its links): `folder` is judged as at a
    /// flow's end. True when it went to the Trash.
    public static func endWithoutLogin(_ folder: MadeFolder, creation: AccountCreation, maker: any AccountFolderMaker,
                                       accounts: @Sendable () async -> [AccountSnapshot]) async -> Bool {
        let flow = NewAccountFolder(creation: creation, maker: maker)
        flow.takeOn(folder)
        NewAccountFlows.shared.add(flow, path: folder.path)
        defer { NewAccountFlows.shared.remove(flow) }
        return await flow.trashIfUnused(accounts: accounts)
    }

    /// Whether a flow still runs or judges `path`: a press of it waits then.
    public static func isEarlierFlowOpen(at path: String) -> Bool {
        NewAccountFlows.shared.isOpen(path)
    }

    /// Waits, up to `earlierFlowWait` seconds, until no other flow still runs
    /// or judges `path`: the X of the try before may be moving it away.
    public static func waitForEarlierFlows(at path: String) async {
        // Uptime, so a wall clock set back does not stretch the wait.
        let deadline = SuspendingClock.now.advanced(by: .seconds(earlierFlowWait))
        while NewAccountFlows.shared.isOpen(path), SuspendingClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Moved, whole, to the Trash only when all hold: every CLI group of the
    /// flow is known to be gone, the path is still the folder this flow made,
    /// no login file is anywhere in it, no Claude Keychain item answers to any
    /// name it is known by, and no Account listed by the move, nor a held
    /// login, uses it, a folder inside it, or cannot be told apart from it.
    /// What cannot be told keeps it; nothing is ever deleted.
    func trashIfUnused(accounts: @Sendable () async -> [AccountSnapshot]) async -> Bool {
        let (made, groupsEnded) = lock.withLock { (made, groupsEnded) }
        guard let made else { return false }
        let environment = creation.environment
        let log = environment.log
        let path = made.path
        func kept(_ reason: String) -> Bool {
            log.log("add account: \(path) kept, \(reason)")
            return false
        }
        guard groupsEnded else { return kept("a CLI's group may still run") }
        let credentials = ClaudeCredentialStore(environment: environment)
        var settled: [String]?
        for _ in 0..<Self.listTries {
            // A folder gone or replaced is not asked about, before
            // the list and again before the Keychain.
            guard made.isAtItsPath() else { return kept("it is not the folder this login made") }
            guard case .looked = made.lookInside() else { return kept("a login file may be there or something inside could not be looked at") }
            let listed = await accounts().map(\.home)
            guard made.isAtItsPath() else { return kept("it is not the folder this login made") }
            let held = FolderLogins.shared.whileHeld { $0 }
            guard let names = keychainNames(of: made, among: listed + held) else { return kept("its other names could not be told") }
            switch await AccountCreation.keychainMayHoldLogin(names: names, store: credentials, stillThere: { made.isAtItsPath() }) {
            case .gone: return kept("it is not the folder this login made")
            case .mayHold: return kept("the Keychain may hold its login")
            case .none: break
            }
            // The list may have changed while the Keychain answered: an Account
            // listed meanwhile is judged in a new round, by its names too.
            let again = await accounts().map(\.home)
            if again.sorted() == listed.sorted() {
                settled = again
                break
            }
        }
        guard let listed = settled else { return kept("the listed Accounts kept changing") }
        // No login takes a folder while this runs, so none starts in it between
        // the last look and the move.
        return FolderLogins.shared.whileHeld { held in
            guard made.isAtItsPath() else { return kept("it is not the folder this login made") }
            guard case .looked(let folders) = made.lookInside() else { return kept("a login file may be there or something inside could not be looked at") }
            guard !(listed + held).contains(where: { mayUse($0, made, folders: folders) }) else { return kept("an Account or a login may use it") }
            do {
                try base.trashFolder(atPath: path)
                return true
            } catch {
                return kept("could not move it to the Trash: \(error)")
            }
        }
    }

    /// Whether `home` is, or is inside, the folder or a folder in it, or
    /// cannot be told apart from it.
    private func mayUse(_ home: String, _ made: MadeFolder, folders: Set<FolderIdentity>) -> Bool {
        let inspector = creation.environment.folders
        switch inspector.look(following: home) {
        case .found(let identity, _):
            if folders.contains(identity) { return true }
        case .missing:
            // Not there by that name and no dangling link: only its spelling below says.
            guard !inspector.entryExists(atPath: home) else { return true }
        case .unknown:
            return true
        }
        let files = creation.environment.files
        let mine = [made.path, made.currentPath, files.resolvingSymlinks(inPath: made.path)].compactMap { $0?.lowercased() }
        let theirs = [home, files.resolvingSymlinks(inPath: home)].map { $0.lowercased() }
        return theirs.contains { name in mine.contains { name == $0 || name.hasPrefix($0 + "/") } }
    }

    /// Every name the folder answers to that Claude's Keychain item may be
    /// under: its path, its real path, and any listed or held home or link in
    /// the home that is this same folder. Nil when the home cannot be listed,
    /// or one of those names cannot be told to be this folder or another.
    private func keychainNames(of made: MadeFolder, among homes: [String]) -> [String]? {
        let environment = creation.environment
        var names = [made.path, environment.files.resolvingSymlinks(inPath: made.path)]
        if let current = made.currentPath { names.append(current) }
        let folders = environment.folders
        for home in homes {
            switch made.identity.match(home, in: folders) {
            case .same: names.append(home)
            case .other: continue
            case .unknown: return nil
            }
        }
        guard let links = folders.links(in: environment.homeDirectory) else { return nil }
        for path in links {
            switch made.identity.match(path, in: folders) {
            case .same: names.append(path)
            case .other: continue
            case .unknown: return nil
            }
        }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }
}

public enum ExistingFolderCheck: Equatable, Sendable {
    case accepted(Provider)
    case refused(String)

    public static var noLogin: String { localized("로그인 정보가 없는 폴더예요", en: "This folder has no login") }
    public static var alreadyListed: String { localized("이미 목록에 있는 폴더예요", en: "This folder is already in the list") }
}

extension AccountCreation {
    /// "Add Existing Folder…": the Provider told by the login the folder holds
    /// (`auth.json` → Codex, a Claude login → Claude). A folder that is already
    /// an Account, or already on the added list, under any name (same realpath)
    /// is refused.
    public func checkExistingFolder(_ path: String, accounts: [AccountSnapshot], settings: AppSettings) async -> ExistingFolderCheck {
        let files = environment.files
        let real = files.resolvingSymlinks(inPath: path)
        let known = accounts.map(\.home) + settings.addedFolders
        if known.contains(where: { files.resolvingSymlinks(inPath: $0) == real }) {
            return .refused(ExistingFolderCheck.alreadyListed)
        }
        guard files.isDirectory(atPath: path), let provider = await AccountLogins.provider(of: path, environment: environment) else {
            return .refused(ExistingFolderCheck.noLogin)
        }
        return .accepted(provider)
    }
}

/// Whether a folder holds a login: Codex's `auth.json` tokens, or a Claude
/// credential in the Keychain or `.credentials.json`. Two answers for a
/// Keychain that could not be read: it may hold one, but none is confirmed.
enum AccountLogins {
    /// A login may be there: a Claude Keychain that could not be read counts.
    static func mayHoldLogin(_ provider: Provider, home: String, environment: Environment) async -> Bool {
        switch provider {
        case .codex: CodexAuth.read(home: home, files: environment.files) != nil
        case .claude: await ClaudeCredentialStore(environment: environment).lookup(home: home) != .absent
        }
    }

    /// A login was read, with a token in it: what a CLI that exited 0 must
    /// leave to count as logged in. A Claude Keychain that could not be read
    /// confirms nothing, and neither does a credential object with no access
    /// token (an empty `claudeAiOauth` or `tokens`), which reading the
    /// Account takes as a login that ran out. Claude counts a token in either
    /// store, whichever one reading usage would pick.
    static func confirmsLogin(_ provider: Provider, home: String, environment: Environment) async -> Bool {
        switch provider {
        case .codex:
            guard let auth = CodexAuth.read(home: home, files: environment.files) else { return false }
            return !auth.accessToken.isEmpty
        case .claude:
            return await ClaudeCredentialStore(environment: environment).holdsToken(home: home)
        }
    }

    /// Codex first: its `auth.json` says so outright, while a Claude lookup
    /// asks the Keychain.
    static func provider(of home: String, environment: Environment) async -> Provider? {
        if await mayHoldLogin(.codex, home: home, environment: environment) { return .codex }
        if await mayHoldLogin(.claude, home: home, environment: environment) { return .claude }
        return nil
    }
}

/// "Clearing the previous login…" on the name screen belongs
/// to the press that started that sign-out. The name screen keeps one press at
/// a time: a press it let go (the screen left, a new form, "Sign In Again", an
/// edit, another press) changes no sheet when its sign-out starts or ends, so
/// a later screen never shows it with its name field and "Continue" off.
public struct LeftoverClearingScreen: Sendable {
    private var press: UUID?
    /// What the press's sheet showed before its sign-out started.
    private var before: AddAccountSheet.Phase?

    public init() {}

    /// A press of "Continue" on the form shown now. Any earlier press is let go.
    public mutating func begin() -> UUID {
        let id = UUID()
        press = id
        before = nil
        return id
    }

    /// The press in hand is let go: its task stops and its form may be gone.
    public mutating func letGo() {
        press = nil
        before = nil
    }

    /// The sign-out of `press` started. `form` is the name screen's form now.
    public mutating func started(_ press: UUID, on form: inout NewAccountForm) {
        guard press == self.press, form.sheet.phase != .clearingLeftoverLogin else { return }
        before = form.sheet.phase
        form.setPhase(.clearingLeftoverLogin)
    }

    /// The sign-out of `press` ended, whichever way: the sheet shows again what
    /// it showed before, unless something else took its phase meanwhile.
    public mutating func ended(_ press: UUID, on form: inout NewAccountForm) {
        guard press == self.press, let shown = before else { return }
        before = nil
        if form.sheet.phase == .clearingLeftoverLogin { form.setPhase(shown) }
    }
}
