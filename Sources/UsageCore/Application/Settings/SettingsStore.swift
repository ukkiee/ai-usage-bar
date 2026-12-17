import Foundation

/// What the user chose about one Account. Keyed by the Account id (its home as
/// written).
public struct AccountSettings: Codable, Equatable, Sendable {
    /// nil or blank: the folder name.
    public var name: String?
    /// nil: the default badge. Empty: no badge. Otherwise its first character.
    public var badge: String?
    public var isHidden: Bool
    /// Model-Scoped Windows switched off on the Account screen, by window id
    /// (`UsageWindow.modelScopedID`), sorted. The id comes from the model name
    /// in the answer, so it names the same window after a restart, and an id
    /// stays here while a reading lacks that window.
    public var offModelLimits: [String]
    /// "Receive login from other Macs" (Login Sync, ADR 0006): this Codex login comes
    /// from another Mac, which renews it; this Mac renews it only when that
    /// Mac has not, being off.
    public var receivesLogin: Bool

    public init(name: String? = nil, badge: String? = nil, isHidden: Bool = false, offModelLimits: [String] = [], receivesLogin: Bool = false) {
        self.name = name
        self.badge = badge
        self.isHidden = isHidden
        self.offModelLimits = offModelLimits
        self.receivesLogin = receivesLogin
    }

    enum CodingKeys: String, CodingKey {
        case name, badge, offModelLimits, receivesLogin
        case isHidden = "hidden"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        badge = try container.decodeIfPresent(String.self, forKey: .badge)
        isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        // A list that does not read is every window on, not a reason to drop
        // the Account's name and badge with it.
        offModelLimits = Set((try? container.decodeIfPresent([String].self, forKey: .offModelLimits)) ?? []).sorted()
        receivesLogin = (try? container.decodeIfPresent(Bool.self, forKey: .receivesLogin)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(badge, forKey: .badge)
        try container.encode(isHidden, forKey: .isHidden)
        if !offModelLimits.isEmpty { try container.encode(offModelLimits, forKey: .offModelLimits) }
        if receivesLogin { try container.encode(receivesLogin, forKey: .receivesLogin) }
    }
}

/// Everything the app keeps of the user's choices. A field missing from the file
/// or of the wrong type decodes as its default, and so does one Account whose
/// entry is broken, so an older or hand-edited file keeps everything else.
/// `addedFolders` and `removedFolders` are read entry by entry instead: what
/// does not read is kept and written back, since a folder left out of the
/// added list may hold a copy.
public struct AppSettings: Codable, Equatable, Sendable {
    public var accounts: [String: AccountSettings]
    /// Account ids in the user's order. Ids of folders that are gone stay, so an
    /// Account that comes back returns to its place.
    public var order: [String]
    /// The Usage Chart's unit, last picked in its header.
    public var chartUnit: ChartUnit
    /// What the Usage Panel shows, the same for every Account.
    public var display: PanelDisplay
    /// The app has put itself in the login items once (or the user has set the
    /// switch), so a later launch leaves the user's choice alone.
    public var launchAtLoginSet: Bool
    /// Folders added with "Add Existing Folder…", as picked. One that has lost its
    /// login stays here (not an Account) until the user takes it off the list.
    public var addedFolders: [String]
    /// What of the stored `addedFolders` does not read as folder paths (a hand
    /// edit gone wrong), as it was. A save writes it back, so the list counts as
    /// not known whole (`SettingsStore.mayNotKnowAddedFolders`) until the user
    /// puts it right: a copy's fingerprint is not forgotten meanwhile.
    var unreadAddedFolders: UnreadAddedFolders?
    /// Real paths of folders taken off the list with "Remove Account" while they
    /// stay on disk: discovery skips them under any name.
    public var removedFolders: [String]
    /// What of the stored `removedFolders` does not read as paths, as it was,
    /// so a save writes it back.
    var unreadRemovedFolders: UnreadAddedFolders?
    /// Mac Totals ("iCloud Sync", ADR 0005). Off until the user turns it on:
    /// while off, nothing touches iCloud Drive.
    public var macTotals: Bool
    /// The user put a Login Sync key in on this Mac (ADR 0010), the consent to
    /// seal and take Codex logins with it. No screen shows it: the key
    /// buttons turn it on and "Remove Key" turns it off (`LoginSyncConsent`).
    /// Off, a key file left there is not used. Of use only while `macTotals`
    /// is on too: it goes through the same iCloud Drive folder.
    public var codexLoginSync: Bool

    public init(accounts: [String: AccountSettings] = [:], order: [String] = [], chartUnit: ChartUnit = .cost, display: PanelDisplay = PanelDisplay(), launchAtLoginSet: Bool = false, addedFolders: [String] = [], removedFolders: [String] = [], macTotals: Bool = false, codexLoginSync: Bool = false) {
        self.accounts = accounts
        self.order = order
        self.chartUnit = chartUnit
        self.display = display
        self.launchAtLoginSet = launchAtLoginSet
        self.addedFolders = addedFolders
        self.removedFolders = removedFolders
        self.macTotals = macTotals
        self.codexLoginSync = codexLoginSync
    }

