import Foundation

/// What the "Remove Account" confirmation shows.
/// Cancel is the default button; nothing is asked beyond the one confirmation.
public struct RemovalConfirmation: Equatable, Sendable {
    public static var cancelTitle: String { localized("취소", en: "Cancel") }
    /// The Account screen's button that brings the confirmation up.
    public static var openTitle: String { localized("계정 제거", en: "Remove Account") }
    public static var removeTitle: String { localized("제거", en: "Remove") }
    public static var signOutNote: String { localized("로그아웃되고, 폴더는 휴지통으로 옮겨요.", en: "Signs out and moves the folder to the Trash.") }
    public static var copyNote: String { localized("다른 계정과 같은 로그인 사본이라 로그아웃하지 않아요.", en: "Not signed out: it's a copy of another account's login.") }
    /// Instead of `copyNote` for a login another Mac holds too (Login Sync).
    public static var sharedNote: String { localized("다른 Mac과 함께 쓰는 로그인이라 로그아웃하지 않아요.", en: "Not signed out: another Mac uses this login too.") }
    /// After `copyNote` when the copy's folder goes to the Trash.
    public static var copyTrashNote: String { localized("폴더만 휴지통으로 옮겨요.", en: "Only the folder goes to the Trash.") }
    /// Before the `trashLock` reason when a folder that stays is signed out.
    public static var keptSignOutNote: String { localized("로그아웃돼요.", en: "Signs out.") }
    public static var signingOut: String { localized("로그아웃하는 중…", en: "Signing out…") }
    public static var signOutFailed: String { localized("로그아웃하지 못했어요", en: "Couldn't sign out") }
    /// The failed card's second button (`AccountRemoval.removeWithoutSignOut`).
    public static var removeWithoutSignOutTitle: String { localized("로그아웃 없이 제거", en: "Remove Without Signing Out") }
    public static var signedOutNotMoved: String { localized("로그아웃은 됐지만 휴지통으로 옮기지 못했어요", en: "Signed out, but couldn't move it to the Trash") }
    /// The one button of a card a removal ended on with the Account forgotten
    /// (`RemovalResult.holdsAccountScreen`); also its spoken name.
    public static var acknowledgeTitle: String { localized("확인", en: "OK") }
    public static var linkedNote: String { localized("링크된 폴더라 휴지통으로 옮기지 않아요.", en: "A linked folder isn't moved to the Trash.") }
    public static var outsideHomeNote: String { localized("홈 폴더 밖이라 휴지통으로 옮기지 않아요.", en: "A folder outside your home isn't moved to the Trash.") }
    public static var protectedNote: String { localized("이 폴더는 휴지통으로 옮기지 않아요.", en: "This folder isn't moved to the Trash.") }
    public static var trashFailed: String { localized("휴지통으로 옮기지 못했어요", en: "Couldn't move it to the Trash") }
    public static var saveFailed: String { localized("설정을 저장하지 못했어요", en: "Couldn't save settings") }
    public static var notRemovable: String { localized("기본 계정은 제거할 수 없어요", en: "The default account can't be removed") }
    public static var loggingIn: String { localized("로그인 중인 계정은 제거할 수 없어요", en: "An account that is signing in can't be removed") }

    /// The screen button's name, by the Account's spoken name.
    public static func openName(_ spokenName: String) -> String {
        switch AppLanguage.current {
        case .korean: spokenName + " " + openTitle
        case .english: "Remove " + spokenName
        }
    }
    /// The confirmation's `removeTitle` button's name, by the Account's spoken name.
    public static func removeName(_ spokenName: String) -> String {
        switch AppLanguage.current {
        case .korean: spokenName + " " + removeTitle
        case .english: "Remove " + spokenName
        }
    }
    /// `removeWithoutSignOutTitle`'s name, by the Account's spoken name.
    public static func removeWithoutSignOutName(_ spokenName: String) -> String {
        switch AppLanguage.current {
        case .korean: spokenName + " " + removeWithoutSignOutTitle
        case .english: "Remove " + spokenName + " without signing out"
        }
    }
    /// The card's title, by the Account's name.
    public static func title(_ name: String) -> String {
        switch AppLanguage.current {
        case .korean: name + " " + openTitle
        case .english: "Remove " + name
        }
    }

