import Foundation

/// Makes a new Account's folder and its shared links, and moves a folder the
/// flow made, whole, to the Trash once the flow ended without a login
/// (`NewAccountFolder`). It overwrites and deletes nothing, and this is the
/// only way the new-account flow writes under the user's home (spec 4.10).
public protocol AccountFolderMaker: Sendable {
    func createDirectory(atPath path: String) throws
    func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws
    /// The plan uses the folder at `path` as it is: its links go into it.
    func useExistingFolder(atPath path: String) throws
    /// The folder at `path` itself, never followed through a link; nil for a
    /// link, anything not a folder, or nothing there.
    func folderIdentity(atPath path: String) -> FolderIdentity?
    /// Moves the folder at `path`, whole, to the Trash, where the user can put
    /// it back. A maker with no Trash throws, and the folder stays.
    func trashFolder(atPath path: String) throws
}

/// A folder as the file system knows it: the same path made again, or a link
/// put in its place, is another.
public struct FolderIdentity: Hashable, Sendable {
    let device: Int64
    let inode: UInt64

    init(device: Int64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    init(_ info: stat) {
        self.init(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }

    /// The folder `path` leads to, through a link at the name too; nil for
    /// anything not a folder, or nothing there.
    static func following(_ path: String) -> FolderIdentity? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FolderIdentity(info)
    }

    enum Match {
        case same
        case other
        /// The name could not be looked up: it may be this folder.
        case unknown
    }

    /// Whether `path`, followed, is this folder. Nothing there by that name,
    /// or a link to nowhere, is another: this folder is still at its own path.
    func match(_ path: String) -> Match {
        var info = stat()
        if stat(path, &info) == 0 { return FolderIdentity(info) == self ? .same : .other }
        return errno == ENOENT || errno == ENOTDIR ? .other : .unknown
    }
}

/// The folder just made, or the one at a path used as it was, could not be
/// told by its identity: nothing more is made in it, and it is not the flow's.
public struct UnconfirmedFolder: Error, Equatable {}

/// A maker with no Trash: a folder it is asked to move stays.
struct NoTrash: Error {}

extension AccountFolderMaker {
    public func useExistingFolder(atPath path: String) throws {}

    public func folderIdentity(atPath path: String) -> FolderIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FolderIdentity(info)
    }

    public func trashFolder(atPath path: String) throws {
        throw NoTrash()
    }
}

public struct LocalAccountFolderMaker: AccountFolderMaker {
    /// Nil: a folder to move to the Trash stays where it is.
    private let trash: (any FolderTrash)?

    public init(trash: (any FolderTrash)? = nil) {
        self.trash = trash
    }

    public func trashFolder(atPath path: String) throws {
        guard let trash else { throw NoTrash() }
        try trash.trashItem(atPath: path)
    }

    public func createDirectory(atPath path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    public func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }
}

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

/// The new-account sheet as drawn (spec 4.10, settings-add.png).
public struct AddAccountSheet: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case editing
        /// The CLI is running: "브라우저에서 로그인을 마쳐 주세요" and 취소.
        case running
        /// A login left under the folder's name is being signed out before
        /// anything is made (spec 4.8): "이전 로그인을 정리하는 중…", "계속" off.
        case clearingLeftoverLogin
        case failed(String)
    }

    public static let title = "새 계정 로그인"
    public static let providerTitle = "서비스"
    public static let nameTitle = "이름"
    public static let logInTitle = "브라우저로 로그인"
    public static let cancelTitle = "취소"
    public static let waitingText = "브라우저에서 로그인을 마쳐 주세요"
    public static let nameRule = "이름은 영문·숫자·-·_만 쓸 수 있어요"
    public static let alreadyLoggedIn = "이미 로그인된 폴더예요"
    public static let notAFolder = "같은 이름의 파일이 있어요"
    public static let folderFailed = "폴더를 만들지 못했어요"
    public static let folderUnknown = "폴더를 확인하지 못했어요"
    public static let planChanged = "폴더 상태가 바뀌었어요. 확인하고 다시 눌러 주세요"
    /// Under the name while a press waits for the try before to end.
    public static let earlierFlowText = "이전 시도를 정리하는 중…"
    /// Under the name while a login left at the path is signed out (spec 4.8).
    public static let clearingLeftoverText = "이전 로그인을 정리하는 중…"
    /// The sign-out of a left login did not count: no CLI login starts.
    public static let leftoverNotCleared = "이전 로그인을 지우지 못했어요"

    public static func commandMissing(_ provider: Provider) -> String { provider.rawValue + " 명령을 찾지 못했어요" }

    /// A failed try's reason that the problem repeats is shown once, as the problem.
    mutating func showingRepeatedFailureOnce() {
        if case .failed(let reason) = phase, reason == problem { phase = .editing }
    }

    /// "새 계정 로그인", or "<name> 다시 로그인" for an Account logged in again.
    public var title: String = Self.title
    /// No service picker and no name field: the folder is the Account's.
    public var isRelogin = false
    public var provider: Provider
    public var name: String
    /// "폴더: ~/.claude-work".
    public var folderText: String
    public var hint: String
    /// The warning under the name: why the button is off, or that the press
    /// found the folder changed and made nothing. Nil for a blank name.
    public var problem: String?
    public var canLogIn: Bool
    public var phase: Phase
    /// Nil when the name or the folder is refused.
    public var plan: AccountCreationPlan?
    /// A press waits for the try before of the same folder: "계속" is off.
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
    /// "다시 로그인" of an Account: the same CLI login into its own folder.
    public static func relogin(_ account: AccountSnapshot, homeDirectory: String, commandFound: Bool, phase: Phase = .running) -> AddAccountSheet {
        let folder = account.home.hasPrefix(homeDirectory + "/") ? "~" + account.home.dropFirst(homeDirectory.count) : account.home
        var sheet = AddAccountSheet(
            provider: account.provider, name: account.name, folderText: "폴더: " + folder, hint: "",
            problem: commandFound ? nil : commandMissing(account.provider), canLogIn: commandFound, phase: commandFound ? phase : .editing
        )
        sheet.title = account.name + " " + PanelWarning.reloginTitle
        sheet.isRelogin = true
        return sheet
    }
}