    /// Whether Login Sync is at work: it writes and reads login fingerprints
    /// whenever Mac Totals is on, through the iCloud Drive access granted for it.
    public var loginSyncAtWork: Bool { macTotals }
    /// Whether this Mac may seal and take logins with its key.
    public var loginSyncShares: Bool { loginSyncAtWork && codexLoginSync }

    enum CodingKeys: String, CodingKey {
        case accounts, order, chartUnit, display, launchAtLoginSet, addedFolders, removedFolders, macTotals, codexLoginSync
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accounts = ((try? container.decodeIfPresent([String: DecodedIfValid<AccountSettings>].self, forKey: .accounts)) ?? [:])
            .compactMapValues(\.value)
        order = (try? container.decodeIfPresent([String].self, forKey: .order)) ?? []
        // A unit this version does not know is the default, not a reason to
        // drop the order and names along with it.
        chartUnit = (try? container.decodeIfPresent(ChartUnit.self, forKey: .chartUnit)) ?? .cost
        display = (try? container.decodeIfPresent(PanelDisplay.self, forKey: .display)) ?? PanelDisplay()
        launchAtLoginSet = (try? container.decodeIfPresent(Bool.self, forKey: .launchAtLoginSet)) ?? false
        (addedFolders, unreadAddedFolders) = Self.folders(in: container, forKey: .addedFolders)
        (removedFolders, unreadRemovedFolders) = Self.folders(in: container, forKey: .removedFolders)
        // Only a true turns it on: anything else leaves iCloud Drive alone.
        macTotals = (try? container.decodeIfPresent(Bool.self, forKey: .macTotals)) ?? false
        codexLoginSync = (try? container.decodeIfPresent(Bool.self, forKey: .codexLoginSync)) ?? false
    }

    /// Entry by entry, so one that does not decode leaves the paths beside it.
    private static func folders(in container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> ([String], UnreadAddedFolders?) {
        guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return ([], nil) }
        guard var list = try? container.nestedUnkeyedContainer(forKey: key) else {
            return ([], .field((try? container.decode(KeptJSON.self, forKey: key)) ?? KeptJSON.notWrittenBack))
        }
        var folders: [String] = []
        var unread: [KeptJSON] = []
        while !list.isAtEnd {
            // A failed decode does not move past the entry; `Skipped` does.
            if let folder = try? list.decode(String.self) {
                folders.append(folder)
            } else if let entry = try? list.decode(KeptJSON.self) {
                unread.append(entry)
            } else if (try? list.decode(Skipped.self)) != nil {
                unread.append(KeptJSON.notWrittenBack)
            } else {
                unread.append(KeptJSON.notWrittenBack)
                break
            }
        }
        return (folders, unread.isEmpty ? nil : .entries(unread))
    }

    private struct Skipped: Decodable {
        init(from decoder: any Decoder) {}
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accounts, forKey: .accounts)
        try container.encode(order, forKey: .order)
        try container.encode(chartUnit, forKey: .chartUnit)
        try container.encode(display, forKey: .display)
        try container.encode(launchAtLoginSet, forKey: .launchAtLoginSet)
        try Self.encode(addedFolders, unread: unreadAddedFolders, forKey: .addedFolders, in: &container)
        // Left out while empty, so a file that never had one stays as it was.
        if !removedFolders.isEmpty || unreadRemovedFolders != nil {
            try Self.encode(removedFolders, unread: unreadRemovedFolders, forKey: .removedFolders, in: &container)
        }
        if macTotals { try container.encode(macTotals, forKey: .macTotals) }
        if codexLoginSync { try container.encode(codexLoginSync, forKey: .codexLoginSync) }
    }

    private static func encode(_ paths: [String], unread: UnreadAddedFolders?, forKey key: CodingKeys, in container: inout KeyedEncodingContainer<CodingKeys>) throws {
        let folders = paths.map(KeptJSON.string)
        switch unread {
        case nil: try container.encode(paths, forKey: key)
        case .entries(let unread): try container.encode(folders + unread, forKey: key)
        case .field(let value) where folders.isEmpty: try container.encode(value, forKey: key)
        // A folder added while the field is not a list: a list holding both, the
        // old value wrapped so that a string there does not read as a path.
        case .field(let value): try container.encode(folders + [KeptJSON.unread(value)], forKey: key)
        }
    }
}

/// The part of a stored folder list (`addedFolders`, `removedFolders`) that
/// does not read as folder paths.
enum UnreadAddedFolders: Equatable, Sendable {
    /// Entries of the list that are not strings.
    case entries([KeptJSON])
    /// The field itself, when it is not a list.
    case field(KeptJSON)
}

