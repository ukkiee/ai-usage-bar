import Foundation

/// The login a folder was found by. Discovery has to read it to decide whether
/// the folder is an Account at all, so later steps use this copy rather than
/// reading the Keychain a second time.
enum AccountLogin: Equatable, Sendable {
    case claude(ClaudeCredentialLookup)
    case codex(CodexAuth)

    /// What tells two logins apart: a backup copy of a login carries the same one.
    var refreshToken: String? {
        switch self {
        case .claude(.found(let oauth)): oauth.refreshToken
        case .claude: nil
        case .codex(let auth): auth.refreshToken
        }
    }
}

struct FoundAccount: Equatable, Sendable {
    var provider: Provider
    /// As written under the home folder, never resolved: the Claude Keychain item
    /// name is hashed from this spelling.
    var home: String
    var isDefault: Bool
    /// The folder's name without its leading dot ("claude-sub").
    var folderName: String
    var login: AccountLogin
}

/// What `AccountDiscovery.scanLoginFiles` found.
struct LoginScan: Equatable, Sendable {
    /// Login files that are there, or may be (a folder on the way that may not
    /// be searched), but could not be read as JSON; the home folder itself when
    /// it could not be listed; the settings file when this run could not read
    /// it or its list of added folders does not read whole, since the folders
    /// added by hand are unknown then.
    var unreadable: [String] = []
    /// The refresh tokens of the login files that did read.
    var fingerprints: Set<String> = []
}

/// Finds the Accounts under the home folder: `.claude`, `.claude-<name>`,
/// `.codex`, `.codex-<name>` (name of ASCII letters, digits, `-`, `_`) that are
/// folders and hold a login.
struct AccountDiscovery {
    let environment: Environment

    func discover() async -> [FoundAccount] {
        let settings = SettingsStore(environment: environment).load()
        let entries = (try? environment.files.contentsOfDirectory(atPath: environment.homeDirectory)) ?? []
        var found: [FoundAccount] = []
        for entry in entries.sorted() {
            guard let (provider, isDefault) = Self.match(entry) else { continue }
            let home = environment.homeDirectory + "/" + entry
            guard environment.files.isDirectory(atPath: home), !isRemoved(home, settings),
                  let login = await login(provider, home: home) else { continue }
            found.append(FoundAccount(provider: provider, home: home, isDefault: isDefault, folderName: String(entry.dropFirst()), login: login))
        }
        found += await addedByHand(settings.addedFolders, besides: Set(found.map(\.home)), settings: settings)
        return withoutDuplicates(found)
    }

    /// Taken off with "Remove Account": matched by real path, so another name for
    /// the same folder stays off too. A Default Account is never taken off.
    private func isRemoved(_ home: String, _ settings: AppSettings) -> Bool {
        !settings.removedFolders.isEmpty
            && Set(settings.removedFolders).contains(environment.files.resolvingSymlinks(inPath: home))
            && !AccountRemoval(environment: environment).isDefaultHome(home)
    }

    /// Whether a discovery run on `settings` now would still list this
    /// Account: its folder is there and not taken off, and it is found in the
    /// home under a name of its own service or is on the added list. The engine
    /// asks this of a discovery that read the folders before a removal saved,
    /// so the removed Account comes back neither as a row nor in the order.
    func isListed(_ account: FoundAccount, in settings: AppSettings) -> Bool {
        guard environment.files.isDirectory(atPath: account.home), !isRemoved(account.home, settings) else { return false }
        let entry = (account.home as NSString).lastPathComponent
        if account.home == environment.homeDirectory + "/" + entry, Self.match(entry)?.0 == account.provider { return true }
        return settings.addedFolders.contains(account.home)
    }

