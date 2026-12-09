import Foundation

/// Delegated Refresh (ADR 0002): an expired Claude login is refreshed by starting
/// Claude Code for a few seconds, the way it refreshes whenever it starts, into
/// the store it owns. The app only reads the result back; it writes no Claude
/// credential (ADR 0001).
///
/// Claude Code runs interactively on a pseudo-terminal in safe mode (no hooks,
/// plugins, MCP servers, skills or CLAUDE.md), in an empty folder of the app's
/// own, and is never sent a prompt, so nothing runs and no tokens are spent.
struct DelegatedRefresh {
    /// At most one attempt per home in this long, whatever its outcome: a login
    /// that needs a person would otherwise start Claude Code on every refresh.
    static let cooldown: TimeInterval = 30 * 60

    let environment: Environment
    var timing = DelegatedRefreshTiming()

    /// The credential read back once Claude Code has replaced `stale`, or nil when
    /// it did not (or may not run yet). Copies are never run. `mayAsk` is the
    /// engine's check that the Account is not hidden by now; it is asked last,
    /// right before Claude Code starts. An attempt it stops still counts toward
    /// the cooldown, since its start is on record already. A home being removed
    /// (`RenewalGate`) starts none: asked before the attempt is claimed, so the
    /// home refreshes as soon as a failed removal lets it go, and again with
    /// `mayAsk`, where only a removal begun in between costs the cooldown.
    func run(_ account: AccountSnapshot, replacing stale: ClaudeOAuth, mayAsk: () async -> Bool) async -> ClaudeOAuth? {
        guard !account.isCopy else { return nil }
        // Claude Code would send the refresh token a copy may hold; the record of
        // copies is checked again here, where nothing else stands before it.
        guard LoginCopies(environment: environment).allowsRefreshing(stale.refreshToken) else { return nil }
        let gate = RenewalGate.shared
        guard !gate.isClosed(account.home) else {
            environment.log.log("claude \(account.home): login expired; not refreshed while the Account is being removed")
            return nil
        }
        let attempts = DelegatedRefreshAttempts(environment: environment)
        // Claimed before Claude Code starts, so an attempt that never finishes still counts.
        guard let attempt = attempts.claim(home: account.home, cooldown: Self.cooldown) else { return nil }

        guard let binary = findClaude() else {
            attempts.record(attempt, outcome: "no claude command")
            environment.log.log("claude \(account.home): login expired and no claude command to refresh it with")
            return nil
        }
        let probe = environment.stateDirectory + "/claude-probe"
        let request = TerminalRequest(
            executable: binary,
            arguments: ["--safe-mode"],
            environment: claudeEnvironment(account),
            currentDirectory: probe
        )

        let renewed = { () async -> ClaudeOAuth? in
            guard case .found(let oauth) = await ClaudeCredentialStore(environment: environment).lookup(home: account.home),
                  oauth.isValid(at: environment.clock.now()), oauth.accessToken != stale.accessToken else { return nil }
            return oauth
        }
        let outcome: (ok: Bool, reached: String)
        do {
            try environment.files.createDirectory(atPath: probe)
            guard await mayAsk() else {
                attempts.record(attempt, outcome: "hidden before start")
                return nil
            }
            guard gate.enter(account.home) else {
                attempts.record(attempt, outcome: "removing before start")
                return nil
            }
            // Left once Claude Code is stopped: nothing can write the login after that.
            defer { gate.leave(account.home) }
            let session = try environment.terminals.start(request)
            outcome = await drive(session, renewed: { await renewed() != nil })
        } catch {
            outcome = (false, "could not start (\(error))")
        }
        attempts.record(attempt, outcome: outcome.ok ? "refreshed" : outcome.reached)
        guard outcome.ok, let oauth = await renewed() else {
            environment.log.log("claude \(account.home): login expired; Claude Code did not refresh it (\(outcome.reached))")
            return nil
        }
        environment.log.log("claude \(account.home): login expired; Claude Code refreshed it")
        return oauth
    }

    /// Runs Claude Code until the refreshed credential reads back (plus `linger`)
    /// or the deadline passes, then stops it. The credential is checked every
    /// `check` seconds from the start, since Claude Code may refresh while it
    /// boots, before any key is typed. Every wait is measured in uptime, so the
    /// wall clock set back meanwhile does not keep Claude Code running.
    private func drive(_ session: any TerminalSession, renewed: () async -> Bool) async -> (ok: Bool, reached: String) {
        let clock = environment.clock
        var keys = DelegatedRefreshKeys(timing: timing)
        var raw = Data()
        let start = clock.uptime()
        var lastOutput = start
        var nextCheck = start
        var doneAt: TimeInterval?
        var ok = false
        var exited = false
        while clock.uptime() - start < timing.deadline {
            let read = await session.read(waiting: timing.poll)
            let now = clock.uptime()
            switch read {
            case .output(let data):
                raw.append(data)
                if raw.count > 8000 { raw = raw.suffix(4000) }
                lastOutput = now
            case .quiet:
                break
            case .exited:
                exited = true
            }
            if exited { break }
            if let doneAt {
                if now >= doneAt { break }
                continue
            }
            if now >= nextCheck {
                nextCheck = now + timing.check
                if await renewed() {
                    ok = true
                    doneAt = now + timing.linger
                    continue
                }
            }
            let typed = keys.next(
                DelegatedRefreshKeys.screen(raw.suffix(4000)),
                elapsed: now - start,
                quiet: now - lastOutput >= timing.quiet
            )
            if !typed.isEmpty { await session.write(Data(typed.utf8)) }
        }
        await session.stop(grace: timing.stop)
        if !ok { ok = await renewed() }
        return (ok, exited ? "exited by itself at \(keys.phase.rawValue)" : keys.phase.rawValue)
    }

