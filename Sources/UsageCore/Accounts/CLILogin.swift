import Darwin
import Foundation

/// A terminal session that can say how its program exited. Kept apart from
/// `TerminalSession`: only the CLI login needs the exit code.
public protocol TerminalExitStatus: Sendable {
    /// The exit code once the program has exited (within `seconds` after its
    /// terminal closed), or nil when it did not or a signal ended it.
    func exitStatus(within seconds: Double) async -> Int32?
}

extension PTYSession: TerminalExitStatus {
    /// Reaps the program itself; `stop` afterwards still ends anything it left
    /// running in its process group and closes the terminal. Gives up with nil
    /// when the task is cancelled.
    public func exitStatus(within seconds: Double) async -> Int32? {
        let pid = processIdentifier
        let cancelled = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    // Uptime, so a wall clock set back during the wait does not stretch it.
                    let budget = UInt64(min(max(seconds, 0), 3600) * 1_000_000_000)
                    let deadline = DispatchTime.now().uptimeNanoseconds + budget
                    var status: Int32 = 0
                    while true {
                        let result = waitpid(pid, &status, WNOHANG)
                        if result == pid { break }
                        if result < 0 || cancelled.isSet || DispatchTime.now().uptimeNanoseconds >= deadline {
                            return continuation.resume(returning: nil)
                        }
                        usleep(20_000)
                    }
                    // WIFEXITED / WEXITSTATUS, which Swift does not import.
                    let exitedNormally = status & 0x7f == 0
                    continuation.resume(returning: exitedNormally ? (status >> 8) & 0xff : nil)
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }
}

/// Writes the codes the screen sent beside the login's reading loop, one at a
/// time: a CLI that reads no input must not hold up 취소 or the time limit.
private final class InputWriter: @unchecked Sendable {
    private let session: any TerminalSession
    private let lock = NSLock()
    private var writing: Task<Void, Never>?
    private var busy = false

    init(session: any TerminalSession) {
        self.session = session
    }

    /// Takes the next input only once the last one is written, and says when
    /// it is.
    func write(_ take: () -> Data?, written: @escaping @Sendable () -> Void) {
        lock.withLock {
            guard !busy, let input = take() else { return }
            busy = true
            let session = session
            writing = Task {
                await session.write(input)
                self.lock.withLock { self.busy = false }
                written()
            }
        }
    }

    /// Stops the program, then waits for a write still under way: stopping
    /// is what lets a write the program never reads return. True when the
    /// program's group was seen to end.
    @discardableResult
    func stop() async -> Bool {
        let ended = await session.stop(grace: 2)
        let last = lock.withLock { writing }
        await last?.value
        return ended
    }
}

/// The folders a login runs in now. A cancelled login ends its CLI's group
/// after the screen has gone; a new CLI in the same folder starts only after.
final class FolderLogins: @unchecked Sendable {
    static let shared = FolderLogins()
    private let lock = NSLock()
    /// Each held folder's name and its real path when taken: a link at the
    /// name may be pointed elsewhere while the login runs.
    private var busy: [String: String] = [:]

