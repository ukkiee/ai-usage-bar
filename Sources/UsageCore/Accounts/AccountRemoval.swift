import Foundation

/// Moves a folder to the Trash, where the user can put it back. The app passes
/// `FileManager.trashItem`; tests pass a stand-in.
public protocol FolderTrash: Sendable {
    func trashItem(atPath path: String) throws
}

/// The user's own Trash.
public struct SystemFolderTrash: FolderTrash {
    public init() {}

    public func trashItem(atPath path: String) throws {
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
    }
}

/// What the "계정 제거" confirmation shows (spec 4.15). Cancel is the
/// default button and the checkbox starts off.
public struct RemovalConfirmation: Equatable, Sendable {
    public static let trashTitle = "폴더도 휴지통으로 옮기기"
    public static let cancelTitle = "취소"
    /// The Account screen's button that brings the confirmation up.
    public static let openTitle = "계정 제거"
    public static let removeTitle = "제거"
    public static let keychainNoteText = "Claude 로그인 정보는 키체인에 남아요."
    public static let linkedNote = "링크된 폴더라 휴지통으로 옮기지 않아요."
    public static let outsideHomeNote = "홈 폴더 밖이라 휴지통으로 옮기지 않아요."
    public static let protectedNote = "이 폴더는 휴지통으로 옮기지 않아요."
    public static let trashFailed = "휴지통으로 옮기지 못했어요"
    public static let saveFailed = "설정을 저장하지 못했어요"
    public static let notRemovable = "기본 계정은 제거할 수 없어요"
    public static let loggingIn = "로그인 중인 계정은 제거할 수 없어요"

    /// The screen button's name, by the Account's spoken name.
    public static func openName(_ spokenName: String) -> String { spokenName + " " + openTitle }
    /// The confirmation's "제거" button's name, by the Account's spoken name.
    public static func removeName(_ spokenName: String) -> String { spokenName + " " + removeTitle }

    public var accountID: String
    /// "<이름> 계정 제거".
    public var title: String
    /// For a Claude Account: the app never writes or deletes a credential (ADR 0001).
    public var keychainNote: String?
    /// Why the checkbox stays off and locked; nil when it may be ticked.
    public var trashLock: String?

    public init(accountID: String, title: String, keychainNote: String?, trashLock: String?) {
        self.accountID = accountID
        self.title = title
        self.keychainNote = keychainNote
        self.trashLock = trashLock
    }
}

public enum RemovalResult: Equatable, Sendable {
    case removed
    /// Nothing changed: the folder and the settings are as they were.
    case failed(String)
}

/// "계정 제거": the app forgets an Account, and with the box ticked moves its
/// folder to the Trash first. The login stays wherever it is: no Keychain item
/// or login file is written or deleted (ADR 0001).
public struct AccountRemoval: Sendable {
    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    private var files: any FileSystem { environment.files }

    /// Asked by the Account screen's button and again by `remove`: never a
    /// Default Account under any name, nor an Account whose folder holds a
    /// folder a login works in, by real path, the folder itself or one inside
    /// it. That is `loginFolder`, the folder of the login the screens run
    /// (`loginFolder(running:newAccountFolder:accounts:)`), or any folder a CLI
    /// login has not left yet under whatever name it took, an X'd one too.
    public func mayRemove(_ account: AccountSnapshot, loginFolder: String?) -> Bool {
        guard offersRemoval(account) else { return false }
        return !FolderLogins.shared.whileHeld { isLoggingIn(account.home, loginFolder: loginFolder, held: $0) }
    }

    /// Whether the Account screen has a "계정 제거" button at all: not for a
    /// Default Account under any name. One logging in has it, turned off.
    public func offersRemoval(_ account: AccountSnapshot) -> Bool {
        !account.isDefault && !isDefaultHome(account.home)
    }

    /// The folder the login now running works in: a new Account's planned
    /// folder, or the folder of the Account logging in again.
    public static func loginFolder(running: PanelLogin?, newAccountFolder: String?, accounts: [AccountSnapshot]) -> String? {
        switch running {
        case .newAccount: newAccountFolder
        case .relogin(let id): accounts.first { $0.id == id }?.home ?? id
        case nil: nil
        }
    }

    /// Moving or forgetting `home` would take one of these folders with it:
    /// matched by name and by real path, since a login may run under an alias.
    private func isLoggingIn(_ home: String, loginFolder: String?, held: [String]) -> Bool {
        let real = files.resolvingSymlinks(inPath: home)
        return (held + [loginFolder].compactMap { $0 }).contains { folder in
            Self.isSameOrInside(folder, home) || Self.isSameOrInside(files.resolvingSymlinks(inPath: folder), real)
        }
    }

    static func isSameOrInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    public func confirmation(for account: AccountSnapshot) -> RemovalConfirmation {
        RemovalConfirmation(
            accountID: account.id,
            title: account.name + " " + RemovalConfirmation.openTitle,
            keychainNote: account.provider == .claude ? RemovalConfirmation.keychainNoteText : nil,
            trashLock: trashRefusal(account)
        )
    }