/// A JSON value kept as it was read, so a save writes it back unchanged.
/// `Decimal` holds 38 digits: a longer number is written back rounded.
enum KeptJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Decimal)
    case string(String)
    case array([KeptJSON])
    case object([String: KeptJSON])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Decimal.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([KeptJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: KeptJSON].self))
        }
    }

    /// How a value that was not read as folder paths is kept in the list: an
    /// object, so it never reads as a path and the list stays not known whole
    /// until the user edits it out.
    static func unread(_ value: KeptJSON) -> KeptJSON { .object(["unread": value]) }

    /// What stands for a value that does not decode (a number past `Decimal`'s
    /// range), which the app cannot write back as it was.
    static let notWrittenBack = unread(.null)

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// The settings screen's display section: two menus, how shares
/// and Resets are written everywhere (menu bar, Window rows, VoiceOver), and
/// the switches, each item of the Usage Panel the user can leave out of every
/// Account. Switches are on by default and one missing from the file is on; a
/// menu value missing or not known is its default. Model-Scoped Windows are
/// switched per Account (`AccountSettings.offModelLimits`) and Reset Credits
/// always show, so a file's `modelLimits` and `resetCredits` keys are not
/// read.
/// Session, Weekly and length Windows have no switch and always show. A
/// `limits` key in the file is not a coding key, so it is ignored, not an error.
public struct PanelDisplay: Codable, Equatable, Sendable {
    public static var usageShownTitle: String { localized("사용량 표시", en: "Show usage as") }
    public static var resetTimesTitle: String { localized("재설정 시각", en: "Reset times") }

    public var tokenTable: Bool
    public var chart: Bool
    public var email: Bool
    public var usageShown: UsageShown
    public var resetTimes: ResetTimes

    public init(tokenTable: Bool = true, chart: Bool = true, email: Bool = true, usageShown: UsageShown = .left, resetTimes: ResetTimes = .automatic) {
        self.tokenTable = tokenTable
        self.chart = chart
        self.email = email
        self.usageShown = usageShown
        self.resetTimes = resetTimes
    }

    enum CodingKeys: String, CodingKey {
        case tokenTable, chart, email, usageShown, resetTimes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) -> Bool { (try? container.decodeIfPresent(Bool.self, forKey: key)) ?? true }
        self.init(
            tokenTable: flag(.tokenTable), chart: flag(.chart), email: flag(.email),
            usageShown: (try? container.decodeIfPresent(UsageShown.self, forKey: .usageShown)) ?? .left,
            resetTimes: (try? container.decodeIfPresent(ResetTimes.self, forKey: .resetTimes)) ?? .automatic
        )
    }

    /// `id` is the switch's coding key, the same in every language; `title`
    /// is what the row says.
    public struct Item: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let keyPath: WritableKeyPath<PanelDisplay, Bool> & Sendable
    }

    /// The display section's switches, in its order.
    public static var items: [Item] {
        [
            Item(id: CodingKeys.tokenTable.rawValue, title: localized("토큰 · API 환산 금액", en: "Tokens · API-equivalent cost"), keyPath: \.tokenTable),
            Item(id: CodingKeys.chart.rawValue, title: localized("그래프", en: "Chart"), keyPath: \.chart),
            Item(id: CodingKeys.email.rawValue, title: localized("계정 이메일", en: "Account email"), keyPath: \.email),
        ]
    }
}

/// "Show usage as": whether shares are written as what is left or what is
/// used. The colour step always follows the share left.
public enum UsageShown: String, Codable, CaseIterable, Sendable, Identifiable {
    case left
    case used

    public var id: String { rawValue }
}

/// "Reset times": how every Window's Reset is written (`ResetFormat`).
public enum ResetTimes: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The Session Window counts down, the others show weekday and time.
    case automatic
    /// Every Window counts down.
    case timeLeft
    /// Every Window shows its local time, "Today 15:30" for today.
    case clockTime

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .automatic: localized("자동", en: "Automatic")
        case .timeLeft: localized("남은 시간", en: "Time left")
        case .clockTime: localized("정확한 시각", en: "Clock time")
        }
    }
}

extension AppSettings {
    /// A drag of a row's ≡ handle in the settings screen's Account list. `current` is the list as
    /// shown; the moved Accounts take the places those Accounts held in the
    /// saved order, so ids of folders that are gone keep theirs.
    public mutating func moveAccounts(_ current: [String], fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.filter { current.indices.contains($0) }.map { current[$0] }
        var moved = current.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let before = current.prefix(destination).enumerated().filter { !source.contains($0.offset) }.count
        moved.insert(contentsOf: moving, at: before)
        let shown = Set(current)
        var remaining = moved.makeIterator()
        var arranged = order.map { shown.contains($0) ? remaining.next() ?? $0 : $0 }
        // Accounts the saved order does not hold yet go last, as shown.
        while let next = remaining.next() { arranged.append(next) }
        order = arranged
    }
}

/// `settings.json` in the app state folder.
public struct SettingsStore: Sendable {
    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    public var path: String { environment.stateDirectory + "/settings.json" }
    /// Where an unreadable settings file is set aside. Only the latest is kept:
    /// a newer unreadable file replaces it, as the one last worked on.
    public var setAsidePath: String { path + ".bad" }

    /// A missing file (the file system answers that nothing is there) is the
    /// defaults. A file that cannot be read or is not a JSON object, a link whose
    /// target cannot be reached, or a path behind a folder that may not be
    /// searched is moved to `setAsidePath` (a link itself, not its target) and
    /// the app starts on the defaults. When it cannot be moved it is left as it is, and this run's
    /// settings live in memory, shared by every store in the process, so the
    /// user's bytes are never written over.
    public func load() -> AppSettings {
        let lock = Self.lock(for: path)
        lock.lock()
        defer { lock.unlock() }
        return withReturning(read())
    }