    /// The login files under every folder discovery looks at, read again: those
    /// there but not readable as JSON, and the refresh tokens of the rest, by
    /// fingerprint. Discovery leaves a folder out when its login does not read, so
    /// this is what tells a login unread from one that is gone. Keychain items are
    /// not read again; discovery reports those as `.blocked`.
    func scanLoginFiles() -> LoginScan {
        var scan = LoginScan()
        let entries: [String]
        do {
            entries = try environment.files.contentsOfDirectory(atPath: environment.homeDirectory)
        } catch {
            entries = []
            if environment.files.mayExist(atPath: environment.homeDirectory) { scan.unreadable.append(environment.homeDirectory) }
        }
        var files: [String] = []
        for entry in entries {
            guard let (provider, _) = Self.match(entry) else { continue }
            files.append(environment.homeDirectory + "/" + entry + (provider == .codex ? "/auth.json" : "/.credentials.json"))
        }
        let store = SettingsStore(environment: environment)
        let settings = store.load()
        for home in settings.addedFolders {
            files += [home + "/auth.json", home + "/.credentials.json"]
        }
        if store.mayNotKnowAddedFolders(in: settings) { scan.unreadable.append(store.path) }
        for path in files where environment.files.mayExist(atPath: path) {
            guard let data = try? environment.files.contents(atPath: path),
                  let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                scan.unreadable.append(path)
                continue
            }
            let token = ((blob["tokens"] as? [String: Any])?["refresh_token"] as? String)
                ?? ClaudeCredentialStore.oauth(from: data)?.refreshToken
            if let token, !token.isEmpty { scan.fingerprints.insert(LoginCopies.fingerprint(token)) }
        }
        return scan
    }

    static func match(_ entry: String) -> (Provider, isDefault: Bool)? {
        for provider in [Provider.claude, .codex] {
            let stem = "." + provider.rawValue
            guard entry.hasPrefix(stem) else { continue }
            let rest = entry.dropFirst(stem.count)
            if rest.isEmpty { return (provider, true) }
            guard rest.first == "-" else { return nil }
            let name = rest.dropFirst()
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(isNameCharacter) else { return nil }
            return (provider, false)
        }
        return nil
    }

    private static func isNameCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "-", "_": true
        default: false
        }
    }

    /// The folders added with "Add Existing Folder…": any name, any place, an Account
    /// while it holds a login. Codex is asked first: its `auth.json` answers
    /// without the Keychain.
    private func addedByHand(_ added: [String], besides scanned: Set<String>, settings: AppSettings) async -> [FoundAccount] {
        var found: [FoundAccount] = []
        for home in added where !scanned.contains(home) {
            guard environment.files.isDirectory(atPath: home), !isRemoved(home, settings) else { continue }
            for provider in [Provider.codex, .claude] {
                guard let login = await login(provider, home: home) else { continue }
                let folder = (home as NSString).lastPathComponent
                let name = folder.hasPrefix(".") ? String(folder.dropFirst()) : folder
                found.append(FoundAccount(provider: provider, home: home, isDefault: false, folderName: name, login: login))
                break
            }
        }
        return found
    }

    private func login(_ provider: Provider, home: String) async -> AccountLogin? {
        switch provider {
        case .claude:
            let lookup = await ClaudeCredentialStore(environment: environment).lookup(home: home)
            return lookup == .absent ? nil : .claude(lookup)
        case .codex:
            return CodexAuth.read(home: home, files: environment.files).map(AccountLogin.codex)
        }
    }

    /// Two names for one real folder are one Account. The path that is not a
    /// symlink stays; when every one is, the first by path, whether it was found
    /// under the home or added by hand. The one kept takes the place of the
    /// first path seen.
    private func withoutDuplicates(_ found: [FoundAccount]) -> [FoundAccount] {
        var chosen: [String: Int] = [:]
        var kept: [FoundAccount] = []
        for account in found {
            let real = environment.files.resolvingSymlinks(inPath: account.home)
            guard let index = chosen[real] else {
                chosen[real] = kept.count
                kept.append(account)
                continue
            }
            let keptIsLink = environment.files.symbolicLinkDestination(atPath: kept[index].home) != nil
            let thisIsLink = environment.files.symbolicLinkDestination(atPath: account.home) != nil
            if keptIsLink, !thisIsLink || account.home < kept[index].home { kept[index] = account }
        }
        return kept
    }
}