    /// Waits for the folder to be free and takes it; false when cancelled first.
    func enter(_ home: String, real: String) async -> Bool {
        while true {
            let taken = lock.withLock {
                guard busy[home] == nil else { return false }
                busy[home] = real
                return true
            }
            if taken { return true }
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func leave(_ home: String) {
        lock.withLock { _ = busy.removeValue(forKey: home) }
    }

    /// How often a group not seen to end is asked about again.
    static let groupRecheck: Double = 1

    /// Lets the folder go only once `session`'s group is seen to have ended:
    /// until then a new login in it waits, and its Account is not removed.
    func leave(_ home: String, after session: any TerminalSession) {
        Task.detached {
            while await !session.groupHasEnded() {
                try? await Task.sleep(nanoseconds: UInt64(Self.groupRecheck * 1_000_000_000))
            }
            self.leave(home)
        }
    }

    /// Runs `body` with the folders held now, each as named when taken and
    /// as its real path was then. No login takes a folder while it runs, so
    /// what it checks stays true through it.
    func whileHeld<T>(_ body: ([String]) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(Array(busy.keys) + Array(busy.values))
    }
}

/// One answer for a continuation that work and a cancel race to give.
private final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var answer: T??

    func wait(_ continuation: CheckedContinuation<T?, Never>) {
        let ready: T?? = lock.withLock {
            if answer == nil { self.continuation = continuation }
            return answer
        }
        if let ready { continuation.resume(returning: ready) }
    }

    func give(_ value: T?) {
        let waiting: CheckedContinuation<T?, Never>? = lock.withLock {
            guard answer == nil else { return nil }
            answer = .some(value)
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: value)
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// How the CLI signs in: through a browser on this Mac, or with a one-time
/// code entered on another device (Codex only, `codex login --device-auth`).
public enum LoginMethod: Equatable, Sendable {
    case browser
    case deviceCode
}

public enum CLILoginOutcome: Equatable, Sendable {
    /// Exit code 0 and a login in the folder.
    case loggedIn
    case cancelled
    /// No `claude`/`codex` where the search looks (spec 4.3).
    case commandMissing
    /// What the sheet shows.
    case failed(String)
}

/// Logs an Account in with its Provider's own CLI on a pseudo-terminal
/// (spec 4.10): `claude auth login` or `codex login`, with the Account's folder
/// as `CLAUDE_CONFIG_DIR`/`CODEX_HOME` unless it is the Default Account. The
/// CLI writes the login; the app only checks that one is there (ADR 0001).
public struct CLILogin: Sendable {
    /// Long enough for a browser sign-in with a second factor; the sheet's 취소
    /// ends it sooner.
    public static let deadline: TimeInterval = 15 * 60
    static let poll: Double = 0.25
    /// How long a CLI that closed its terminal gets to exit, within `deadline`.
    static let exitWait: Double = 5

    /// Exit code 0 but no login in the folder.
    public static let noClaudeLogin = "로그인 정보가 저장되지 않았어요"
    public static let timedOut = "시간이 초과돼 로그인을 중단했어요"
    /// Codex may be set to keep its login in the system keyring, where this app
    /// cannot read it (it reads only `auth.json`).
    public static let noCodexAuthFile = "auth.json이 만들어지지 않았어요. Codex가 로그인 정보를 키체인에 두도록 설정돼 있으면 이 앱에서 인식할 수 없어요."

    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    /// The first `claude` or `codex` in ~/.local/bin, then PATH, then the two
    /// Homebrew prefixes: the order Delegated Refresh looks for `claude` in
    /// (spec 4.3). A login item gets no shell PATH.
    public func findCommand(_ provider: Provider) -> String? {
        searchPath.lazy.map { $0 + "/" + provider.rawValue }.first { environment.files.isExecutableFile(atPath: $0) }
    }

    private var searchPath: [String] {
        let path = (environment.variables["PATH"] ?? "").split(separator: ":").map(String.init)
        return [environment.homeDirectory + "/.local/bin"] + path + ["/opt/homebrew/bin", "/usr/local/bin"]
    }

    /// Runs the login until the CLI exits, the task is cancelled (the login
    /// screen's X), or `deadline` passes. Cancelling stops the CLI; the run
    /// itself removes nothing (a new Account's folder is `NewAccountFolder`'s
    /// to judge once the run has returned). `conversation` hears the CLI's output and carries the code typed
    /// on the screen to it; neither is logged. A run in a folder another run
    /// still holds starts its CLI only once that one's group has ended.
    /// `newAccount`: a new Account's CLI never starts in a folder holding a
    /// login of either service, which Codex's CLI would drop as it starts. The
    /// folder is looked at once the run before is gone, just before the start,
    /// so a login written meanwhile (by that run, or anything else) is seen.
    /// `accounts` gives the Accounts listed at that look: a folder that is one
    /// of them under any name is refused as well.
    public func run(_ provider: Provider, home: String, method: LoginMethod = .browser, newAccount: Bool = false,
                    accounts: @escaping @Sendable () async -> [AccountSnapshot] = { [] },
                    conversation: LoginConversation? = nil) async -> CLILoginOutcome {
        await run(provider, home: home, method: method, newAccount: newAccount, accounts: accounts, conversation: conversation,
                  mayStart: { nil }, record: StopRecord())
    }

    /// How a run ended, whether its CLI's group is known to be gone (a run
    /// that started no CLI has none left), and the CLI's exit code when one
    /// was read: none for a run cancelled before or while its CLI ran.
    struct Ended: Sendable {
        let outcome: CLILoginOutcome
        let groupEnded: Bool
        let exitStatus: Int32?

        init(outcome: CLILoginOutcome, groupEnded: Bool = true, exitStatus: Int32? = nil) {
            self.outcome = outcome
            self.groupEnded = groupEnded
            self.exitStatus = exitStatus
        }
    }

    /// `run` for a new Account's flow, or with `newAccount` false for
    /// "다시 로그인"'s runs (`ReloginRuns`). `mayStart` is asked last, with
    /// nothing awaited between it and the CLI's start: a refusal starts no CLI
    /// and ends the run as `.failed` with it.
    func run(_ provider: Provider, home: String, method: LoginMethod, newAccount: Bool = true,
             accounts: @escaping @Sendable () async -> [AccountSnapshot],
             conversation: LoginConversation?, mayStart: @Sendable () -> String?) async -> Ended {
        let record = StopRecord()
        let outcome = await run(provider, home: home, method: method, newAccount: newAccount, accounts: accounts, conversation: conversation,
                                mayStart: mayStart, record: record)
        return Ended(outcome: outcome, groupEnded: record.groupEnded, exitStatus: record.exitStatus)
    }

    final class StopRecord: @unchecked Sendable {
        var groupEnded = true
        var exitStatus: Int32?
        var session: (any TerminalSession)?
    }

    private func run(_ provider: Provider, home: String, method: LoginMethod, newAccount: Bool,
                     accounts: @escaping @Sendable () async -> [AccountSnapshot],
                     conversation: LoginConversation?, mayStart: @Sendable () -> String?, record: StopRecord) async -> CLILoginOutcome {
        guard let command = findCommand(provider) else { return .commandMissing }
        guard await FolderLogins.shared.enter(home, real: environment.files.resolvingSymlinks(inPath: home)) else { return .cancelled }
        // Every return below comes after the CLI's group was told to end. A
        // group seen to end lets the folder go at once; one not seen to end
        // keeps it held, past this return, until a later look sees it gone.
        defer {
            if !record.groupEnded, let session = record.session {
                FolderLogins.shared.leave(home, after: session)
            } else {
                FolderLogins.shared.leave(home)
            }
        }
        if newAccount {
            let creation = AccountCreation(environment: environment)
            guard let refusal = await Self.unlessCancelled({ await creation.loginRefusal(inFolder: home, accounts: accounts) }) else { return .cancelled }
            if let refusal {
                environment.log.log("\(provider.rawValue) \(home): the folder holds a login already, nothing started")
                return .failed(refusal)
            }
        }
        // The X may come before the CLI starts, and Codex's CLI drops the
        // folder's login as soon as it starts: a cancelled login starts nothing.
        if Task.isCancelled { return .cancelled }
        if let refusal = mayStart() {
            environment.log.log("\(provider.rawValue) \(home): the flow refused the start, nothing started")
            return .failed(refusal)
        }
        let session: any TerminalSession
        do {
            session = try environment.terminals.start(request(provider, home: home, command: command, method: method))
        } catch {
            environment.log.log("\(provider.rawValue) \(home): login could not start (\(error))")
            return .failed(provider.rawValue + "를 실행하지 못했어요")
        }
        record.session = session
        // Its stop takes it off the list.
        if let live = session as? PTYSession { LiveGroups.shared.add(live.processIdentifier) }
        // Uptime, so setting the wall clock back during a login does not
        // stretch the limit.
        let start = environment.clock.uptime()
        let writer = InputWriter(session: session)
        reading: while true {
            if Task.isCancelled {
                // A CLI that exited before the cancel was seen may have logged
                // in (a switch on its last output): its exit code is kept for
                // the flow to judge. One still running has none.
                record.exitStatus = await (session as? any TerminalExitStatus)?.exitStatus(within: 0)
                record.groupEnded = await writer.stop()
                return .cancelled
            }
            if environment.clock.uptime() - start >= Self.deadline {
                record.groupEnded = await writer.stop()
                environment.log.log("\(provider.rawValue) \(home): login still waiting after \(Int(Self.deadline)) s, stopped")
                return .failed(Self.timedOut)
            }
            // Read on every turn even with no one listening: a CLI blocked
            // writing to a full terminal never finishes.
            switch await session.read(waiting: Self.poll) {
            case .exited: break reading
            case .output(let data): conversation?.received(data)
            case .quiet: break
            }
            if let conversation { writer.write({ conversation.takeInput() }, written: { conversation.written() }) }
        }
        // A CLI can close its terminal and keep running: the wait for its exit
        // code stays within what the limit has left, and 취소 still ends it.
        let left = Self.deadline - (environment.clock.uptime() - start)
        let status = await (session as? any TerminalExitStatus)?.exitStatus(within: min(Self.exitWait, max(left, 0)))
        record.exitStatus = status
        // Read before the group is ended: that may outlast the limit for a CLI
        // that had already exited.
        let answered = environment.clock.uptime()
        record.groupEnded = await writer.stop()
        if Task.isCancelled { return .cancelled }
        guard status == 0 else {
            // No exit code by the end of the limit: the limit stopped it.
            if status == nil, answered - start >= Self.deadline {
                environment.log.log("\(provider.rawValue) \(home): login still waiting after \(Int(Self.deadline)) s, stopped")
                return .failed(Self.timedOut)
            }
            environment.log.log("\(provider.rawValue) \(home): login exited \(status.map(String.init) ?? "abnormally")")
            return .failed(Self.failure(status: status, progress: conversation?.progress, method: method))
        }
        // The check may wait on the Keychain for seconds: the X does not.
        let environment = environment
        guard let found = await Self.unlessCancelled({ await AccountLogins.confirmsLogin(provider, home: home, environment: environment) }) else {
            return .cancelled
        }
        guard found else {
            environment.log.log("\(provider.rawValue) \(home): login exited 0 but left no login")
            let noFile = provider == .codex && Self.isMissing(home + "/auth.json", files: environment.files)
            // The X during the check still ends the login as a cancel.
            if Task.isCancelled { return .cancelled }
            return .failed(noFile ? Self.noCodexAuthFile : Self.noClaudeLogin)
        }
        if Task.isCancelled { return .cancelled }
        return .loggedIn
    }

    /// What the screen says when the CLI exits without a login. A device-code
    /// run tells a server that takes no device codes, and the CLI's own
    /// 15-minute limit, by what it printed.
    static func failure(status: Int32?, progress: LoginProgress?, method: LoginMethod) -> String {
        if method == .deviceCode, let progress {
            if progress.deviceCodeRefused { return LoginScreen.deviceCodeUnavailable }
            if progress.deviceCodeTimedOut { return timedOut }
        }
        return "로그인하지 못했어요" + (status.map { " (종료 코드 \($0))" } ?? "")
    }

    /// `work`'s result, or nil as soon as the task is cancelled; the work then
    /// goes on unheard.
    static func unlessCancelled<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T? {
        let answer = FirstAnswer<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation)
                Task { answer.give(await work()) }
            }
        } onCancel: {
            answer.give(nil)
        }
    }