    /// The folders `returnFolder` brought back are off `removedFolders` here,
    /// whether or not the file says so yet.
    private func withReturning(_ settings: AppSettings) -> AppSettings {
        let returning = Self.locks.withLock { Self.returningByPath[path] ?? [] }
        guard !returning.isEmpty, settings.removedFolders.contains(where: returning.contains) else { return settings }
        var settings = settings
        settings.removedFolders.removeAll { returning.contains($0) }
        return settings
    }

    /// Takes a real path off `removedFolders` (a login in it worked), and keeps
    /// it off for the rest of the run when the file cannot be written now: every
    /// `load` leaves it off and the next `update` that writes saves that, so
    /// the Account shows at once and no second login is needed. Throws the
    /// write's error.
    public func returnFolder(_ real: String) throws {
        let lock = Self.lock(for: path)
        lock.lock()
        defer { lock.unlock() }
        Self.locks.withLock { _ = Self.returningByPath[path, default: []].insert(real) }
        try update { _ in }
    }

    /// Only with the file's lock held.
    private func read() -> AppSettings {
        if let held = Self.held(path) { return held }
        let data: Data
        do {
            data = try environment.files.contents(atPath: path)
        } catch {
            // Unreadable is not missing: a file the app may not read can still
            // be renamed, and must not be written over.
            guard environment.files.presence(atPath: path) != .absent else { return AppSettings() }
            return setAside(because: error)
        }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            return setAside(because: error)
        }
    }

    /// Renames the file to `setAsidePath`, which needs no read permission and
    /// keeps the bytes as they are; else holds the defaults in memory.
    private func setAside(because error: any Error) -> AppSettings {
        Self.markUnread(path)
        do {
            try environment.files.rename(atPath: path, toPath: setAsidePath)
            // The defaults in its place: the bytes are safe in `setAsidePath` either way.
            try? save(AppSettings())
            environment.log.log("settings: \(path) is not a settings file we can read (\(error)), moved to \(setAsidePath); using the defaults")
        } catch let reason {
            Self.hold(AppSettings(), for: path)
            environment.log.log("settings: \(path) is not a settings file we can read (\(error)) and could not be set aside (\(reason)); left as it is, settings kept in memory until the app quits")
        }
        return AppSettings()
    }

    /// Reads the file, applies `change` and writes the result, all under one
    /// lock per file shared by every store in the process. Every write the app
    /// makes goes through here, so the engine saving the order, the panel saving
    /// the chart unit and the settings screens never drop each other's change.
    /// Nothing is written when `change` leaves the settings as they were.
    @discardableResult
    public func update(_ change: (inout AppSettings) -> Void) throws -> AppSettings {
        let lock = Self.lock(for: path)
        lock.lock()
        defer { lock.unlock() }
        let before = read()
        var after = withReturning(before)
        change(&after)
        guard after != before else {
            Self.locks.withLock { Self.returningByPath[path] = nil }
            return after
        }
        if Self.held(path) != nil {
            Self.hold(after, for: path)
        } else {
            try save(after)
        }
        // Written as `change` left it: a removal made since stays.
        Self.locks.withLock { Self.returningByPath[path] = nil }
        return after
    }

    private static let locks = NSLock()
    /// Settings of a file that could be neither read nor set aside, by path.
    nonisolated(unsafe) private static var heldByPath: [String: AppSettings] = [:]

    /// Real paths `returnFolder` took off `removedFolders` that no write has
    /// saved yet, by settings path.
    nonisolated(unsafe) private static var returningByPath: [String: Set<String>] = [:]

    /// Paths whose file this run could not read, set aside or not.
    nonisolated(unsafe) private static var unreadPaths: Set<String> = []

    /// Whether the folders added by hand may be missing from what `load`
    /// gives: the file holds part of the list that does not read as folder
    /// paths (for as long as it does), this run met the settings file
    /// unreadable (for the rest of the run, even once the defaults are written
    /// in its place), or a file set aside is still there, from this run or an
    /// earlier one. A link there counts, whatever it points to.
    ///
    /// `settings` is what the caller read: a caller that uses the folders
    /// passes the same read, so a file changed in between cannot vouch for a
    /// list it did not give.
    func mayNotKnowAddedFolders(in settings: AppSettings) -> Bool {
        settings.unreadAddedFolders != nil
            || Self.locks.withLock { Self.unreadPaths.contains(path) }
            || environment.files.presence(atPath: setAsidePath) != .absent
    }

    var mayNotKnowAddedFolders: Bool { mayNotKnowAddedFolders(in: load()) }

    private static func markUnread(_ path: String) { locks.withLock { _ = unreadPaths.insert(path) } }
    private static func held(_ path: String) -> AppSettings? { locks.withLock { heldByPath[path] } }
    private static func hold(_ settings: AppSettings, for path: String) { locks.withLock { heldByPath[path] = settings } }
    /// Recursive: a `change` passed to `update` may itself call `load`.
    nonisolated(unsafe) private static var lockByPath: [String: NSRecursiveLock] = [:]

    private static func lock(for path: String) -> NSRecursiveLock {
        locks.withLock {
            if let lock = lockByPath[path] { return lock }
            let lock = NSRecursiveLock()
            lockByPath[path] = lock
            return lock
        }
    }

    /// Writes `settings` whole, without taking the file's lock. Only for a fresh
    /// file (tests set one up this way) or with the lock already held; the app
    /// changes settings through `update`.
    public func save(_ settings: AppSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(settings)
        try environment.files.createDirectory(atPath: environment.stateDirectory)
        try environment.files.writeAtomically(data, toPath: path)
    }
}

