import Foundation

/// One Account as the ledger sees it.
struct LedgerSource: Sendable {
    var id: String
    var provider: Provider
    var home: String
    /// Codex `auth.json` `tokens.account_id`, which rollouts name their creator by.
    var codexAccountID: String?

    init(account: AccountSnapshot, login: AccountLogin?) {
        id = account.id
        provider = account.provider
        home = account.home
        if case .codex(let auth) = login { codexAccountID = auth.accountID }
    }
}

/// Keeps the token ledger and where it stopped in every log file. The first
/// `update` reads every log changed in the last 31 dates; later ones read only
/// the complete lines appended since. When the time zone changes, every file's
/// share, kept by quarter hour, is put on the new zone's dates without reading
/// anything again, so each share stays with the Account it was first counted for.
actor TokenLedgerReader {
    /// What one log file has added, so the file can be taken back out when it
    /// shrinks or another file takes its path, and read again from the start.
    struct FileState {
        var offset: UInt64 = 0
        var share: [ShareKey: TokenCounts] = [:]
        /// Claude duplicate keys this file was the first to count, with the
        /// Account each was counted for.
        var claimedKeys: [String: String] = [:]
        /// Claude duplicate keys this file holds that another file counted first.
        /// When that file's share comes out, this one is read again, so the
        /// message still counts once, as it would in a ledger read afresh.
        var skippedKeys: Set<String> = []
        /// Where a Codex rollout stands after the lines read so far.
        var rollout = CodexRollout()
        /// The modification time of a file left unread because it last changed
        /// before the first kept date. It is read once that time changes.
        var unreadSince: Date?
        /// The file last read; nil when the file system cannot say.
        var identity: LogFileIdentity?
        /// The Accounts whose log folders held the file.
        var homes: Set<String> = []
        /// A removed Account's share was taken out while the file could not be
        /// read again, so the share left is not what a read from the start
        /// gives: found again, the file is read anew.
        var partial = false

        /// Splits off a removed Account's share and the duplicate keys counted
        /// for it; the rest stays, as a deleted file's share does.
        mutating func takeOut(_ removed: Set<String>) -> FileState {
            var gone = FileState()
            gone.share = share.filter { removed.contains($0.key.account) }
            gone.claimedKeys = claimedKeys.filter { removed.contains($0.value) }
            share = share.filter { !removed.contains($0.key.account) }
            claimedKeys = claimedKeys.filter { !removed.contains($0.value) }
            partial = true
            return gone
        }
    }

    /// A ledger key with the quarter hour (UTC) in place of the date. Every time
    /// zone in use is a whole number of quarter hours off UTC, so a quarter hour
    /// never spans a local midnight and falls on one date in any zone: a share
    /// kept this way can be put on the dates of whatever zone comes next.
    struct ShareKey: Hashable {
        var account: String
        var quarterHour: Int
        var model: String
        var speed: String?
        var inferenceGeo: String?

        static func quarterHour(_ time: Date) -> Int {
            let quarters = (time.timeIntervalSince1970 / 900).rounded(.down)
            return Int(max(-1e15, min(1e15, quarters.isFinite ? quarters : 0)))
        }

        func ledgerKey(_ timeZone: TimeZone) -> LedgerKey {
            LedgerKey(account: account, day: ShareKey.day(quarterHour, timeZone), model: model, speed: speed, inferenceGeo: inferenceGeo)
        }

        static func day(_ quarterHour: Int, _ timeZone: TimeZone) -> LedgerDay {
            LedgerDay(Date(timeIntervalSince1970: Double(quarterHour) * 900), timeZone: timeZone)
        }
    }

    private var rows: [LedgerKey: TokenCounts] = [:]
    /// By the path the file was last found at.
    private var files: [String: FileState] = [:]
    /// Claude `message.id` + `requestId` pairs already counted, across all
    /// files, with the quarter hour each was counted in; a key goes when its date does.
    private var seenKeys: [String: Int] = [:]
    /// Where each Claude Account's `history.jsonl` was read to, by Account id.
    private var historyOffsets: [String: UInt64] = [:]
    private var prompts = ClaudePrompts()
    /// The zone `rows` hold dates in, and their first kept date.
    private var timeZone: TimeZone?
    private var firstKeptDay: LedgerDay?
    /// Accounts removed since the last update, by id (app-login spec 4.9).
    private var removed: Set<String> = []

    /// Takes a removed Account out of the ledger on the next update: every file
    /// on disk it holds a share of is read again with the Accounts left, so the
    /// ledger is the one read afresh without it. A deleted file loses only the
    /// removed Account's share; the rest stays until its dates leave the
    /// ledger. An Account merely left out of an update (a folder it could not
    /// read) is not removed: its share stays.
    func forget(_ account: String) {
        removed.insert(account)
    }

    func update(_ sources: [LedgerSource], environment: Environment) -> TokenLedger {
        let timeZone = environment.timeZone
        let rezoned = self.timeZone.map { $0.identifier != timeZone.identifier } ?? false
        if rezoned { firstKeptDay = nil }
        self.timeZone = timeZone
        let today = LedgerDay(environment.clock.now(), timeZone: timeZone)
        let firstDay = today.adding(days: -(TokenLedger.keptDays - 1))
        dropDays(before: firstDay)
        var pass = Pass(
            logs: LogFiles(files: environment.files), timeZone: timeZone, firstDay: firstDay,
            firstMoment: LedgerDay.calendar(timeZone).date(from: DateComponents(year: firstDay.year, month: firstDay.month, day: firstDay.day))!
        )
        let removed = self.removed
        self.removed = []
        for account in removed {
            // An Account made again at the same home starts its history afresh.
            prompts.forget(account)
            historyOffsets[account] = nil
        }
        let claude = sources.filter { $0.provider == .claude }
        pass.historyCutShort = Set(claude.filter { !readHistory($0, pass: pass) }.map(\.id))
        let found = findClaude(claude, pass: pass) + findCodex(sources.filter { $0.provider == .codex }, pass: pass)
        // A pool per file: the bytes read and the JSON parser's objects are
        // autoreleased, and this whole update is one job that may read
        // gigabytes, so without it every file read stays in memory until the end.
        for file in settle(found, rezoned: rezoned, removed: removed, pass: pass) {
            autoreleasepool { readNewLines(file, pass: pass) }
        }
        forgetFilesNotFound(Set(found.map(\.path)))
        return TokenLedger(today: today, rows: rows)
    }

    /// How much the reader holds, for tests of what it lets go.
    struct Bookkeeping: Equatable {
        var keys: Int
        var claimedKeys: Int
        var files: Int
    }

    func bookkeeping() -> Bookkeeping {
        Bookkeeping(keys: seenKeys.count, claimedKeys: files.values.reduce(0) { $0 + $1.claimedKeys.count }, files: files.count)
    }

    /// A log file one update's walks found, and how its lines are counted.
    struct FoundFile {
        var path: String
        var info: LogFileInfo
        /// The Accounts that reach the folder it is in.
        var homes: Set<String>
        var lines: Lines

        enum Lines {
            /// Owners: the Accounts sharing the folder; keeper: who gets a
            /// session in no history.
            case claude(owners: [String], keeper: String)
            case codex(accounts: [LedgerSource], keepers: [LedgerSource])

            /// What a line must hold for its counter to use it.
            var markers: [Data] {
                switch self {
                case .claude: TokenLedgerReader.usageMarker
                case .codex: TokenLedgerReader.codexMarkers
                }
            }
        }

        var name: String { (path as NSString).lastPathComponent }
    }

    /// What every file read in one update shares.
    struct Pass {
        var logs: LogFiles
        var timeZone: TimeZone
        var firstDay: LedgerDay
        /// Local midnight of `firstDay`: a file last changed before it holds nothing to keep.
        var firstMoment: Date
        let dates = LogDates()
        /// Claude Accounts whose `history.jsonl` this pass could not read to
        /// the end: a session there may be missing from the prompts so far.
        var historyCutShort: Set<String> = []
    }

    // MARK: Claude

    private func findClaude(_ accounts: [LedgerSource], pass: Pass) -> [FoundFile] {
        guard !accounts.isEmpty else { return [] }
        var found: [FoundFile] = []
        for folder in sharedFolders(accounts, subfolders: ["projects"], logs: pass.logs) {
            let owners = folder.accounts.map(\.id)
            // A session in no history (`claude -p`, the SDK) goes to the Account
            // whose own folder this is, else to the first Claude Account.
            let keeper = folder.accounts.first { pass.logs.files.symbolicLinkDestination(atPath: $0.home + "/projects") == nil }?.id ?? accounts[0].id
            for path in pass.logs.walk(folder.path, accepts: { $0.hasSuffix(".jsonl") }) {
                guard let info = pass.logs.info(atPath: path) else { continue }
                found.append(FoundFile(path: path, info: info, homes: Set(owners), lines: .claude(owners: owners, keeper: keeper)))
            }
        }
        return found
    }

    private func countClaude(_ line: Data, owners: [String], keeper: String, pass: Pass, state: inout FileState) {
        guard let entry = ClaudeLogLine(line, dates: pass.dates) else { return }
        let day = LedgerDay(entry.time, timeZone: pass.timeZone)
        guard day >= pass.firstDay else { return }
        let quarterHour = ShareKey.quarterHour(entry.time)
        let owner = owners.count == 1 ? owners[0] : prompts.home(of: entry.sessionID, at: entry.time, among: owners) ?? keeper
        if let key = entry.duplicateKey {
            guard seenKeys[key] == nil else {
                if state.claimedKeys[key] == nil { state.skippedKeys.insert(key) }
                return
            }
            seenKeys[key] = quarterHour
            state.claimedKeys[key] = owner
        }
        add(entry.counts, to: ShareKey(account: owner, quarterHour: quarterHour, model: entry.model, speed: entry.speed, inferenceGeo: entry.inferenceGeo), file: &state)
    }

    fileprivate static let usageMarker = [Data("\"usage\"".utf8)]

    /// Reads the prompts appended to an Account's `history.jsonl`. A file that
    /// got shorter is read again from the start. false when a read stopped
    /// short of the end.
    private func readHistory(_ account: LedgerSource, pass: Pass) -> Bool {
        let path = account.home + "/history.jsonl"
        guard let size = pass.logs.info(atPath: path)?.size else { return true }
        var offset = historyOffsets[account.id] ?? 0
        if size < offset {
            prompts.forget(account.id)
            offset = 0
        }
        guard size > offset else { return true }
        let read = pass.logs.forEachCompleteLine(atPath: path, from: offset) { line in
            guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let session = object["sessionId"] as? String,
                  let milliseconds = object["timestamp"] as? NSNumber else { return }
            prompts.add(session: session, at: Date(timeIntervalSince1970: milliseconds.doubleValue / 1000), home: account.id)
        }
        historyOffsets[account.id] = offset + UInt64(read.consumed)
        return read.reachedEnd
    }

    // MARK: Codex

    private func findCodex(_ accounts: [LedgerSource], pass: Pass) -> [FoundFile] {
        guard !accounts.isEmpty else { return [] }
        var found: [FoundFile] = []
        for folder in sharedFolders(accounts, subfolders: ["sessions", "archived_sessions"], logs: pass.logs) {
            // The Accounts that hold this folder as a folder of their own, not a link.
            let keepers = folder.accounts.filter { account in
                ["sessions", "archived_sessions"].contains { subfolder in
                    let path = account.home + "/" + subfolder
                    return pass.logs.files.symbolicLinkDestination(atPath: path) == nil
                        && pass.logs.files.resolvingSymlinks(inPath: path) == folder.path
                }
            }
            let isRollout = { (name: String) in name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") }
            for path in pass.logs.walk(folder.path, accepts: isRollout) {
                guard let info = pass.logs.info(atPath: path) else { continue }
                found.append(FoundFile(path: path, info: info, homes: Set(folder.accounts.map(\.id)), lines: .codex(accounts: accounts, keepers: keepers)))
            }
        }
        return found
    }

    private func countCodex(_ line: Data, accounts: [LedgerSource], keepers: [LedgerSource], pass: Pass, state: inout FileState) {
        guard let event = CodexLogLine(line, dates: pass.dates) else { return }
        switch event {
        case .sessionMeta(let creator):
            if state.rollout.account == nil {
                state.rollout.account = Self.codexOwner(creator: creator, accounts: accounts, keepers: keepers)
            }
        case .turnContext(let model):
            state.rollout.model = model
        case .tokenCount(let time, let total, let last):
            let counts = state.rollout.advance(total: total, last: last)
            let day = LedgerDay(time, timeZone: pass.timeZone)
            guard day >= pass.firstDay else { return }
            let account = state.rollout.account ?? Self.codexOwner(creator: nil, accounts: accounts, keepers: keepers)
            add(counts, to: ShareKey(account: account, quarterHour: ShareKey.quarterHour(time), model: state.rollout.model ?? CodexRollout.unknownModel), file: &state)
        }
    }

    fileprivate static let codexMarkers = ["\"session_meta\"", "\"turn_context\"", "\"token_count\""].map { Data($0.utf8) }

    /// The Account whose login made the rollout. When several homes hold that
    /// login, the one whose own folder the rollout is in, else the first of them.
    /// With no such login, the folder's own Account, else the first Codex Account.
    static func codexOwner(creator: String?, accounts: [LedgerSource], keepers: [LedgerSource]) -> String {
        let creators = creator.map { id in accounts.filter { $0.codexAccountID == id } } ?? []
        if let first = creators.first {
            return creators.first { candidate in keepers.contains { $0.id == candidate.id } }?.id ?? first.id
        }
        return keepers.first?.id ?? accounts[0].id
    }

    // MARK: Files

    /// A real folder the logs live in and the Accounts that reach it, in the
    /// user's order. Several Accounts can reach one folder through symlinks.
    struct SharedFolder {
        var path: String
        var accounts: [LedgerSource]
    }

    private func sharedFolders(_ accounts: [LedgerSource], subfolders: [String], logs: LogFiles) -> [SharedFolder] {
        var folders: [SharedFolder] = []
        for account in accounts {
            for subfolder in subfolders {
                let path = account.home + "/" + subfolder
                guard logs.files.isDirectory(atPath: path) else { continue }
                let real = logs.files.resolvingSymlinks(inPath: path)
                if let index = folders.firstIndex(where: { $0.path == real }) {
                    folders[index].accounts.append(account)
                } else {
                    folders.append(SharedFolder(path: real, accounts: [account]))
                }
            }
        }
        return folders
    }

    /// Decides, before any line is read, which earlier state each found file
    /// goes on from, and returns the files to read, one path per file (spec 4.14):
    /// - a file is its identity (device and inode): found at another path or
    ///   name it goes on, and found at several paths (hard links) it is read at
    ///   one, the path it was read at before when that is among them;
    /// - another file at a known path, a file rewritten shorter, or any file
    ///   whose identity is unknown takes the old share out and is read from the start;
    /// - a file gone from its path while a file of the same name is in the same
    ///   home's log folders was copied there and deleted: its share comes out,
    ///   since the copy counts its own, whether read before or now;
    /// - a state no found file takes is a deleted file, or one out of reach for
    ///   a while (an Account left out, a folder unreadable): its share stays, so
    ///   it is not counted again on return;
    /// - a found file whose state holds a removed Account's share, or a rollout
    ///   its login started, comes out and is read again with the Accounts left;
    /// - a state no found file takes loses only the removed Account's share
    ///   and the duplicate keys counted for it (app-login spec 4.9), and is
    ///   read anew if found again.
    /// Shares come out before anything is read. A duplicate key a removed share
    /// held is free again, and every found file that held it without counting
    /// it is read again from the start, so the first file to hold it in reading
    /// order counts it, as in a ledger read afresh.
    private func settle(_ found: [FoundFile], rezoned: Bool, removed: Set<String>, pass: Pass) -> [FoundFile] {
        var old = files
        var next: [String: FileState] = [:]
        var dropped: [FileState] = []

        var pathOfIdentity: [LogFileIdentity: String] = [:]
        for path in old.keys.sorted() {
            guard let identity = old[path]?.identity else { continue }
            if pathOfIdentity[identity] == nil {
                pathOfIdentity[identity] = path
            } else {
                // Two states for one file would count it twice.
                dropped.append(old.removeValue(forKey: path)!)
            }
        }

        let foundAt = Dictionary(grouping: found.filter { $0.info.identity != nil }) { $0.info.identity! }
        var read: [FoundFile] = []
        var placed: Set<LogFileIdentity> = []
        for file in found {
            guard let identity = file.info.identity else {
                read.append(file)
                continue
            }
            guard placed.insert(identity).inserted else { continue }
            let paths = foundAt[identity]!
            let before = pathOfIdentity[identity]
            let chosen = paths.first { $0.path == before } ?? file
            read.append(chosen)
            if let before, let state = old.removeValue(forKey: before) {
                if chosen.info.size < state.offset || state.partial {
                    dropped.append(state)
                } else {
                    next[chosen.path] = state
                }
            }
        }

        let foundPaths = Set(found.map(\.path))
        let homesByName = Dictionary(grouping: found, by: \.name).mapValues { $0.map(\.homes) }
        for (path, state) in old {
            let sameName = homesByName[(path as NSString).lastPathComponent] ?? []
            if foundPaths.contains(path) {
                dropped.append(state)
            } else if sameName.contains(where: { !$0.isDisjoint(with: state.homes) }), pass.logs.info(atPath: path) == nil {
                dropped.append(state)
            } else {
                next[path] = state
            }
        }

        let readPaths = Set(read.map(\.path))
        for (path, state) in next where state.share.keys.contains(where: { removed.contains($0.account) }) || state.rollout.account.map(removed.contains) == true {
            if readPaths.contains(path) {
                dropped.append(state)
                next[path] = nil
            } else {
                dropped.append(next[path]!.takeOut(removed))
            }
        }

        var freed = Set(dropped.flatMap(\.claimedKeys.keys))
        while !freed.isEmpty {
            var more: Set<String> = []
            for file in read {
                guard let state = next[file.path], !state.skippedKeys.isDisjoint(with: freed) else { continue }
                dropped.append(state)
                next[file.path] = nil
                more.formUnion(state.claimedKeys.keys)
            }
            freed = more
        }

        for state in dropped {
            if rezoned {
                for key in state.claimedKeys.keys { seenKeys[key] = nil }
            } else {
                remove(state)
            }
        }
        files = next
        if rezoned {
            // Kept by quarter hour, every share goes on the new dates as it
            // stands, with the Account it was first counted for.
            rows = [:]
            for state in next.values {
                for (key, counts) in state.share {
                    let row = key.ledgerKey(pass.timeZone)
                    rows[row, default: .zero] = rows[row, default: .zero] + counts
                }
            }
        }
        return read
    }

    /// Hands each complete line appended to `file` since the last read to its
    /// counter. A file shorter than where reading stopped was rewritten, and
    /// `settle` has already taken its share out.
    private func readNewLines(_ file: FoundFile, pass: Pass) {
        // A shared folder's sessions go to the Account whose history holds them;
        // with a history read short, they wait for a pass that reads it whole
        // rather than go to the keeper for good.
        if case .claude(let owners, _) = file.lines, owners.count > 1, !pass.historyCutShort.isDisjoint(with: owners) { return }
        let info = file.info
        var state = files[file.path] ?? FileState()
        if let unreadSince = state.unreadSince {
            guard info.modified != unreadSince else { return }
            state = FileState()
        }
        state.identity = info.identity
        state.homes = file.homes
        if state.offset == 0, let modified = info.modified, modified < pass.firstMoment {
            state.unreadSince = modified
            files[file.path] = state
            return
        }
        guard info.size > state.offset else {
            files[file.path] = state
            return
        }
        let read = pass.logs.forEachCompleteLine(atPath: file.path, from: state.offset, of: info.identity, containingAny: file.lines.markers) { line in
            switch file.lines {
            case .claude(let owners, let keeper): countClaude(line, owners: owners, keeper: keeper, pass: pass, state: &state)
            case .codex(let accounts, let keepers): countCodex(line, accounts: accounts, keepers: keepers, pass: pass, state: &state)
            }
        }
        state.offset += UInt64(read.consumed)
        files[file.path] = state
    }

    private func remove(_ state: FileState) {
        for (key, counts) in state.share { subtract(counts, from: key.ledgerKey(zone)) }
        for key in state.claimedKeys.keys { seenKeys[key] = nil }
    }

    /// Lets go of files not found this time once they add nothing kept. A
    /// deleted file's tokens stay until their dates leave the ledger.
    private func forgetFilesNotFound(_ found: Set<String>) {
        for (path, state) in files where state.share.isEmpty && !found.contains(path) {
            files[path] = nil
        }
    }

    private var zone: TimeZone { timeZone ?? TimeZone(identifier: "UTC")! }

    private func add(_ counts: TokenCounts, to key: ShareKey, file state: inout FileState) {
        let row = key.ledgerKey(zone)
        rows[row, default: .zero] = rows[row, default: .zero] + counts
        state.share[key, default: .zero] = state.share[key, default: .zero] + counts
    }

    private func subtract(_ counts: TokenCounts, from key: LedgerKey) {
        let left = rows[key, default: .zero] - counts
        rows[key] = left.isZero ? nil : left
    }

    private func dropDays(before firstDay: LedgerDay) {
        guard firstDay != firstKeptDay else { return }
        firstKeptDay = firstDay
        let zone = self.zone
        rows = rows.filter { $0.key.day >= firstDay }
        seenKeys = seenKeys.filter { ShareKey.day($0.value, zone) >= firstDay }
        for (path, state) in files {
            files[path]?.share = state.share.filter { ShareKey.day($0.key.quarterHour, zone) >= firstDay }
            files[path]?.claimedKeys = state.claimedKeys.filter { seenKeys[$0.key] != nil }
            files[path]?.skippedKeys = state.skippedKeys.filter { seenKeys[$0] != nil }
        }
    }
}

/// Timestamps in the logs: ISO 8601 with or without fractional seconds.
struct LogDates {
    private let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private let whole = Date.ISO8601FormatStyle()

    func date(_ text: String) -> Date? {
        (try? fractional.parse(text)) ?? (try? whole.parse(text))
    }
}
