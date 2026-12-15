import Foundation
@testable import UsageCore
import UsageAdapters

/// Makes folders and links on the fake machine's disk and records each one, so a
/// test can say exactly what the new-account flow made. A folder moved to the
/// Trash is in `trashed`, apart from what was made; it goes, whole, to a
/// `Trash` folder beside the fake home (`trashedTo`), never the user's.
final class RecordingFolderMaker: AccountFolderMaker, @unchecked Sendable {
    enum Made: Equatable {
        case folder(String)
        case link(String, to: String)
    }

    private let lock = NSLock()
    private var made: [Made] = []
    private let base = LocalAccountFolderMaker()

    var log: [Made] { lock.withLock { made } }

    private var gone: [String] = []
    private var places: [String] = []
    var trashed: [String] { lock.withLock { gone } }
    /// Where each folder in `trashed` went.
    var trashedTo: [String] { lock.withLock { places } }
    /// Runs as a folder is about to go to the Trash: what the machine is like then.
    var beforeTrash: @Sendable (String) -> Void = { _ in }

    func createDirectory(atPath path: String) throws {
        lock.withLock { made.append(.folder(path)) }
        try base.createDirectory(atPath: path)
    }

    func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        lock.withLock { made.append(.link(path, to: destination)) }
        try base.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    func trashFolder(atPath path: String) throws {
        let hook = lock.withLock {
            gone.append(path)
            return beforeTrash
        }
        hook(path)
        let home = (path as NSString).deletingLastPathComponent
        let trash = (home as NSString).deletingLastPathComponent + "/Trash"
        try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
        let place = trash + "/" + UUID().uuidString + "-" + (path as NSString).lastPathComponent
        try FileManager.default.moveItem(atPath: path, toPath: place)
        lock.withLock { places.append(place) }
    }
}

extension FakeMachine {
    /// A file or folder in the Default Account a shared link can point at.
    func makeShared(_ path: String, folder: Bool = false) {
        let full = home + "/" + path
        try! FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if folder {
            try! FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        } else {
            try! Data("{}".utf8).write(to: URL(fileURLWithPath: full))
        }
    }

    /// A symlink at `<home>/<at>` whose destination is written as given.
    func link(_ at: String, to destination: String) {
        try! FileManager.default.createSymbolicLink(atPath: home + "/" + at, withDestinationPath: destination)
    }

    /// A program the fake machine can run, found where the CLI search looks.
    func installCommand(_ name: String, in folder: String) {
        let path = folder.hasPrefix(home) ? folder : files.systemRoot + folder
        try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let file = path + "/" + name
        try! Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: file))
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
    }
}

/// Plays `claude auth login` or `codex login` on the fake machine: it runs
/// `login` (standing for the CLI writing its own login), then exits with
/// `exitCode`. With `hangs`, it waits for the browser until stopped.
final class FakeLoginTerminal: TerminalLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var started: [TerminalRequest] = []
    private var made: [FakeLoginSession] = []
    var exitCode: Int32 = 0
    var hangs = false
    var cannotStart = false
    /// The CLI closes its terminal this many seconds in, without a login, and
    /// may keep running after it: then only its exit code is waited for.
    var closesTerminalAfter: TimeInterval?
    /// With `closesTerminalAfter`: the program outlives its terminal until the
    /// wait for its exit code is cancelled.
    var outlivesItsTerminal = false
    /// What each session's stop says: false stands for a group whose end
    /// could not be confirmed.
    var groupEnds = true
    var login: @Sendable (TerminalRequest) -> Void = { _ in }
    let clock: FakeClock

    init(clock: FakeClock) { self.clock = clock }

    var requests: [TerminalRequest] { lock.withLock { started } }
    var sessions: [FakeLoginSession] { lock.withLock { made } }

    func start(_ request: TerminalRequest) throws -> any TerminalSession {
        lock.withLock { started.append(request) }
        if cannotStart { throw ProcessError.couldNotStart("no such file") }
        let session = FakeLoginSession(request: request, exitCode: exitCode, hangs: hangs, login: login, clock: clock,
                                       closesTerminalAfter: closesTerminalAfter, outlivesItsTerminal: outlivesItsTerminal, groupEnds: groupEnds)
        lock.withLock { made.append(session) }
        return session
    }
}

final class FakeLoginSession: TerminalSession, TerminalExitStatus, @unchecked Sendable {
    private let lock = NSLock()
    private let request: TerminalRequest
    private let code: Int32
    private let hangs: Bool
    private let login: @Sendable (TerminalRequest) -> Void
    private let clock: FakeClock
    private var shown = false
    private var stoppedCount = 0
    private var exited = false
    private let closesTerminalAfter: TimeInterval?
    private let outlivesItsTerminal: Bool
    private let startedAt: TimeInterval
    private var exitWaitsAsked: [Double] = []
    private let groupEnds: Bool

    init(request: TerminalRequest, exitCode: Int32, hangs: Bool, login: @escaping @Sendable (TerminalRequest) -> Void, clock: FakeClock,
         closesTerminalAfter: TimeInterval? = nil, outlivesItsTerminal: Bool = false, groupEnds: Bool = true) {
        self.groupEnds = groupEnds
        self.request = request
        code = exitCode
        self.hangs = hangs
        self.login = login
        self.clock = clock
        self.closesTerminalAfter = closesTerminalAfter
        self.outlivesItsTerminal = outlivesItsTerminal
        startedAt = clock.uptime()
    }

    var stops: Int { lock.withLock { stoppedCount } }
    /// The `within` of each wait for the exit code.
    var exitWaits: [Double] { lock.withLock { exitWaitsAsked } }

    func read(waiting seconds: Double) async -> TerminalRead {
        let first = lock.withLock { () -> Bool in defer { shown = true }; return !shown }
        if first { return .output(Data("Opening your browser…\r\n".utf8)) }
        if let closesTerminalAfter {
            if clock.uptime() - startedAt >= closesTerminalAfter { return .exited }
            try? await Task.sleep(nanoseconds: 100_000)
            clock.advance(by: seconds)
            return .quiet
        }
        if hangs {
            let stopped = lock.withLock { stoppedCount > 0 }
            if stopped { return .exited }
            // Real time, so a test can cancel; the fake clock still moves.
            try? await Task.sleep(nanoseconds: 100_000)
            clock.advance(by: seconds)
            return .quiet
        }
        let done = lock.withLock { () -> Bool in defer { exited = true }; return exited }
        if !done { login(request) }
        return .exited
    }

    func write(_ data: Data) async {}

    func stop(grace: Double) async -> Bool {
        lock.withLock { stoppedCount += 1 }
        return groupEnds
    }

    private var endedLater = false
    /// A group whose stop said false is seen to end from now on.
    func groupEndsLater() { lock.withLock { endedLater = true } }

    func groupHasEnded() async -> Bool { lock.withLock { groupEnds || endedLater } }

    func exitStatus(within seconds: Double) async -> Int32? {
        lock.withLock { exitWaitsAsked.append(seconds) }
        guard closesTerminalAfter != nil else { return hangs ? nil : code }
        if outlivesItsTerminal {
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
        } else {
            clock.advance(by: seconds)
        }
        return nil
    }
}