// MARK: - Changes the settings screens make

extension AppSettings {
    /// A blank name goes back to the folder name.
    public mutating func setName(_ typed: String, for id: String) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts[id, default: AccountSettings()].name = name.isEmpty ? nil : name
    }

    /// The first letter typed, or none when the field is left blank.
    public mutating func setBadge(_ typed: String, for id: String) {
        let letter = typed.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) ?? ""
        accounts[id, default: AccountSettings()].badge = letter
    }

    public mutating func setShown(_ shown: Bool, for id: String) {
        accounts[id, default: AccountSettings()].isHidden = !shown
    }

    /// A "Model limits" switch of one Account screen, by the window's id.
    public mutating func setModelLimit(_ windowID: String, on: Bool, for id: String) {
        var off = Set(accounts[id]?.offModelLimits ?? [])
        if on { off.remove(windowID) } else { off.insert(windowID) }
        accounts[id, default: AccountSettings()].offModelLimits = off.sorted()
    }

    /// The Model-Scoped Windows each Account leaves out of its block, by id.
    public var offModelLimits: [String: Set<String>] {
        accounts.compactMapValues { $0.offModelLimits.isEmpty ? nil : Set($0.offModelLimits) }
    }

    public mutating func addFolder(_ path: String) {
        if !addedFolders.contains(path) { addedFolders.append(path) }
    }
}

// MARK: - Launch at login

/// The app's entry in the system's login items (`SMAppService` in the app).
public protocol LoginItem: Sendable {
    var isEnabled: Bool { get }
    func setEnabled(_ on: Bool) throws
}

/// "Launch at login": on from the first launch, then whatever the user chose.
public enum LaunchAtLogin {
    /// Turns the login item on unless that was done (or the user chose) before.
    /// A registration the system refuses is tried again at the next launch.
    public static func firstLaunch(item: any LoginItem, store: SettingsStore) {
        guard !store.load().launchAtLoginSet else { return }
        do {
            try item.setEnabled(true)
            try store.update { $0.launchAtLoginSet = true }
        } catch {
            store.environment.log.log("settings: could not turn the login item on: \(error)")
        }
    }

    /// The general section's switch.
    public static func set(_ on: Bool, item: any LoginItem, store: SettingsStore) throws {
        try item.setEnabled(on)
        try store.update { $0.launchAtLoginSet = true }
    }
}

// MARK: - The settings screens

/// What the settings screen and each Account screen show. The app
/// draws them inside the Usage Panel and computes nothing; each change goes
/// through `SettingsStore.update` and then `UsageEngine.settingsChanged()`.
public struct SettingsModel: Equatable, Sendable {
    public static var title: String { localized("설정", en: "Settings") }
    public static var sectionTitles: (accounts: String, display: String, general: String) {
        (accounts: localized("계정", en: "Accounts"), display: localized("표시", en: "Display"), general: localized("일반", en: "General"))
    }
    public static var noAccounts: String { localized("계정을 찾지 못했어요.", en: "No accounts found.") }
    public static var displayNote: String { localized("모든 계정에 똑같이 적용돼요.", en: "Applies to every account.") }
    /// The button under the Account list, and the title of the screen it opens.
    public static var addAccountTitle: String { localized("계정 추가", en: "Add Account") }
    public static var newAccountTitle: String { localized("새 계정 로그인", en: "Sign In to a New Account") }
    public static var addFolderTitle: String { localized("기존 폴더 추가…", en: "Add Existing Folder…") }

    public var general: SettingsGeneral
    /// In the user's order, hidden ones included.
    public var accounts: [SettingsAccountRow]
    public var display: PanelDisplay