    /// Only "no such file" counts as missing: an auth.json the app may not read
    /// (a folder it cannot search, a file it cannot open) is there, so the
    /// keyring is not why there is no login (spec 4.14).
    static func isMissing(_ path: String, files: any FileSystem) -> Bool {
        do {
            _ = try files.contents(atPath: path)
            return false
        } catch let error as CocoaError {
            return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
        } catch let error as POSIXError {
            return error.code == .ENOENT
        } catch {
            return false
        }
    }

    /// The app's environment without what names another home or a running
    /// Claude Code session, plus the Account's folder for any but the Default
    /// Account. The command's own folder leads PATH: a CLI installed as a script
    /// (`#!/usr/bin/env node`) needs its interpreter, and a login item has no
    /// shell PATH to find it on.
    func request(_ provider: Provider, home: String, command: String, method: LoginMethod = .browser) -> TerminalRequest {
        var variables = environment.variables.filter { key, _ in
            key != "CLAUDECODE" && key != "CLAUDE_CONFIG_DIR" && !key.hasPrefix("CLAUDE_CODE_") && key != "CODEX_HOME"
        }
        let isDefault = home == environment.homeDirectory + "/." + provider.rawValue
        let arguments: [String]
        switch provider {
        case .claude:
            arguments = ["auth", "login"]
            if !isDefault { variables["CLAUDE_CONFIG_DIR"] = home }
        case .codex:
            arguments = method == .deviceCode ? ["login", "--device-auth"] : ["login"]
            if !isDefault { variables["CODEX_HOME"] = home }
        }
        let path = (environment.variables["PATH"] ?? "").split(separator: ":").map(String.init)
        var folders: [String] = []
        for folder in [(command as NSString).deletingLastPathComponent] + path + ["/opt/homebrew/bin", "/usr/local/bin"] where !folders.contains(folder) {
            folders.append(folder)
        }
        variables["PATH"] = folders.joined(separator: ":")
        variables["TERM"] = "xterm-256color"
        return TerminalRequest(executable: command, arguments: arguments, environment: variables, currentDirectory: environment.homeDirectory)
    }
}


