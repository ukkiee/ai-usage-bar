import Foundation
import Testing
@testable import UsageCore

/// Codex CLI writes `auth.json` holding an exclusive flock: from 0.177 on
/// `auth.json.lock` beside the file `auth.json` resolves to, before that
/// `auth.lock` in the Codex home (AC-7, spec 4.14). The app takes both around its
/// own re-read, comparison and replace, so a login either Codex writes meanwhile,
/// with every field it carries, survives. `auth.json.lock` is made when missing,
/// as Codex makes it; `auth.lock` never is.
@Suite(.timeLimit(.minutes(1))) struct CodexAuthLockTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }
    var home: String { machine.path(".codex") }
    var authPath: String { home + "/auth.json" }
    var lockPath: String { home + "/auth.lock" }
    /// Where Codex 0.177 locks: beside the file `auth.json` resolves to.
    func newerLockPath(linked: Bool) -> String { (linked ? machine.root + "/elsewhere" : home) + "/auth.json.lock" }
    var lostPath: String { machine.state + "/rotation-lost.json" }

    init() {
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new-access", "refresh_token": "new-refresh"]))
        machine.makeCodexAccount(".codex", token: Codex.jwt(exp: now + 60, tag: "old"), refreshToken: "old-refresh", accountID: "acct-1")
    }

    func refresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    func storedAuth() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: authPath)))) as? [String: Any] ?? [:]
    }

    var storedRefreshToken: String? { (storedAuth()["tokens"] as? [String: Any])?["refresh_token"] as? String }

    var tokenRequests: Int { machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.count }

    func linkAuthFile() throws {
        let target = machine.root + "/elsewhere/auth.json"
        try FileManager.default.createDirectory(atPath: machine.root + "/elsewhere", withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: authPath, toPath: target)
        try FileManager.default.createSymbolicLink(atPath: authPath, withDestinationPath: target)
    }

    /// Codex starts saving a login of its own just as the app, past its
    /// comparison, is about to replace `auth.json`.
    func codexWritesBeforeTheReplace(_ cli: FakeCodexCLI) {
        machine.files.beforeWrite { path in
            guard path.hasSuffix("/auth.json"), cli.begin() else { return }
            cli.waitBriefly()
        }
    }

    @Test(.holdsAThread, arguments: [false, true])
    func aLoginCodexWritesUnderTheLockJustBeforeTheReplaceIsKept(linked: Bool) async throws {
        FileManager.default.createFile(atPath: lockPath, contents: Data())
        if linked { try linkAuthFile() }
        let cli = FakeCodexCLI(authPath: authPath, lockPath: lockPath, locking: true)
        codexWritesBeforeTheReplace(cli)

        _ = await refresh()

        try await cli.finished()
        #expect(tokenRequests == 1)
        #expect(storedRefreshToken == "cli-refresh")
        #expect(storedAuth()["cli_field"] as? String == "kept")
        #expect(FileManager.default.fileExists(atPath: lockPath))
        if linked { #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: authPath)) == machine.root + "/elsewhere/auth.json") }
    }

    @Test(.holdsAThread, arguments: [false, true])
    func aLoginCodexWritesUnderTheNewerLockJustBeforeTheReplaceIsKept(linked: Bool) async throws {
        if linked { try linkAuthFile() }
        let newerLock = newerLockPath(linked: linked)
        let cli = FakeCodexCLI(authPath: authPath, lockPath: newerLock, locking: true, creating: true)
        codexWritesBeforeTheReplace(cli)

        _ = await refresh()

        try await cli.finished()
        #expect(tokenRequests == 1)
        #expect(storedRefreshToken == "cli-refresh")
        #expect(storedAuth()["cli_field"] as? String == "kept")
        #expect(!FileManager.default.fileExists(atPath: lockPath))
        let mode = (try FileManager.default.attributesOfItem(atPath: newerLock)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    /// The known gap: a Codex that takes no lock at all can still write between
    /// the comparison and the replace, and that write is lost. `auth.lock` is
    /// never created.
    @Test(.holdsAThread) func aHomeWithoutAnAuthLockGetsNoneAndKeepsTheGapBetweenComparisonAndReplace() async throws {
        let cli = FakeCodexCLI(authPath: authPath, lockPath: lockPath, locking: false)
        codexWritesBeforeTheReplace(cli)

        _ = await refresh()

        try await cli.finished()
        #expect(!FileManager.default.fileExists(atPath: lockPath))
        #expect(storedRefreshToken == "new-refresh")
        #expect(storedAuth()["cli_field"] == nil)
    }

    /// A lock Codex never lets go of within the wait leaves `auth.json` alone:
    /// the rotated login is lost, recorded as such, and the account reads expired.
    // Given by hand: the app's own wait for auth.lock sleeps on its thread
    // through all of lockWait, with no fake to call HoldsAThread.check.
    @Test(.holdsAThread, arguments: ["auth.lock", "auth.json.lock"])
    func aLockHeldPastTheWaitLeavesTheFileAloneAndRecordsTheLoss(lockName: String) async throws {
        let heldPath = home + "/" + lockName
        FileManager.default.createFile(atPath: heldPath, contents: Data())
        let held = open(heldPath, O_RDONLY)
        try #require(held >= 0 && flock(held, LOCK_EX) == 0)
        defer { flock(held, LOCK_UN); close(held) }

        let snapshot = await refresh()

        #expect(tokenRequests == 1)
        #expect(storedRefreshToken == "old-refresh")
        let lost = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: lostPath)))) as? [String: Any]
        #expect((lost?[home] as? [String: Any])?["consumedRefreshSha256"] as? String == LoginCopies.fingerprint("old-refresh"))
        #expect(snapshot.accounts.first?.problem == .loginExpired)
    }
}