    public var accountID: String
    /// "Remove <name>".
    public var title: String
    /// What "Remove" does, in the one line the card shows,
    /// `trashLock` included.
    public var note: String
    /// Why the folder stays where it is; nil when it goes to the Trash.
    public var trashLock: String?
    /// Whether "Remove" signs the folder out first ("Signing out…" meanwhile):
    /// every Account but a copy, whether or not its folder may go to the Trash.
    public var signsOut: Bool

    /// `isCopy`: the Account holds another Account's login, or may, and a
    /// sign-out would end it for both (`codex logout` revokes
    /// the token on the server).
    /// `sharedWithOtherMacs`: why it is taken for one is that another Mac holds the login.
    public init(accountID: String, title: String, isCopy: Bool, trashLock: String?, sharedWithOtherMacs: Bool = false) {
        self.accountID = accountID
        self.title = title
        self.trashLock = trashLock
        signsOut = !isCopy
        let copyNote = sharedWithOtherMacs ? Self.sharedNote : Self.copyNote
        let first = isCopy ? copyNote : (trashLock == nil ? Self.signOutNote : Self.keptSignOutNote)
        let second = trashLock ?? (isCopy ? Self.copyTrashNote : nil)
        note = [first, second].compactMap { $0 }.joined(separator: " ")
    }
}

/// How a removal ended, for the caller to tell apart; `failureText` is the
/// card's line.
public enum RemovalResult: Equatable, Sendable {
    case removed
    /// Nothing changed: the folder, its login and the settings are as they were.
    /// The card offers "Remove Without Signing Out".
    case signOutFailed(SignOutFailure)
    /// Signed out and forgotten, but the folder stays where it was: with no
    /// login left, discovery passes it by without `removedFolders`.
    case signedOutNotMoved
    /// Not moved and nothing forgotten; not signed out either.
    case trashFailed
    /// The settings still hold the Account; its folder may be in the Trash.
    case saveFailed
    case notRemovable
    case loggingIn

    /// The settings no longer hold the Account: the app forgets it too.
    public var forgetsAccount: Bool { self == .removed || self == .signedOutNotMoved }

    /// Whether the card offers "Remove Without Signing Out": only once a sign-out failed.
    public var offersRemovalWithoutSignOut: Bool {
        if case .signOutFailed = self { return true }
        return false
    }

    /// One line whatever the sign-out failure was; the reason is in the log.
    public var failureText: String? {
        switch self {
        case .removed: nil
        case .signOutFailed: RemovalConfirmation.signOutFailed
        case .signedOutNotMoved: RemovalConfirmation.signedOutNotMoved
        case .trashFailed: RemovalConfirmation.trashFailed
        case .saveFailed: RemovalConfirmation.saveFailed
        case .notRemovable: RemovalConfirmation.notRemovable
        case .loggingIn: RemovalConfirmation.loggingIn
        }
    }
}

/// "Remove Account": the app signs the Account's folder out through its Provider
/// CLI, reads it back, moves the folder to the Trash and forgets the Account,
/// each step only once the one before it worked. The CLI
/// deletes the login; the app writes or deletes no credential itself (ADR
/// 0001, ADR 0004). A folder that may not go to the Trash is signed out and
/// forgotten where it is; a copy is never signed out.
public struct AccountRemoval: Sendable {
    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    private var files: any FileSystem { environment.files }

    /// How long a sign-out waits for a login renewal of the home already
    /// running: the latest either kind of renewal can end, plus two seconds.
    /// One still running then fails the sign-out, so
    /// nothing changes.
    static let renewalWait = max(DelegatedRefreshTiming().latestEnd, CodexTokenRefresh.latestEnd) + 2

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