    /// `now` ages the Other Macs in the "iCloud Sync" list. `updates`: the
    /// version line beside "Check Now", the same status the panel's update
    /// line draws. `timeZone` writes the moments on an Account's "Other Macs" line.
    public init(snapshot: Snapshot, settings: AppSettings, launchAtLogin: Bool, version: String, homeDirectory: String, now: Date,
                updates: UpdateStatus = UpdateStatus(), timeZone: TimeZone = .current) {
        general = SettingsGeneral(launchAtLogin: launchAtLogin, version: version, macTotals: settings.macTotals, macTotalsState: snapshot.macTotals,
                                  loginSyncState: snapshot.loginSync, accounts: snapshot.accounts,
                                  updates: updates, now: now)
        let spoken = AccountSpokenName.names(snapshot.accounts, homeDirectory: homeDirectory)
        accounts = snapshot.accounts.map { account in
            let twins = snapshot.accounts.filter { $0.provider == account.provider && $0.badge != nil && $0.badge == account.badge }
            var row = SettingsAccountRow(
                account: account, typedName: settings.accounts[account.id]?.name, badgeShared: twins.count > 1,
                isAdded: settings.addedFolders.contains(account.id), offModelLimits: Set(settings.accounts[account.id]?.offModelLimits ?? []),
                homeDirectory: homeDirectory, spokenName: spoken[account.id] ?? account.name
            )
            // A local copy is never renewed nor shared, so it has nothing to receive.
            // Without a key put in, the section is there only for a login
            // another Mac holds too: one alone there has nothing to warn of.
            if settings.loginSyncAtWork, account.provider == .codex, !account.isCopy, !account.isCopyUnconfirmed,
               settings.loginSyncShares || account.isSharedWithOtherMacs {
                row.loginSync = SettingsAccountLoginSync(
                    standing: account.loginSync, receives: settings.accounts[account.id]?.receivesLogin ?? false, spokenName: row.spokenName,
                    offersReceives: settings.loginSyncShares, usesKey: settings.loginSyncShares && snapshot.loginSync?.key == .ready,
                    takeBy: account.accessExpiresAt.map { $0.addingTimeInterval(-CodexTokenRefresh.margin) }, timeZone: timeZone
                )
            }
            return row
        }
        display = settings.display
    }

    /// The row of one Account, for its Account screen; nil once it is gone.
    public func account(_ id: String) -> SettingsAccountRow? {
        accounts.first { $0.id == id }
    }
}

public struct SettingsGeneral: Equatable, Sendable {
    public var launchAtLoginTitle: String { localized("로그인 시 실행", en: "Launch at login") }
    public var launchAtLogin: Bool
    public var refreshTitle: String { localized("새로 고침", en: "Refresh") }
    public var refreshText: String {
        let minutes = Int(RefreshScheduler.interval / 60)
        return localized("\(minutes)분마다", en: minutes == 1 ? "Every minute" : "Every \(minutes) minutes")
    }
    public var versionTitle: String { localized("버전", en: "Version") }
    public var versionText: String
    /// "Check Now" beside the version: only for a version the update check
    /// can send (`ReleaseVersion(bundleVersion:)`), so not for `swift run`.
    public var offersCheckNow: Bool { ReleaseVersion(bundleVersion: versionText) != nil }
    public var versionLine: String { localized("버전 \(versionText)", en: "Version \(versionText)") }
    public var update: SettingsVersionUpdate
    public var macTotals: SettingsMacTotals
    public var loginSync: SettingsLoginSync

    init(launchAtLogin: Bool, version: String, macTotals: Bool = false, macTotalsState: MacTotalsState? = nil,
         loginSyncState: LoginSyncState? = nil, accounts: [AccountSnapshot] = [], updates: UpdateStatus = UpdateStatus(), now: Date) {
        self.launchAtLogin = launchAtLogin
        update = SettingsVersionUpdate(updates)
        versionText = version
        self.macTotals = SettingsMacTotals(isOn: macTotals, state: macTotalsState, now: now)
        loginSync = SettingsLoginSync(macTotals: macTotals, state: loginSyncState, accounts: accounts)
    }
}

/// "iCloud Sync" in the general section (ADR 0005): a switch, a line under it,
/// and the confirmation turning it on asks for first, since that is when macOS
/// asks for iCloud Drive and a denial may not be undone.
public struct SettingsMacTotals: Equatable, Sendable {
    public static var title: String { PanelMacTotalsLine.title }
    public static var confirmText: String { localized("macOS가 iCloud Drive 접근을 물으면 허용을 눌러 주세요. 거절하면 되돌리지 못할 수 있어요.", en: "When macOS asks for iCloud Drive access, click Allow. Denying it may not be reversible.") }
    /// What goes to iCloud Drive and what never does, a line each.
    public static var confirmDetails: [String] {
        [
            localized("올리는 것: 토큰 수, Mac 이름·앱 버전·노트북 여부, Codex 로그인 지문(되돌릴 수 없는 해시)",
                      en: "Uploaded: token counts, Mac name, app version, whether it's a laptop, Codex login fingerprints (one-way hashes)"),
            localized("올리지 않는 것: 로그인 정보(키를 넣은 Mac끼리 주고받는 암호화된 로그인 제외), 이메일, 프롬프트, 경로",
                      en: "Never uploaded: logins (except encrypted ones passed between Macs that hold the same key), emails, prompts, paths"),
        ]
    }
    public static var confirmTitle: String { localized("켜기", en: "Turn On") }
    public static var cancelTitle: String { localized("취소", en: "Cancel") }

    public var isOn: Bool
    /// Under the switch: what keeps Macs out while on (iCloud Drive off, access
    /// denied, a failed write); nil otherwise.
    public var note: String?
    /// The note is about something that keeps Macs out: drawn with the warning colour.
    public var isWarning: Bool
    /// This Mac, then each Other Mac, once a pass has reached the folder.
    public var devices: [SettingsMacDevice]