/// What the login screen learns from the CLI's terminal.
public struct LoginProgress: Equatable, Sendable {
    /// The first https link the CLI wrote: the sign-in page to copy or open.
    public var link: String?
    /// The CLI asked for the code again after the last one sent.
    public var asksCodeAgain: Bool
    /// A code went, or waits to be written, and the CLI has not asked again:
    /// no other code goes until it does.
    public var waitsForAnswer: Bool
    /// The one-time code a device-code run printed, for another device.
    public var deviceCode: String?
    /// The CLI said the server takes no device codes.
    public var deviceCodeRefused: Bool
    /// The CLI gave up waiting for the code to be entered.
    public var deviceCodeTimedOut: Bool

    public init(link: String? = nil, asksCodeAgain: Bool = false, waitsForAnswer: Bool = false,
                deviceCode: String? = nil, deviceCodeRefused: Bool = false, deviceCodeTimedOut: Bool = false) {
        self.link = link
        self.asksCodeAgain = asksCodeAgain
        self.waitsForAnswer = waitsForAnswer
        self.deviceCode = deviceCode
        self.deviceCodeRefused = deviceCodeRefused
        self.deviceCodeTimedOut = deviceCodeTimedOut
    }
}

/// Reads a login CLI's terminal output as it arrives, in pieces cut anywhere:
/// escape sequences (colours, cursor moves, OSC 8 hyperlinks) are dropped, the
/// first whole https link in the order written is kept, and the code prompt is
/// watched for. Each byte is looked at once as it comes, so where the pieces
/// are cut changes nothing, and it holds at most a link's worth of output.
public struct LoginOutputReader: Equatable, Sendable {
    /// A link, plain or in a hyperlink, longer than this cannot be kept whole
    /// and is not taken: opening the front of it would open the wrong page.
    static let linkLimit = 8_192
    static let codePrompt = Array("Paste code here".utf8)
    static let https = Array("https://".utf8)

    private enum Mode: Equatable, Sendable {
        case text, escape, csi, osc, oscEscape, string, stringEscape
    }