    /// The first `claude` in ~/.local/bin, then PATH, then the two Homebrew
    /// prefixes. A login item gets no shell PATH, so the places Claude Code
    /// installs itself are searched as well.
    func findClaude() -> String? {
        let path = (environment.variables["PATH"] ?? "").split(separator: ":").map(String.init)
        let folders = [environment.homeDirectory + "/.local/bin"] + path + ["/opt/homebrew/bin", "/usr/local/bin"]
        return folders.lazy.map { $0 + "/claude" }.first { environment.files.isExecutableFile(atPath: $0) }
    }

    /// The app's environment without what a Claude Code session sets for its
    /// children, so a refresh from inside one does not start a nested session.
    /// CLAUDE_CONFIG_DIR names any home but ~/.claude exactly as written, because
    /// Claude Code names its Keychain item from that spelling. The auto-updater and
    /// claude.ai connectors are off: neither touches the credential, and both
    /// would outlive the few seconds Claude Code is given.
    func claudeEnvironment(_ account: AccountSnapshot) -> [String: String] {
        var variables = environment.variables.filter { key, _ in
            key != "CLAUDECODE" && key != "CLAUDE_CONFIG_DIR" && !key.hasPrefix("CLAUDE_CODE_")
        }
        if account.home != environment.homeDirectory + "/.claude" { variables["CLAUDE_CONFIG_DIR"] = account.home }
        variables["TERM"] = "xterm-256color"
        variables["DISABLE_AUTOUPDATER"] = "1"
        variables["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false"
        return variables
    }
}

/// How long each step waits, in seconds.
///
/// `boot` is how long Claude Code gets to put up the trust question before it
/// is taken as not coming; typing into the question by mistake answers it
/// "No, exit". `quiet` is how long the screen must stop changing before a key is
/// sent, so keys land on the screen that was read. `linger` is how long Claude
/// Code keeps running after the refreshed credential reads back, for whatever it
/// writes after the credential itself.
struct DelegatedRefreshTiming {
    var boot: Double = 6
    var quiet: Double = 0.8
    var settle: Double = 2
    var check: Double = 1
    var linger: Double = 2
    var deadline: Double = 40
    var stop: Double = 3
    var poll: Double = 0.2

    /// The latest a run lets its home go (`RenewalGate.leave`), counted from
    /// when it entered: the drive's last turn starts before `deadline`, then
    /// waits up to `poll` for output and a credential read; `stop` waits
    /// `stop` after the polite signal and again after the kill, in steps no
    /// longer than `poll`; one more credential read follows. A credential
    /// read is bounded by the live Keychain read's longest.
    var latestEnd: Double {
        let read = SecurityCLIKeychain.longestRead
        return deadline + (poll + read) + 2 * (stop + poll) + read
    }
}

/// What to type at the screen Claude Code shows.
///
/// The folder-trust question is answered once, and only while Claude Code is
/// starting: its text can linger in what was read, and answering it again would
/// type into the main screen. The probe folder is the app's own and holds
/// nothing, which is what makes trusting it safe.
struct DelegatedRefreshKeys {
    enum Phase: String { case starting, trusted, typed, asked }

    static let trustQuestion = "Itrustthisfolder"
    static let pointer = "\u{276F}"
    static let down = "\u{1b}[B"
    static let enter = "\r"
    static let status = "/status"
    static let moves = 3

    let timing: DelegatedRefreshTiming
    var phase = Phase.starting
    var moved = 0
    var since = 0.0

    init(timing: DelegatedRefreshTiming) { self.timing = timing }

    /// What an Ink interface draws with besides text (CSI and OSC sequences,
    /// charset selection, keypad modes).
    private static let escapes = try! NSRegularExpression(
        pattern: "\\x1b\\[[0-9;?<>=]*[ -/]*[@-~]|\\x1b\\][^\\x07\\x1b]*(?:\\x07|\\x1b\\\\)|\\x1b[()][A-Z0-9]|\\x1b[=>78]"
    )

    /// The text on screen without escape sequences or spaces: the interface
    /// places words with cursor moves rather than spaces.
    static func screen(_ raw: Data) -> String {
        let text = String(decoding: raw, as: UTF8.self)
        let plain = escapes.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        return plain.replacingOccurrences(of: " ", with: "")
    }