    init(isOn: Bool, state: MacTotalsState?, now: Date) {
        self.isOn = isOn
        devices = []
        guard isOn else {
            note = nil
            isWarning = false
            return
        }
        var warning = true
        switch state?.status ?? .checking {
        case .checking:
            note = localized("iCloud Drive를 확인하는 중…", en: "Checking iCloud Drive…")
            warning = false
        case .ready:
            // The list says it all, this Mac alone included.
            note = nil
            warning = false
            if let state {
                devices = (state.thisMac.map { [SettingsMacDevice(thisMac: $0)] } ?? []) + state.others.map { SettingsMacDevice($0, now: now) }
            }
        case .iCloudDriveOff:
            note = localized("이 Mac에서 iCloud Drive가 꺼져 있어요. 시스템 설정 > Apple 계정 > iCloud에서 켜세요.",
                             en: "iCloud Drive is off on this Mac. Turn it on in System Settings > Apple Account > iCloud.")
        case .accessDenied:
            note = localized("iCloud Drive 접근이 거부됐어요. 시스템 설정 > 개인정보 보호 및 보안 > 파일 및 폴더에서 허용할 수 있는지 확인하세요.",
                             en: "iCloud Drive access was denied. Check whether you can allow it in System Settings > Privacy & Security > Files and Folders.")
        case .noMacID:
            note = localized("이 Mac을 알아보지 못해 합산하지 않아요.", en: "Couldn't identify this Mac, so nothing is added up.")
        case .failed:
            note = localized("iCloud Drive를 읽지 못했어요. 다음 새로 고침 때 다시 해요.", en: "Couldn't read iCloud Drive. Will retry at the next refresh.")
        }
        if state?.writeFailed == true {
            note = [note, localized("이 Mac 값을 올리지 못했어요.", en: "Couldn't upload this Mac's values.")].compactMap { $0 }.joined(separator: " ")
            warning = true
        }
        isWarning = warning
    }
}

/// A Mac in the list under "iCloud Sync".
public struct SettingsMacDevice: Equatable, Sendable, Identifiable {
    public static var thisMacTag: String { localized("이 Mac", en: "This Mac") }

    public var id: String
    public var name: String
    public var isThisMac: Bool
    /// Picks the icon; nil for a Mac whose app does not write it yet.
    public var kind: MacKind?
    /// "AI Usage Bar 0.3.0 · Updated 4m ago", or why its values are not read ("Syncing").
    public var detail: String
    public var isWarning: Bool
    /// Its file is on its way: drawn with a spinner, not the warning colour.
    public var isSyncing: Bool
    /// Never read and on its way: its name and kind come with the file, so
    /// the list draws placeholders for them meanwhile.
    public var isNamePending: Bool
    /// "MacBook Air, This Mac, AI Usage Bar 0.3.0, In use now"
    public var accessibilityLabel: String

    init(thisMac mac: MacTotalsMac) {
        self.init(id: mac.id, name: mac.name, isThisMac: true, kind: mac.kind, parts: Self.version(mac.appVersion) + [localized("지금 사용 중", en: "In use now")], isWarning: false)
    }

    init(_ other: OtherMac, now: Date) {
        let parts: [String]
        if let problem = other.problemText(now: now) {
            parts = [problem]
        } else if let ledger = other.ledger {
            let age = OtherMac.ageText(now.timeIntervalSince(ledger.writtenAt))
            parts = Self.version(ledger.appVersion) + [localized(age + " 업데이트", en: "Updated " + age)]
        } else {
            parts = [localized("읽지 못함", en: "Unreadable")]
        }
        let syncing = other.isSyncing(now: now)
        let unnamedOnItsWay = other.ledger == nil && other.problem == .notDownloaded
        self.init(id: other.id, name: unnamedOnItsWay ? OtherMac.unnamedOnItsWay(count: 1) : other.shownName, isThisMac: false,
                  kind: other.ledger?.kind, parts: parts, isWarning: !syncing && (other.problem != nil || other.ledger == nil),
                  isSyncing: syncing, isNamePending: unnamedOnItsWay && syncing)
    }

    private init(id: String, name: String, isThisMac: Bool, kind: MacKind?, parts: [String], isWarning: Bool,
                 isSyncing: Bool = false, isNamePending: Bool = false) {
        self.id = id
        self.name = name
        self.isThisMac = isThisMac
        self.kind = kind
        detail = parts.joined(separator: " · ")
        self.isWarning = isWarning
        self.isSyncing = isSyncing
        self.isNamePending = isNamePending
        accessibilityLabel = ([name] + (isThisMac ? [Self.thisMacTag] : []) + parts).joined(separator: ", ")
    }

    private static func version(_ version: String?) -> [String] {
        version.map { ["AI Usage Bar " + $0] } ?? []
    }
}

/// One Account in the settings screen's list, and what its Account screen shows.
public struct SettingsAccountRow: Equatable, Sendable, Identifiable {
    public static var copyWarningText: String { localized("다른 계정의 로그인을 복사한 폴더예요. 이 계정은 로그인을 갱신하지 않아요.", en: "This folder holds a copy of another account's login. This account won't renew it.") }
    public static var reloginTitle: String { localized("다시 로그인", en: "Sign In Again") }
    public static var showTitle: String { localized("보이기", en: "Show") }
    public static var modelLimitsTitle: String { localized("모델별 한도", en: "Model limits") }
    public static var hiddenTagText: String { localized("숨김", en: "Hidden") }
    public static var copyTagText: String { localized("사본", en: "Copy") }