    /// Why the folder may not go to the Trash, or nil. Never: a link (the Trash
    /// would take the link, not the login), a Default Account's folder or one
    /// holding it or the app's state, the home itself, a folder outside the home,
    /// or a path spelled with `.`, `..` or a trailing `/` (those can follow a link).
    public func trashRefusal(_ account: AccountSnapshot) -> String? {
        let path = account.home
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard path.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return RemovalConfirmation.protectedNote
        }
        if account.isDefault || isDefaultHome(path) { return RemovalConfirmation.protectedNote }
        if files.symbolicLinkDestination(atPath: path) != nil { return RemovalConfirmation.linkedNote }
        let real = files.resolvingSymlinks(inPath: path)
        let home = files.resolvingSymlinks(inPath: environment.homeDirectory)
        if real == home { return RemovalConfirmation.protectedNote }
        guard real.hasPrefix(home + "/") else { return RemovalConfirmation.outsideHomeNote }
        let kept = [environment.homeDirectory + "/.claude", environment.homeDirectory + "/.codex", environment.stateDirectory]
        for other in kept.map(files.resolvingSymlinks(inPath:)) where other == real || other.hasPrefix(real + "/") {
            return RemovalConfirmation.protectedNote
        }
        return nil
    }

    /// `~/.claude` or `~/.codex` under any name.
    func isDefaultHome(_ path: String) -> Bool {
        let real = files.resolvingSymlinks(inPath: path)
        return [".claude", ".codex"].contains { files.resolvingSymlinks(inPath: environment.homeDirectory + "/" + $0) == real }
    }

    /// Forgets the Account: off the added list, its name, badge, hiding and place
    /// in the order gone. A folder that stays and that discovery would find in the
    /// home again is remembered by real path in `removedFolders`. With `trash`,
    /// the folder goes to the Trash first; when it cannot, nothing changes.
    public func remove(_ account: AccountSnapshot, trash: Bool, trasher: any FolderTrash, loginFolder: String? = nil) -> RemovalResult {
        guard !account.isDefault, !isDefaultHome(account.home) else { return .failed(RemovalConfirmation.notRemovable) }
        guard mayRemove(account, loginFolder: loginFolder) else { return .failed(RemovalConfirmation.loggingIn) }
        // Before the Trash: a path that is gone resolves to itself.
        let real = files.resolvingSymlinks(inPath: account.home)
        // A home that cannot be listed now may still hold it: remembered then,
        // so it cannot come back once the home lists again.
        let foundInHome = isFoundInHome(real) ?? true
        if trash {
            // Asked again here: the folder may have become a link, or something
            // other than a folder, since the confirmation was drawn.
            let refusal = trashRefusal(account) ?? (files.isDirectory(atPath: account.home) ? nil : RemovalConfirmation.protectedNote)
            if let refusal {
                environment.log.log("removal: \(account.home) not moved to the Trash: \(refusal)")
                return .failed(RemovalConfirmation.trashFailed)
            }
            // Asked again with the move, while no login may take a folder: one
            // that started since the first look stops it.
            let failure: RemovalResult? = FolderLogins.shared.whileHeld { held in
                if isLoggingIn(account.home, loginFolder: loginFolder, held: held) { return .failed(RemovalConfirmation.loggingIn) }
                do {
                    try trasher.trashItem(atPath: account.home)
                } catch {
                    environment.log.log("removal: could not move \(account.home) to the Trash: \(error)")
                    return .failed(RemovalConfirmation.trashFailed)
                }
                return nil
            }
            if let failure { return failure }
        }
        do {
            try SettingsStore(environment: environment).update { settings in
                settings.addedFolders.removeAll { $0 == account.id || files.resolvingSymlinks(inPath: $0) == real }
                if !trash, foundInHome, !settings.removedFolders.contains(real) { settings.removedFolders.append(real) }
                settings.order.removeAll { $0 == account.id }
                settings.accounts[account.id] = nil
            }
        } catch {
            environment.log.log("removal: could not save the settings: \(error)")
            return .failed(RemovalConfirmation.saveFailed)
        }
        return .removed
    }

    /// A folder picked with "기존 폴더 추가…" and accepted as `provider`: off
    /// `removedFolders`, and on the added list unless discovery finds it in
    /// the home by itself, under a name of that same service. A `.claude-x`
    /// folder holding a Codex login is found only on the added list.
    public func bringBack(_ path: String, as provider: Provider, in settings: inout AppSettings) {
        let real = files.resolvingSymlinks(inPath: path)
        let wasRemoved = settings.removedFolders.contains(real)
        settings.removedFolders.removeAll { $0 == real }
        if wasRemoved, isFoundInHome(real, as: provider) == true { return }
        settings.addFolder(path)
    }

    /// After a login in `home`: one that worked takes the folder off
    /// `removedFolders`, so the next discovery finds its Account even when an
    /// Account of that folder was taken off before. A failed or cancelled login
    /// changes nothing. Returns whether the settings changed.
    @discardableResult
    public func afterLogin(_ outcome: CLILoginOutcome, home: String) throws -> Bool {
        guard outcome == .loggedIn else { return false }
        let real = files.resolvingSymlinks(inPath: home)
        let store = SettingsStore(environment: environment)
        guard store.load().removedFolders.contains(real) else { return false }
        // Off the list for this run even when the write fails (`returnFolder`).
        try store.returnFolder(real)
        return true
    }

    /// Whether a folder of the home's own naming (`.claude-<name>`, `.codex-<name>`),
    /// of `provider` when given, is this real folder; nil when the home cannot
    /// be listed.
    private func isFoundInHome(_ real: String, as provider: Provider? = nil) -> Bool? {
        guard let entries = try? files.contentsOfDirectory(atPath: environment.homeDirectory) else { return nil }
        return entries.contains { entry in
            guard let (service, isDefault) = AccountDiscovery.match(entry), !isDefault, provider == nil || provider == service else { return false }
            return files.resolvingSymlinks(inPath: environment.homeDirectory + "/" + entry) == real
        }
    }
}
