import Foundation
@testable import UsageCore

/// Plays Claude Code on a pseudo-terminal, on the fake clock: every quiet read
/// moves the clock by the time the reader was willing to wait. It asks the
/// folder-trust question with "No, exit" selected, answers `/status`, and
/// "refreshes" by running `renew`, which stands for Claude Code writing its own store.
final class FakeTerminal: TerminalLauncher, @unchecked Sendable {
    enum Refresh: Equatable {
        /// When /status is submitted.
        case onStatus
        /// By itself, this many seconds after starting, before any key.
        case afterSeconds(Double)
        case never
    }

    struct Play {
        var asksTrust = true
        /// false: the pointer never reaches "Yes".
        var pointerMoves = true
        var refresh: Refresh = .onStatus
        /// Draws nothing at all.
        var blank = false
        /// Exits as soon as it starts.
        var quits = false
        var cannotStart = false
    }

    let clock: FakeClock
    private let lock = NSLock()
    private var started: [TerminalRequest] = []
    private var made: [FakeTerminalSession] = []
    var play = Play()
    var renew: @Sendable () -> Void = {}
    /// Runs as the process starts, to look at the machine at that moment.
    var onStart: @Sendable (TerminalRequest) -> Void = { _ in }

    init(clock: FakeClock) { self.clock = clock }

    var requests: [TerminalRequest] { lock.withLock { started } }
    var sessions: [FakeTerminalSession] { lock.withLock { made } }

    func start(_ request: TerminalRequest) throws -> any TerminalSession {
        let (play, renew) = lock.withLock { (self.play, self.renew) }
        lock.withLock { started.append(request) }
        onStart(request)
        if play.cannotStart { throw ProcessError.couldNotStart("no such file") }
        let session = FakeTerminalSession(clock: clock, play: play, renew: renew)
        lock.withLock { made.append(session) }
        return session
    }
}

final class FakeTerminalSession: TerminalSession, @unchecked Sendable {
    static let trustOnNo = "\u{1b}[2JQuick safety check\r\n\u{276F} No, exit\r\n  Yes, I trust this folder\r\n"
    static let trustOnYes = "\u{1b}[2JQuick safety check\r\n  No, exit\r\n\u{276F} Yes, I trust this folder\r\n"
    static let main = "\u{1b}[2JWelcome back\r\n> "

    enum Screen { case trustOnNo, trustOnYes, main, gone }

    private let lock = NSLock()
    private let clock: FakeClock
    private let play: FakeTerminal.Play
    private let renew: @Sendable () -> Void
    private let startedAt: Date
    private var pending = Data()
    private var screen: Screen
    private var statusTyped = false
    private var renewed = false
    private var keys: [String] = []
    private var stopped: [(elapsed: Double, grace: Double)] = []

    init(clock: FakeClock, play: FakeTerminal.Play, renew: @escaping @Sendable () -> Void) {
        self.clock = clock
        self.play = play
        self.renew = renew
        startedAt = clock.now()
        screen = play.asksTrust ? .trustOnNo : .main
        if play.quits { screen = .gone }
        if !play.blank, screen != .gone { pending = Data((play.asksTrust ? Self.trustOnNo : Self.main).utf8) }
    }

    /// Every key written, one entry per write.
    var typed: [String] { lock.withLock { keys } }
    var stops: [(elapsed: Double, grace: Double)] { lock.withLock { stopped } }

    func read(waiting seconds: Double) async -> TerminalRead {
        let output: Data? = lock.withLock {
            if screen == .gone { return nil }
            defer { pending = Data() }
            return pending
        }
        guard let output else { return .exited }
        if !output.isEmpty { return .output(output) }
        clock.advance(by: seconds)
        if case .afterSeconds(let after) = play.refresh, clock.now().timeIntervalSince(startedAt) >= after { refreshOnce() }
        return .quiet
    }

    func write(_ data: Data) async {
        let key = String(decoding: data, as: UTF8.self)
        var refreshes = false
        lock.withLock {
            keys.append(key)
            switch (screen, key) {
            case (.trustOnNo, "\u{1b}[B") where play.pointerMoves:
                screen = .trustOnYes
                pending.append(Data(Self.trustOnYes.utf8))
            case (.trustOnNo, "\r"):
                screen = .gone
            case (.trustOnYes, "\r"):
                screen = .main
                pending.append(Data(Self.main.utf8))
            case (.main, "/status"):
                statusTyped = true
                pending.append(data)
            case (.main, "\r") where statusTyped:
                refreshes = play.refresh == .onStatus
                pending.append(Data("\r\nLogin method: Claude account  Esc to close".utf8))
            default:
                break
            }
        }
        if refreshes { refreshOnce() }
    }

    func stop(grace: Double) async -> Bool {
        let elapsed = clock.now().timeIntervalSince(startedAt)
        lock.withLock {
            stopped.append((elapsed, grace))
            screen = .gone
        }
        return true
    }

    private func refreshOnce() {
        let first = lock.withLock { () -> Bool in
            defer { renewed = true }
            return !renewed
        }
        if first { renew() }
    }
}