/// "새 계정 로그인": checks the name, plans the folder and its links, makes them.
/// The login itself is `CLILogin`; the app writes no login (ADR 0001).
public struct AccountCreation: Sendable {
    /// Taken from `.claude-sub` and `.codex-work` as measured (spec 12): the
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
        var hint = "설정·스킬·플러그인은 " + (sharer.map { $0 + "처럼 " } ?? "") + "기본 계정과 공유해요."
        if provider == .claude { hint += " 사용자 MCP는 따로 등록해야 해요." }
        return AddAccountSheet(
            provider: provider, name: name, folderText: "폴더: ~/." + provider.rawValue + "-" + name, hint: hint,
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
        let identity = FolderIdentity.following(folder)
        return await Self.keychainMayHoldLogin(names: keychainNames(existing: folder), store: ClaudeCredentialStore(environment: environment)) {
            files.presence(atPath: folder) != .absent && files.resolvingSymlinks(inPath: folder) == real
                && (identity == nil || FolderIdentity.following(folder) == identity)
        }
    }

    /// The names a Claude Keychain item of an existing folder may be under:
    /// the name typed, its real path as Foundation spells it, and its physical
    /// path as `realpath(3)` spells it. The item's name is hashed from the
    /// exact spelling the CLI was given, and the two real-path spellings differ
    /// under /tmp and /var (Foundation drops the /private that `realpath` keeps).
    func keychainNames(existing folder: String) -> [String] {
        var names = [folder, environment.files.resolvingSymlinks(inPath: folder)]
        if let physical = Self.physicalPath(folder) { names.append(physical) }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// `realpath(3)`; nil when the path cannot be resolved.
    static func physicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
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
    /// folder (spec 4.8): nothing is at the path, and Claude's Keychain has,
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
    private let name: String
    /// The folder it was made in, and the folder itself.
    private let parent: Int32
    private let descriptor: Int32

    enum Look {
        /// Nothing inside keeps it; every folder in it (itself included).
        case looked(folders: Set<FolderIdentity>)
        case kept(String)
    }

    private struct Keep: Error {
        let reason: String
    }

    private init(path: String, identity: FolderIdentity, parent: Int32, descriptor: Int32) {
        self.path = path
        name = (path as NSString).lastPathComponent
        self.identity = identity
        self.parent = parent
        self.descriptor = descriptor
    }

    deinit {
        Darwin.close(descriptor)
        Darwin.close(parent)
    }

    public static func == (lhs: MadeFolder, rhs: MadeFolder) -> Bool { lhs === rhs }

    /// What is at `path` right after it was made, or nil when that is a link,
    /// not a folder, or a folder that already holds something. `holding`: a
    /// folder made by someone else for the flow (`claude auth logout` remakes
    /// one with `.claude.json` and `backups`) may hold things.
    static func open(_ path: String, holding: Bool = false) -> MadeFolder? {
        let parent = Darwin.open((path as NSString).deletingLastPathComponent, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { return nil }
        let descriptor = openat(parent, (path as NSString).lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            Darwin.close(parent)
            return nil
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, let names = names(in: descriptor), holding || names.isEmpty else {
            Darwin.close(descriptor)
            Darwin.close(parent)
            return nil
        }
        return MadeFolder(path: path, identity: FolderIdentity(info), parent: parent, descriptor: descriptor)
    }

    /// The path still names this very folder, not one made again or a link.
    func isAtItsPath() -> Bool {
        var info = stat()
        return fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFDIR && FolderIdentity(info) == identity
    }

    /// Where the open folder is now, as the file system names it.
    var currentPath: String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = buffer.withUnsafeMutableBytes { fcntl(descriptor, F_GETPATH, $0.baseAddress!) }
        return result == 0 ? String(cString: buffer) : nil
    }

    /// Looks at everything inside, at any depth, without following a link. A
    /// login file anywhere, under any case of its name, or anything that
    /// cannot be looked at, keeps it.
    func lookInside() -> Look {
        var folders: Set<FolderIdentity> = [identity]
        do {
            try Self.look(in: descriptor, device: identity.device, folders: &folders)
            return .looked(folders: folders)
        } catch {
            return .kept((error as? Keep)?.reason ?? "\(error)")
        }
    }

    private static func look(in folder: Int32, device: Int64, folders: inout Set<FolderIdentity>) throws {
        // Asked of the file system as well as read off the names: a volume that
        // ignores case opens a login file under any case of its name.
        for login in AccountCreation.loginFiles {
            var info = stat()
            if fstatat(folder, login, &info, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT { throw Keep(reason: "a login file may be there") }
        }
        guard let names = names(in: folder) else { throw Keep(reason: "could not list a folder inside") }
        for name in names {
            if AccountCreation.loginFiles.contains(name.lowercased()) { throw Keep(reason: "a login file may be there") }
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Keep(reason: "could not look at \(name)") }
            guard info.st_mode & S_IFMT == S_IFDIR else { continue }
            let identity = FolderIdentity(info)
            // Another volume mounted inside is not this folder's to move.
            guard identity.device == device else { throw Keep(reason: "another volume inside") }
            let inner = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard inner >= 0 else { throw Keep(reason: "could not open \(name)") }
            defer { Darwin.close(inner) }
            var opened = stat()
            guard fstat(inner, &opened) == 0, FolderIdentity(opened) == identity else { throw Keep(reason: "\(name) changed") }
            folders.insert(identity)
            try look(in: inner, device: device, folders: &folders)
        }
    }

    /// The names in an open folder; nil when it cannot be listed. Read through
    /// a fresh open of the folder, whose own position is left alone.
    private static func names(in folder: Int32) -> [String]? {
        let listing = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard listing >= 0 else { return nil }
        guard let directory = fdopendir(listing) else {
            Darwin.close(listing)
            return nil
        }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return errno == 0 ? names : nil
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
/// CLI runs end (spec 4.10 정리 규칙): a login is told once, and only for a run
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

    public init(creation: AccountCreation, maker: any AccountFolderMaker = LocalAccountFolderMaker()) {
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
        guard let opened = MadeFolder.open(path) else { throw UnconfirmedFolder() }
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
        guard let identity = FolderIdentity.following(path) else { throw UnconfirmedFolder() }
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
        prepared.follows ? FolderIdentity.following(prepared.path) : base.folderIdentity(atPath: prepared.path)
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
            if let folder = MadeFolder.open(path, holding: true) {
                lock.withLock {
                    signedOut = folder
                    made = folder
                }
            }
            return .cleared
        case .failed(let failure):
            // No CLI login starts in this flow after a sign-out that did not count.
            lock.withLock { ending = true }
            guard let folder = MadeFolder.open(path, holding: true) else { return .notCleared(failure, trashed: false) }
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
    public static func endWithoutLogin(_ folder: MadeFolder, creation: AccountCreation, maker: any AccountFolderMaker = LocalAccountFolderMaker(),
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
        let deadline = ProcessInfo.processInfo.systemUptime + earlierFlowWait
        while NewAccountFlows.shared.isOpen(path), ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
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
            // A folder gone or replaced is not asked about (spec 4.14), before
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
        var info = stat()
        if stat(home, &info) == 0 {
            if folders.contains(FolderIdentity(info)) { return true }
        } else {
            let failure = errno
            var link = stat()
            // Not there by that name and no dangling link: only its spelling below says.
            guard failure == ENOENT || failure == ENOTDIR, lstat(home, &link) != 0 else { return true }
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
        for home in homes {
            switch made.identity.match(home) {
            case .same: names.append(home)
            case .other: continue
            case .unknown: return nil
            }
        }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: environment.homeDirectory) else { return nil }
        for entry in entries {
            let path = environment.homeDirectory + "/" + entry
            var info = stat()
            guard lstat(path, &info) == 0 else {
                // Gone since the listing: no name of it is left.
                if errno == ENOENT { continue }
                return nil
            }
            guard info.st_mode & S_IFMT == S_IFLNK else { continue }
            switch made.identity.match(path) {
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

    public static let noLogin = "로그인 정보가 없는 폴더예요"
    public static let alreadyListed = "이미 목록에 있는 폴더예요"
}

extension AccountCreation {
    /// "기존 폴더 추가…": the Provider told by the login the folder holds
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

/// "이전 로그인을 정리하는 중…" on the name screen (app-login spec 4.8) belongs
/// to the press that started that sign-out. The name screen keeps one press at
/// a time: a press it let go (the screen left, a new form, "다시 로그인", an
/// edit, another press) changes no sheet when its sign-out starts or ends, so
/// a later screen never shows it with its name field and "계속" off.
public struct LeftoverClearingScreen: Sendable {
    private var press: UUID?
    /// What the press's sheet showed before its sign-out started.
    private var before: AddAccountSheet.Phase?

    public init() {}

    /// A press of "계속" on the form shown now. Any earlier press is let go.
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