    /// Whether the Account screen has a "Remove Account" button at all: not for a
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
            title: RemovalConfirmation.title(account.name),
            isCopy: treatsAsCopy(account),
            trashLock: trashRefusal(account),
            sharedWithOtherMacs: account.isSharedWithOtherMacs && !account.isCopy && !account.isCopyUnconfirmed
        )
    }

    /// Whether the removal takes the Account for a copy and never signs it out:
    /// one, or one the last look could not tell apart from one, or any while
    /// the record of copies cannot be read now, or a login
    /// another Mac holds too, or was ever seen holding (Login Sync, ADR 0006,
    /// ADR 0011): `codex logout` revokes it on the server, there as well.
    public func treatsAsCopy(_ account: AccountSnapshot) -> Bool {
        account.isCopy || account.isCopyUnconfirmed || !LoginCopies(environment: environment).recordReads
            || SharedLogin(environment: environment).endsElsewhere(account)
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

    /// Signs the folder out, moves it to the Trash, then forgets the Account:
    /// off the added list, its name, badge, hiding and place in the order gone.
    /// A step that fails stops the ones after it, but for the Trash: a folder
    /// signed out that cannot be moved is forgotten where it is
    /// (`signedOutNotMoved`). A folder that may not go to the Trash
    /// (`trashRefusal`) is signed out and forgotten without the Trash, and when
    /// discovery would find it in the home again it is remembered by real path
    /// in `removedFolders`. A copy (`treatsAsCopy`) is never signed out: its
    /// folder goes to the Trash, or stays when it may not, and it is forgotten.
    /// No login renewal starts for the home while this runs (`RenewalGate`),
    /// and the sign-out waits for one already running.
    public func remove(_ account: AccountSnapshot, trasher: any FolderTrash, loginFolder: String? = nil) async -> RemovalResult {
        RenewalGate.shared.close(account.home)
        defer { RenewalGate.shared.open(account.home) }
        guard !account.isDefault, !isDefaultHome(account.home) else { return .notRemovable }
        guard mayRemove(account, loginFolder: loginFolder) else { return .loggingIn }
        // Before the Trash: a path that is gone resolves to itself.
        let real = files.resolvingSymlinks(inPath: account.home)
        let confirmation = confirmation(for: account)
        guard confirmation.signsOut else {
            environment.log.log("removal: \(account.home) taken for a copy: not signed out")
            guard confirmation.trashLock == nil else { return forget(account, real: real, keepsFolder: true) }
            return moveThenForget(account, real: real, trasher: trasher, loginFolder: loginFolder, signedOut: false)
        }
        // Asked before the sign-out, so a folder that is gone is not signed out
        // for nothing; a folder that may be moved is asked again with the move.
        guard files.isDirectory(atPath: account.home) else {
            environment.log.log("removal: \(account.home) not removed: no folder there")
            return .trashFailed
        }
        let waited = await RenewalGate.shared.waitForRenewals(account.home, clock: environment.clock, limit: Self.renewalWait) {
            environment.log.log("removal: \(account.home) waiting for a login renewal to end")
        }
        guard waited else {
            environment.log.log("removal: \(account.home) kept: a login renewal was still running after \(Self.renewalWait) s")
            return .signOutFailed(.couldNotStart("a login renewal was still running"))
        }
        // Asked again: a login may have started in the folder during the wait,
        // and the sign-out would end it.
        guard mayRemove(account, loginFolder: loginFolder) else {
            environment.log.log("removal: \(account.home) kept: a login started in it before the sign-out")
            return .loggingIn
        }
        if case .failed(let failure) = await CLISignOut(environment: environment).run(account.provider, home: account.home) {
            environment.log.log("removal: \(account.home) kept: the sign-out failed (\(failure))")
            return .signOutFailed(failure)
        }
        guard let lock = confirmation.trashLock else {
            return moveThenForget(account, real: real, trasher: trasher, loginFolder: loginFolder, signedOut: true)
        }
        environment.log.log("removal: \(account.home) signed out and kept where it is: \(lock)")
        return forgetKept(account, real: real, loginFolder: loginFolder)
    }

    /// "Remove Without Signing Out", offered once a sign-out failed: no CLI runs and no
    /// second confirmation is asked. The folder goes to the Trash with its
    /// login left as it is (a Claude Keychain item stays), then the Account is
    /// forgotten; a Trash that fails changes nothing. A folder that may not go
    /// to the Trash is only forgotten.
    public func removeWithoutSignOut(_ account: AccountSnapshot, trasher: any FolderTrash, loginFolder: String? = nil) -> RemovalResult {
        RenewalGate.shared.close(account.home)
        defer { RenewalGate.shared.open(account.home) }
        guard !account.isDefault, !isDefaultHome(account.home) else { return .notRemovable }
        guard mayRemove(account, loginFolder: loginFolder) else { return .loggingIn }
        let real = files.resolvingSymlinks(inPath: account.home)
        guard trashRefusal(account) == nil else { return forget(account, real: real, keepsFolder: true) }
        environment.log.log("removal: \(account.home) taken off without a sign-out")
        return moveThenForget(account, real: real, trasher: trasher, loginFolder: loginFolder, signedOut: false)
    }

    /// The folder to the Trash, then the Account forgotten. While no login may
    /// take a folder: one that started since the first look stops it, as does
    /// the folder having become a link or something other than a folder
    /// meanwhile. `signedOut`: a folder that is not moved then is forgotten
    /// all the same, as nothing of its login is left to find it by.
    private func moveThenForget(_ account: AccountSnapshot, real: String, trasher: any FolderTrash, loginFolder: String?, signedOut: Bool) -> RemovalResult {
        let state = signedOut ? "signed out" : "not signed out"
        let moved: Bool? = FolderLogins.shared.whileHeld { held in
            if isLoggingIn(account.home, loginFolder: loginFolder, held: held) { return nil }
            if let refusal = moveRefusal(account) {
                environment.log.log("removal: \(account.home) \(state) but not moved to the Trash: \(refusal)")
                return false
            }
            do {
                try trasher.trashItem(atPath: account.home)
            } catch {
                environment.log.log("removal: \(account.home) \(state) but could not be moved to the Trash: \(error)")
                return false
            }
            return true
        }
        switch moved {
        case nil: return .loggingIn
        case true?: return forget(account, real: real, keepsFolder: false)
        case false?:
            guard signedOut else { return .trashFailed }
            let result = forget(account, real: real, keepsFolder: false)
            return result == .removed ? .signedOutNotMoved : result
        }
    }

    /// A folder that stays, forgotten once no login has started in it since
    /// the first look.
    private func forgetKept(_ account: AccountSnapshot, real: String, loginFolder: String?) -> RemovalResult {
        if FolderLogins.shared.whileHeld({ isLoggingIn(account.home, loginFolder: loginFolder, held: $0) }) { return .loggingIn }
        return forget(account, real: real, keepsFolder: true)
    }

    /// Why the folder may not be moved now: `trashRefusal`, or nothing that
    /// is a folder at its path any more.
    private func moveRefusal(_ account: AccountSnapshot) -> String? {
        trashRefusal(account) ?? (files.isDirectory(atPath: account.home) ? nil : RemovalConfirmation.protectedNote)
    }

    /// The settings without the Account. `keepsFolder`: its folder stays, so a
    /// folder of the home's naming is remembered by real path. A home that
    /// cannot be listed now may still hold it: remembered then, so it cannot
    /// come back once the home lists again.
    private func forget(_ account: AccountSnapshot, real: String, keepsFolder: Bool) -> RemovalResult {
        let remember = keepsFolder && (isFoundInHome(real) ?? true)
        do {
            try SettingsStore(environment: environment).update { settings in
                settings.addedFolders.removeAll { $0 == account.id || files.resolvingSymlinks(inPath: $0) == real }
                if remember, !settings.removedFolders.contains(real) { settings.removedFolders.append(real) }
                settings.order.removeAll { $0 == account.id }
                settings.accounts[account.id] = nil
            }
        } catch {
            environment.log.log("removal: could not save the settings: \(error)")
            return .saveFailed
        }
        return .removed
    }

    /// A folder picked with "Add Existing Folder…" and accepted as `provider`: off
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