    public var id: String
    public var provider: Provider
    public var badge: String?
    public var name: String
    public var email: String?
    /// Under the name in the list: the email, or the folder ("~/…") without one.
    public var subtitle: String
    /// The switch: off for a Hidden Account.
    public var isShown: Bool
    /// "Hidden" on a Hidden Account's row, which is also drawn dimmed.
    public var hiddenTag: String? { isShown ? nil : Self.hiddenTagText }
    /// "Login expired" with an orange triangle; the Account screen adds "Sign In Again".
    public var status: String?
    public var offersRelogin: Bool { status != nil }
    /// "Added manually" beside the name of a folder added by hand.
    public var addedTag: String?
    public var isAdded: Bool { addedTag != nil }
    /// On the Account screen of a copy.
    public var copyWarning: String?
    /// "Copy" on a copy's row.
    public var copyTag: String? { copyWarning == nil ? nil : Self.copyTagText }
    public var info: SettingsAccountInfo
    /// "Other Macs" on a Codex Account's screen while Login Sync is at work.
    public var loginSync: SettingsAccountLoginSync?
    /// One switch per Model-Scoped Window in the Account's last reading, in its
    /// order; empty (and no group) for an Account without one.
    public var modelLimits: [SettingsModelLimit]
    /// The name VoiceOver gives this row's controls: `name`, plus the folder
    /// when another Account wears the same name.
    public var spokenName: String
    /// VoiceOver names: the row itself (it opens the Account screen), its ≡
    /// handle, the show switch and "Sign In Again".
    public var openName: String { localized(spokenName + " 계정 설정", en: spokenName + " account settings") }
    public var handleName: String { localized(spokenName + " 순서 바꾸기", en: "Reorder " + spokenName) }
    public var showSwitchName: String { localized(spokenName + " 보이기", en: "Show " + spokenName) }
    public var reloginName: String { localized(spokenName + " 다시 로그인", en: "Sign in to " + spokenName + " again") }

    static func badgeWarning(_ badge: String) -> String {
        localized("같은 서비스에 배지 \(badge)인 계정이 또 있어요.", en: "Another account of this service also uses badge \(badge).")
    }

    init(account: AccountSnapshot, typedName: String?, badgeShared: Bool, isAdded: Bool, offModelLimits: Set<String>, homeDirectory: String, spokenName: String) {
        self.spokenName = spokenName
        id = account.id
        provider = account.provider
        badge = account.badge
        name = account.name
        email = account.email
        isShown = !account.isHidden
        status = account.problem == .loginExpired ? localized("로그인 만료", en: "Login expired") : nil
        copyWarning = account.isCopy ? Self.copyWarningText : nil
        addedTag = isAdded ? localized("직접 추가", en: "Added manually") : nil
        let folder = (account.home as NSString).lastPathComponent
        let path = account.home.hasPrefix(homeDirectory + "/") ? "~" + account.home.dropFirst(homeDirectory.count) : account.home
        subtitle = account.email ?? path
        info = SettingsAccountInfo(
            name: typedName ?? "",
            namePlaceholder: folder.hasPrefix(".") ? String(folder.dropFirst()) : folder,
            badge: account.badge ?? "",
            folder: path,
            badgeWarning: badgeShared ? Self.badgeWarning(account.badge ?? "") : nil,
            canRemove: !account.isDefault
        )
        var seen = Set<String>()
        modelLimits = (account.reading?.windows ?? [])
            .filter { $0.id.hasPrefix(UsageWindow.modelScopedID("")) && seen.insert($0.id).inserted }
            .map { window in
                let title = window.label.isEmpty ? String(window.id.dropFirst(UsageWindow.modelScopedID("").count)) : window.label
                return SettingsModelLimit(id: window.id, title: title, isOn: !offModelLimits.contains(window.id), switchName: localized(spokenName + " " + title + " 한도", en: spokenName + " " + title + " limit"))
            }
    }
}

/// One "Model limits" switch of an Account screen.
public struct SettingsModelLimit: Equatable, Sendable, Identifiable {
    /// The window's id, the key it is saved under.
    public var id: String
    /// The window's name ("Fable").
    public var title: String
    public var isOn: Bool
    public var switchName: String
}

/// The editable part of an Account screen.
public struct SettingsAccountInfo: Equatable, Sendable {
    public static var nameTitle: String { localized("이름", en: "Name") }
    public static var badgeTitle: String { localized("배지", en: "Badge") }
    public static var badgeHelp: String { localized("한 글자, 비우면 배지 없음", en: "One letter; leave empty for none") }
    public static var folderTitle: String { localized("폴더", en: "Folder") }

    /// What the user typed; blank shows `namePlaceholder`, the folder name.
    public var name: String
    public var namePlaceholder: String
    public var badge: String
    /// "~/.claude-sub", read only.
    public var folder: String
    public var badgeWarning: String?
    /// Every Account but the two Default Accounts can be taken off the list;
    /// `AccountRemoval.mayRemove` also keeps one logging in.
    public var canRemove: Bool = false
}