    public private(set) var link: String?
    public private(set) var asksCodeAgain = false
    /// What a device-code run printed under "Enter this one-time code".
    public private(set) var deviceCode: String?
    public private(set) var deviceCodeRefused = false
    public private(set) var deviceCodeTimedOut = false
    private var deviceCodeRead = DeviceCodeRead.looking
    /// The last visible bytes, to see the device-code texts.
    private var phraseWindow: [UInt8] = []
    private var mode = Mode.text
    /// The last visible bytes outside a link, to see "https://" begin.
    private var recent: [UInt8] = []
    /// A plain link being read, from its "https://" up to the byte that ends it.
    private var plain: [UInt8] = []
    private var inPlain = false
    private var plainTooLong = false
    /// Where in an OSC sequence (`8;params;URI`) the reader is.
    private enum OSCPart: Equatable, Sendable { case command, params, uri, other }
    private var oscPart = OSCPart.other
    private var oscCommand: [UInt8] = []
    /// The URI of the hyperlink being read; only it counts toward `linkLimit`.
    private var hyperlink: [UInt8] = []
    private var hyperlinkTooLong = false
    /// A hyperlink that ended while an earlier plain link was still being
    /// read: it is the link if that one turns out not to be.
    private var laterLink: String?
    private var hasSentCode = false
    /// A prompt is on the screen that no code has gone to yet.
    private var promptUnanswered = false
    /// The prompt the last code answers has been seen. A code may go before
    /// the CLI first asks: then the first prompt after it is that ask, not an
    /// ask again.
    private var answersPrompt = false
    /// A line ended after that prompt: the echo, and any redraw of the prompt
    /// with it, comes before; a prompt after it is an ask again.
    private var answerEnded = false
    private var promptWindow: [UInt8] = []

    public init() {}

    var bufferedBytes: Int { recent.count + plain.count + hyperlink.count + promptWindow.count + phraseWindow.count + deviceCodeRead.bufferedBytes }

    /// A code went and the CLI has not asked for one again.
    public var waitsForAnswer: Bool { hasSentCode && !asksCodeAgain }

    public mutating func read(_ data: Data) {
        for byte in data { take(byte) }
    }

    /// A code went to the CLI: from here a prompt is an ask for it again, and
    /// no link is read any more (the code itself may be a link).
    public mutating func codeSent() {
        if link == nil { link = laterLink }
        laterLink = nil
        inPlain = false
        plain = []
        recent = []
        hasSentCode = true
        answersPrompt = promptUnanswered
        promptUnanswered = false
        answerEnded = false
        promptWindow = []
        asksCodeAgain = false
    }

    private mutating func take(_ byte: UInt8) {
        switch mode {
        case .text:
            if byte == 0x1B {
                mode = .escape
            } else if byte == 0x0A || byte == 0x0D || byte == 0x09 || (byte >= 0x20 && byte != 0x7F) {
                shown(byte)
            }
        case .escape:
            switch byte {
            case UInt8(ascii: "["): mode = .csi
            case UInt8(ascii: "]"):
                hyperlink = []
                hyperlinkTooLong = false
                oscCommand = []
                oscPart = .command
                mode = .osc
            case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"): mode = .string
            case 0x20...0x2F: break
            default: mode = .text
            }
        case .csi:
            if (0x40...0x7E).contains(byte) { mode = .text }
        case .osc:
            if byte == 0x07 {
                endHyperlink()
                mode = .text
            } else if byte == 0x1B {
                mode = .oscEscape
            } else {
                oscByte(byte)
            }
        case .oscEscape:
            endHyperlink()
            mode = .text
            if byte != UInt8(ascii: "\\") {
                mode = .escape
                take(byte)
            }
        case .string:
            if byte == 0x07 { mode = .text } else if byte == 0x1B { mode = .stringEscape }
        case .stringEscape:
            mode = .text
            if byte != UInt8(ascii: "\\") {
                mode = .escape
                take(byte)
            }
        }
    }

    /// The parameters are skipped as they come, so only the URI is held.
    private mutating func oscByte(_ byte: UInt8) {
        switch oscPart {
        case .command:
            if byte == UInt8(ascii: ";") {
                oscPart = oscCommand == [UInt8(ascii: "8")] ? .params : .other
            } else if oscCommand.count < 2 {
                oscCommand.append(byte)
            } else {
                oscPart = .other
            }
        case .params:
            if byte == UInt8(ascii: ";") { oscPart = .uri }
        case .uri:
            if hyperlink.count < Self.linkLimit {
                hyperlink.append(byte)
            } else {
                hyperlinkTooLong = true
            }
        case .other:
            break
        }
    }

    /// A byte the terminal shows.
    private mutating func shown(_ byte: UInt8) {
        watchForPrompt(byte)
        watchForDeviceCode(byte)
        if hasSentCode { return }
        guard link == nil else { return }
        if inPlain {
            if Self.endsLink(byte) {
                endPlain()
            } else if plain.count < Self.linkLimit {
                plain.append(byte)
            } else {
                plainTooLong = true
            }
            return
        }
        recent.append(byte)
        if recent.count > Self.https.count { recent.removeFirst() }
        if recent == Self.https {
            inPlain = true
            plain = Self.https
            plainTooLong = false
            recent = []
        }
    }

    private mutating func endPlain() {
        let found = plainTooLong ? nil : Self.httpsLink(plain)
        inPlain = false
        plain = []
        plainTooLong = false
        if let chosen = found ?? laterLink { link = chosen }
        laterLink = nil
    }