/// Codex CLI saving a login of its own on another thread: it takes the lock on
/// `lockPath` when `locking` (making the file when `creating`, as Codex 0.177
/// does), writes `auth.json` through any link, and lets go.
final class FakeCodexCLI: @unchecked Sendable {
    static let login = Data(#"{"tokens":{"access_token":"cli-access","refresh_token":"cli-refresh","account_id":"acct-1"},"cli_field":"kept"}"#.utf8)

    let authPath: String
    let lockPath: String
    let locking: Bool
    let creating: Bool
    private let lock = NSLock()
    private var started = false
    private var done = false

    init(authPath: String, lockPath: String, locking: Bool, creating: Bool = false) {
        self.authPath = authPath
        self.lockPath = lockPath
        self.locking = locking
        self.creating = creating
    }

    /// Starts the write once; false when it already started.
    func begin() -> Bool {
        let first = lock.withLock { () -> Bool in
            defer { started = true }
            return !started
        }
        guard first else { return false }
        Thread.detachNewThread { [self] in
            let fd = locking ? open(lockPath, creating ? O_RDONLY | O_CREAT : O_RDONLY, 0o600) : -1
            if fd >= 0 { flock(fd, LOCK_EX) }
            // Not atomic: the write follows a linked auth.json to its target.
            try? Self.login.write(to: URL(fileURLWithPath: authPath))
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
            }
            lock.withLock { done = true }
        }
        return true
    }

    /// Up to 0.3 s for an unhindered write to land; one waiting on the lock does not.
    func waitBriefly() {
        HoldsAThread.check()
        for _ in 0..<300 where !lock.withLock({ done }) { usleep(1000) }
    }

    func finished(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try #require(lock.withLock { started }, "Codex never started its write", sourceLocation: sourceLocation)
        for _ in 0..<5000 where !lock.withLock({ done }) { try await Task.sleep(nanoseconds: 1_000_000) }
        try #require(lock.withLock { done }, "Codex never finished its write", sourceLocation: sourceLocation)
    }
}