    mutating func next(_ shown: String, elapsed: Double, quiet: Bool) -> String {
        guard quiet else { return "" }
        if phase == .starting, shown.contains(Self.trustQuestion) {
            let yes = shown.range(of: Self.pointer + "Yes", options: .backwards)?.lowerBound
            let no = shown.range(of: Self.pointer + "No", options: .backwards)?.lowerBound
            if let yes, no.map({ yes > $0 }) ?? true {
                phase = .trusted
                since = elapsed
                return Self.enter
            }
            guard moved < Self.moves else { return "" }
            moved += 1
            return Self.down
        }
        // A blank screen is a Claude Code still starting, however long it has been
        // quiet: keys typed then would wait for whatever it shows first, which may
        // be the trust question.
        let ready = (phase == .starting && elapsed >= timing.boot && !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (phase == .trusted && elapsed - since >= timing.settle)
        if ready {
            // Typed before Enter, never together: the command menu has to open on
            // the text first or Enter submits nothing.
            phase = .typed
            return Self.status
        }
        if phase == .typed {
            phase = .asked
            return Self.enter
        }
        return ""
    }
}

/// `delegated-refresh.json` in the app's state folder: each home's last attempt,
/// `{ "<home>": { "at": <seconds since 1970>, "uptime": <WallClock.uptime>, "outcome": "..." } }`,
/// an entry to a line (`KeyedRecords`).
///
/// An attempt is on disk before Claude Code starts, and one that cannot be
/// written (or a record that cannot be read) does not start it, so the app
/// started again still knows of every attempt. The uptime decides within one
/// boot, so the wall clock set back does not start Claude Code twice within the
/// cooldown. Its lock works within one process; between processes the limit
/// rests on only the run holding the state folder's lock starting Claude Code:
/// a run that cannot take it starts none (`SecondLaunch.holdStateFolder`).
struct DelegatedRefreshAttempts {
    struct Attempt {
        let home: String
        let at: Date
        let uptime: TimeInterval
    }

    let environment: Environment
    /// One check-and-record at a time within the process: Accounts are refreshed concurrently.
    private static let lock = NSLock()

    var path: String { environment.stateDirectory + "/delegated-refresh.json" }

    /// A new attempt, recorded as started, or nil while the home's last one is
    /// less than `cooldown` old or the attempt cannot be recorded.
    func claim(home: String, cooldown: TimeInterval) -> Attempt? {
        Self.lock.withLock {
            let uptime = environment.clock.uptime()
            let now = environment.clock.now()
            do {
                var entries = try load()
                if let last = entries[home].flatMap({ Self.startUptime($0, uptime: uptime, now: now) }), uptime - last < cooldown { return nil }
                let attempt = Attempt(home: home, at: now, uptime: uptime)
                entries[home] = Self.entry(attempt, outcome: "started")
                try KeyedRecords.write(entries, to: path, files: environment.files)
                return attempt
            } catch {
                environment.log.log("claude \(home): could not record the refresh attempt (\(error)); not starting Claude Code")
                return nil
            }
        }
    }

    /// When the home's last recorded attempt started, by the wall clock.
    func last(home: String) -> Date? {
        Self.lock.withLock {
            ((try? load())?[home]?["at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        }
    }

    /// The attempt's outcome. Its start is on disk already, so one that cannot be
    /// written loses the outcome only.
    func record(_ attempt: Attempt, outcome: String) {
        Self.lock.withLock {
            do {
                var entries = try load()
                entries[attempt.home] = Self.entry(attempt, outcome: outcome)
                try KeyedRecords.write(entries, to: path, files: environment.files)
            } catch {
                environment.log.log("claude \(attempt.home): could not record how the refresh attempt ended (\(error))")
            }
        }
    }

    /// When a recorded attempt started, in this boot's uptime. An uptime past
    /// today's means the Mac restarted since, so at least today's uptime has gone
    /// by; a wall time in the future (the clock set back since) counts as just
    /// now. Either way the wait left is never longer than the cooldown.
    private static func startUptime(_ entry: [String: Any], uptime: TimeInterval, now: Date) -> TimeInterval? {
        let then = (entry["uptime"] as? NSNumber)?.doubleValue
        if let then, then <= uptime { return then }
        guard let at = (entry["at"] as? NSNumber)?.doubleValue else { return nil }
        var ago = max(0, now.timeIntervalSince1970 - at)
        if then != nil { ago = max(ago, uptime) }
        return uptime - ago
    }

    private static func entry(_ attempt: Attempt, outcome: String) -> [String: Any] {
        ["at": attempt.at.timeIntervalSince1970, "uptime": attempt.uptime, "outcome": outcome]
    }

    private func load() throws -> [String: [String: Any]] {
        try KeyedRecords.read(path, files: environment.files).compactMapValues { $0 as? [String: Any] }
    }
}