    /// OSC 8 is `8;params;URI`: the URI may stand behind other visible text.
    /// Its end is marked, so it is taken as written, a final "." included.
    private mutating func endHyperlink() {
        defer {
            hyperlink = []
            hyperlinkTooLong = false
            oscCommand = []
            oscPart = .other
        }
        guard link == nil, !hasSentCode, oscPart == .uri, !hyperlinkTooLong, let found = Self.httpsLink(hyperlink, trimming: false) else { return }
        if inPlain {
            if laterLink == nil { laterLink = found }
        } else {
            link = found
        }
    }

    private mutating func watchForPrompt(_ byte: UInt8) {
        guard !asksCodeAgain else { return }
        if hasSentCode, byte == 0x0A { answerEnded = true }
        promptWindow.append(byte)
        if promptWindow.count > Self.codePrompt.count { promptWindow.removeFirst() }
        guard promptWindow == Self.codePrompt else { return }
        promptWindow = []
        if !hasSentCode {
            promptUnanswered = true
        } else if !answersPrompt {
            answersPrompt = true
            answerEnded = false
        } else if answerEnded {
            asksCodeAgain = true
            promptUnanswered = true
        }
    }

    /// Where the device-code prompt is: the heading, the rest of its line,
    /// then the first line with text after it, which is the code.
    private enum DeviceCodeRead: Equatable, Sendable {
        /// The code line's text so far, and the blanks after it not yet
        /// known to be inside it.
        case looking, headingLine, codeLine([UInt8], blanks: Int)
        /// Longer than any code: no code, once the line ends.
        case longLine
        case done

        var bufferedBytes: Int {
            if case .codeLine(let bytes, _) = self { return bytes.count }
            return 0
        }
    }

    static let codeHeading = Array("Enter this one-time code".utf8)
    static let refusedText = Array("device code login is not enabled".utf8)
    static let timedOutText = Array("device auth timed out".utf8)
    static let phraseLimit = max(codeHeading.count, refusedText.count, timedOutText.count)

    private static func ends(_ window: [UInt8], with text: [UInt8]) -> Bool {
        window.count >= text.count && window.suffix(text.count).elementsEqual(text)
    }

    /// Codes are short ("ABCD-EFGH"); a longer line is not one.
    static let deviceCodeLimit = 32

    private mutating func watchForDeviceCode(_ byte: UInt8) {
        phraseWindow.append(byte)
        if phraseWindow.count > Self.phraseLimit { phraseWindow.removeFirst() }
        if Self.ends(phraseWindow, with: Self.refusedText) { deviceCodeRefused = true }
        if Self.ends(phraseWindow, with: Self.timedOutText) { deviceCodeTimedOut = true }
        switch deviceCodeRead {
        case .looking:
            if Self.ends(phraseWindow, with: Self.codeHeading) { deviceCodeRead = .headingLine }
        case .headingLine:
            if byte == 0x0A { deviceCodeRead = .codeLine([], blanks: 0) }
        case .codeLine(var line, var blanks):
            guard byte == 0x0A else {
                // Blanks before the text are dropped and those after it only
                // counted, so the whole line up to its end is judged, never a
                // start cut off at the limit.
                if byte == 0x20 || byte == 0x09 || byte == 0x0D {
                    if !line.isEmpty { blanks += 1 }
                } else if line.count + blanks + 1 > Self.deviceCodeLimit {
                    deviceCodeRead = .longLine
                    return
                } else {
                    line.append(contentsOf: repeatElement(0x20, count: blanks))
                    line.append(byte)
                    blanks = 0
                }
                deviceCodeRead = .codeLine(line, blanks: blanks)
                return
            }
            if line.isEmpty {
                deviceCodeRead = .codeLine([], blanks: 0)
            } else {
                let text = String(decoding: line, as: UTF8.self)
                deviceCode = Self.isDeviceCode(text) ? text : nil
                deviceCodeRead = .done
            }
        case .longLine:
            if byte == 0x0A {
                deviceCode = nil
                deviceCodeRead = .done
            }
        case .done:
            break
        }
    }

    /// Letters, digits and "-" only: anything else is not a code to copy.
    static func isDeviceCode(_ text: String) -> Bool {
        (1...deviceCodeLimit).contains(text.utf8.count)
            && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    private static func endsLink(_ byte: UInt8) -> Bool {
        byte <= 0x20 || byte == 0x7F || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") || byte == UInt8(ascii: "<") || byte == UInt8(ascii: ">")
    }

    /// Only an https link with a host: "브라우저 열기" opens nothing else.
    /// A plain link loses the punctuation that may end the sentence around it.
    static func httpsLink(_ bytes: [UInt8], trimming: Bool = true) -> String? {
        var bytes = bytes
        while trimming, let last = bytes.last, last == UInt8(ascii: ".") || last == UInt8(ascii: ",") || last == UInt8(ascii: ";") { bytes.removeLast() }
        guard bytes.starts(with: https), !bytes.contains(where: endsLink), let text = String(bytes: bytes, encoding: .utf8),
              let url = URL(string: text), url.scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return text
    }
}

/// What became of a code the screen tried to send.
public enum CodeSend: Equatable, Sendable {
    case sent
    case blank
    /// A line break or another control character inside: the CLI reads one
    /// line, and the rest would reach it as keys.
    case notOneLine
    /// The last code has not been answered: the CLI has not asked again.
    case waitingForAnswer
}

/// Between the login screen and a running CLI login: the screen sends a code
/// and is told what the output showed; `CLILogin.run` hands the output over and
/// writes what was sent. The code is kept only until it is written.
public final class LoginConversation: @unchecked Sendable {
    private let lock = NSLock()
    private var reader = LoginOutputReader()
    private var pending: Data?
    /// The code taken is still being written: the CLI cannot have answered it.
    private var writing = false
    private let onChange: @Sendable (LoginProgress) -> Void

    /// `onChange` is called, on the caller's thread, whenever the progress
    /// changes. Calls from two threads may arrive in either order: read
    /// `progress` for the latest.
    public init(onChange: @escaping @Sendable (LoginProgress) -> Void = { _ in }) {
        self.onChange = onChange
    }

    public var progress: LoginProgress { lock.withLock { current } }

    private var current: LoginProgress {
        LoginProgress(link: reader.link, asksCodeAgain: reader.asksCodeAgain && !writing, waitsForAnswer: !canSendNow,
                      deviceCode: reader.deviceCode, deviceCodeRefused: reader.deviceCodeRefused, deviceCodeTimedOut: reader.deviceCodeTimedOut)
    }

    private var canSendNow: Bool { pending == nil && !writing && !reader.waitsForAnswer
    }

    /// Queues `code` without the spaces around it and with one newline: the
    /// CLI reads one line. A line break or control character anywhere, ends
    /// included, refuses the whole code. One code at a time: the next goes
    /// only once the CLI asks again.
    @discardableResult
    public func send(code: String) -> CodeSend {
        guard !code.unicodeScalars.contains(where: Self.breaksLine) else { return .notOneLine }
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return .blank }
        return update {
            guard canSendNow else { return .waitingForAnswer }
            pending = Data((trimmed + "\n").utf8)
            return .sent
        }
    }

    /// Whether a code would go now.
    public var canSend: Bool { lock.withLock { canSendNow } }

    private static func breaksLine(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F || CharacterSet.newlines.contains(scalar)
    }

    func received(_ data: Data) {
        update { reader.read(data) }
    }

    /// What to write to the CLI now, if anything. Taking it counts as sent.
    func takeInput() -> Data? {
        update { () -> Data? in
            guard let input = pending else { return nil }
            pending = nil
            writing = true
            reader.codeSent()
            return input
        }
    }

    /// The code taken last is written.
    func written() {
        update { writing = false }
    }

    private func update<T>(_ change: () -> T) -> T {
        let (result, before, after) = lock.withLock { () -> (T, LoginProgress, LoginProgress) in
            let before = current
            let result = change()
            return (result, before, current)
        }
        if before != after { onChange(after) }
        return result
    }
}

/// The login screen of a new Account and of "다시 로그인" (spec 4.10): no header,
/// the logo and title, a code field for Claude only, the link buttons, and the
/// wait for the browser.
public struct LoginScreen: Equatable, Sendable {
    public static let guide = "브라우저에서 계속하세요. 로그인되면 이 화면이 닫혀요."
    public static let waitingText = "브라우저를 기다리는 중…"
    public static let cancelName = "로그인 취소"
    public static let codeTitle = "코드"
    public static let codePlaceholder = "브라우저에 나온 코드"
    public static let pasteTitle = "붙여넣기"
    public static let copyLinkTitle = "링크 복사"
    public static let openBrowserTitle = "브라우저 열기"
    public static let codeAskedAgain = "코드를 받지 못했어요. 브라우저에 나온 코드를 그대로 붙여넣어 주세요."
    public static let codeNotOneLine = "코드에 줄바꿈이 있어 보내지 않았어요. 브라우저에 나온 코드 한 줄만 붙여넣어 주세요."
    public static let deviceCodeTitle = "기기 코드로 로그인"
    public static let deviceCodeGuide = "다른 기기에서 아래 주소를 열고 코드를 입력하세요. 코드는 15분 동안 유효해요."
    public static let deviceCodeAddressTitle = "주소"
    public static let deviceCodeCodeTitle = "코드"
    public static let deviceCodePending = "코드를 받는 중…"
    public static let copyCodeTitle = "코드 복사"
    public static let deviceCodeCaution = "직접 시작한 로그인일 때만 입력하세요."
    public static let deviceCodeWaitingText = "코드 입력을 기다리는 중…"
    public static let deviceCodeUnavailable = "이 계정은 기기 코드 로그인을 쓸 수 없어요. 브라우저로 로그인해 주세요."

    public var provider: Provider
    /// "Claude에 로그인", or "<이름> 다시 로그인".
    public var title: String
    public var progress = LoginProgress()
    /// The code field's text.
    public var code = ""
    /// Why the last code was not sent, until one is.
    public var codeRefusal: String?
    /// How the last run signed in, or the next one will.
    public var method = LoginMethod.browser

    public init(provider: Provider, title: String? = nil) {
        self.provider = provider
        self.title = title ?? (provider == .claude ? "Claude" : "Codex") + "에 로그인"
    }

    /// A new run of the CLI: nothing read, no code, no refusal from the last run.
    public mutating func begin(method: LoginMethod = .browser) {
        progress = LoginProgress()
        code = ""
        codeRefusal = nil
        self.method = method
    }

    /// Codex's CLI can also log in with a code entered on another device.
    public var hasDeviceCodeOption: Bool { provider == .codex }
    /// The code to show, once a device-code run printed one.
    public var deviceCode: String? { method == .deviceCode ? progress.deviceCode : nil }
    /// The server takes no device codes: only the browser login is left.
    public var deviceCodeUnavailable: Bool { method == .deviceCode && progress.deviceCodeRefused }

    /// The conversation's latest progress, whichever change was told last.
    public mutating func show(progressOf conversation: LoginConversation) {
        progress = conversation.progress
    }

    /// Codex's CLI takes no code: its local server gets the browser's answer.
    public var hasCodeField: Bool { provider == .claude }
    public var link: String? { progress.link }
    /// "링크 복사" and "브라우저 열기" wait for the link.
    public var canUseLink: Bool { progress.link != nil }
    public var problem: String? { codeRefusal ?? (progress.asksCodeAgain ? Self.codeAskedAgain : nil) }
    /// The code field and "붙여넣기" rest while a code waits for the CLI's answer.
    public var canSendCode: Bool { hasCodeField && !progress.waitsForAnswer }

    /// Sends the field's code once and empties the field. Returns whether
    /// anything was sent. A code of more than one line is not sent and its
    /// field empties too, with the reason on the screen.
    @discardableResult
    public mutating func sendCode(to conversation: LoginConversation) -> Bool {
        guard hasCodeField else { return false }
        switch conversation.send(code: code) {
        case .sent:
            code = ""
            codeRefusal = nil
            return true
        case .notOneLine:
            code = ""
            codeRefusal = Self.codeNotOneLine
            return false
        case .blank, .waitingForAnswer:
            return false
        }
    }

    /// "붙여넣기": the clipboard's text into the field and sent, unless a code
    /// already waits for the CLI's answer; then the field is left as it is.
    @discardableResult
    public mutating func paste(_ text: String, to conversation: LoginConversation) -> Bool {
        guard hasCodeField, conversation.canSend else { return false }
        code = text
        return sendCode(to: conversation)
    }
}

extension CLILogin.Ended {
    /// Whether a run a switch replaced had logged in by then: it told a login,
    /// or its CLI exited 0 before the cancel was seen and a login is read from
    /// `home` now. A run cancelled before or while its CLI ran has no exit
    /// code and did not. New Accounts and "다시 로그인" both judge here.
    func loggedInBeforeItsSwitch(_ provider: Provider, home: String, environment: Environment) async -> Bool {
        if outcome == .loggedIn { return true }
        guard outcome == .cancelled, exitStatus == 0 else { return false }
        return await AccountLogins.confirmsLogin(provider, home: home, environment: environment)
    }
}

/// "다시 로그인"'s runs in its Account's folder. A switch between the browser
/// and the device code lets the running one go and runs the other: the
/// switch's CLI starts only once the run it replaced has returned, and not at
/// all when that one had logged in by then, whose login it tells instead
/// (spec 4.10, AC-30, AC-43). A run that had not ended is stopped and its
/// group ended first, as `CLILogin` does for any run in the same folder.
public final class ReloginRuns: @unchecked Sendable {
    private let cli: CLILogin
    private let provider: Provider
    private let home: String
    /// The login is shared with another Mac (Login Sync): its `auth.json` is
    /// set aside before `codex login`, which would revoke it there too.
    private let setsAsideLogin: Bool
    private let lock = NSLock()
    private var last: Task<CLILogin.Ended, Never>?

    public init(cli: CLILogin, provider: Provider, home: String, setsAsideLogin: Bool = false) {
        self.cli = cli
        self.provider = provider
        self.home = home
        self.setsAsideLogin = setsAsideLogin && provider == .codex
    }

    /// One run. Cancelling the calling task cancels it, as the X or a switch does.
    public func run(method: LoginMethod, conversation: LoginConversation?) async -> CLILoginOutcome {
        let cli = cli, provider = provider, home = home, setsAside = setsAsideLogin
        let file = CodexAuthFile(environment: cli.environment)
        let task: Task<CLILogin.Ended, Never> = lock.withLock {
            let earlier = last
            let next = Task {
                if let earlier, await earlier.value.loggedInBeforeItsSwitch(provider, home: home, environment: cli.environment) {
                    // Told as this run's end, even to a run after this one.
                    return CLILogin.Ended(outcome: .loggedIn)
                }
                let ended = await cli.run(provider, home: home, method: method, newAccount: false, accounts: { [] },
                                          conversation: conversation, mayStart: { setsAside ? file.setAside(home: home) : nil })
                if setsAside { file.bringBack(home: home) }
                return ended
            }
            last = next
            return next
        }
        let ended = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return Task.isCancelled ? .cancelled : ended.outcome
    }
}
