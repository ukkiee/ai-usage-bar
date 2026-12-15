import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The login on the live pseudo-terminal, with shell scripts standing in for
/// `claude` in the fake machine's ~/.local/bin: the exit code read back, and
/// nothing left running after it ends or is cancelled.
@Suite(.serialized, .timeLimit(.minutes(1))) final class CLILoginPTYTests {
    let machine = FakeMachine()
    private var pids: [pid_t] = []

    deinit {
        for pid in pids { killpg(pid, SIGKILL) }
    }

    var login: CLILogin {
        var environment = machine.environment
        environment.terminals = PTYLauncher()
        environment.variables = ["PATH": "/usr/bin:/bin", "HOME": machine.home]
        return CLILogin(environment: environment)
    }

    /// `claude` as a script that writes its pid to `<home>/cli.pid` first.
    func installClaude(_ body: String) throws {
        let bin = machine.home + "/.local/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let script = "#!/bin/sh\necho $$ > '\(machine.home)/cli.pid'\n" + body + "\n"
        try Data(script.utf8).write(to: URL(fileURLWithPath: bin + "/claude"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/claude")
    }

    func cliPID() throws -> pid_t? {
        guard let text = try? String(contentsOfFile: machine.home + "/cli.pid", encoding: .utf8) else { return nil }
        let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let pid { pids.append(pid) }
        return pid
    }

    func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    final class Ended: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var value: Bool { lock.withLock { done } }
        func mark() { lock.withLock { done = true } }
    }

    @Test func aCLIThatWritesTheLoginAndExitsZeroLogsIn() async throws {
        try installClaude("""
        [ "$1 $2" = "auth login" ] || exit 9
        printf '{"claudeAiOauth":{"accessToken":"t","refreshToken":"r","expiresAt":4000000000000}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        exit 0
        """)
        machine.makeFolder(".claude-test")

        let outcome = await login.run(.claude, home: machine.path(".claude-test"))

        #expect(outcome == .loggedIn)
        let pid = try #require(try cliPID())
        #expect(!isAlive(pid))
    }

    @Test func theExitCodeIsReadFromTheTerminal() async throws {
        try installClaude("""
        printf '{"claudeAiOauth":{"accessToken":"t","expiresAt":4000000000000}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        exit 3
        """)
        machine.makeFolder(".claude-test")

        let outcome = await login.run(.claude, home: machine.path(".claude-test"))

        #expect(outcome == .failed("로그인하지 못했어요 (종료 코드 3)"))
    }

    @Test func cancellingEndsTheCLIAndWhatItStarted() async throws {
        try installClaude("""
        sleep 30 &
        echo $! > '\(machine.home)/child.pid'
        while :; do sleep 0.1; done
        """)
        machine.makeFolder(".claude-test")
        let login = login
        let folder = machine.path(".claude-test")

        let task = Task { await login.run(.claude, home: folder) }
        let ready = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: machine.home + "/child.pid"), Date() < ready {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let pid = try #require(try cliPID())
        let childText = try String(contentsOfFile: machine.home + "/child.pid", encoding: .utf8)
        let child = try #require(pid_t(childText.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGKILL) }
        task.cancel()
        // Bounded: a login that ignores the cancel fails here instead of hanging
        // the run. Killing the CLI is what lets such a login return at all.
        let ended = Ended()
        Task { _ = await task.value; ended.mark() }
        let deadline = Date().addingTimeInterval(10)
        while !ended.value, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let endedInTime = ended.value
        if !endedInTime { killpg(pid, SIGKILL) }
        let outcome = await task.value

        #expect(endedInTime, "the login did not end within 10 s of the cancel")
        #expect(outcome == .cancelled)
        #expect(!isAlive(pid))
        let gone = Date().addingTimeInterval(2)
        while isAlive(child), Date() < gone { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(!isAlive(child))
        #expect(FileManager.default.fileExists(atPath: folder))
    }

    /// The CLI may be gone already while what it started still runs, holding
    /// its terminal: the cancel returns only once that is ended too.
    @Test func aCancelReturnsOnlyOnceWhatTheCLIStartedIsEnded() async throws {
        try installClaude("""
        /usr/bin/perl -e '
          my $dir = shift;
          $SIG{HUP} = $SIG{TERM} = "IGNORE";
          open(my $id, ">", "$dir/child.pid") or die; print $id $$; close $id;
          for (1..200) {
            if (-e "$dir/after-stop") { open(my $answer, ">", "$dir/child-answered") or die; close $answer; exit 0; }
            select(undef, undef, undef, 0.05);
          }
        ' '\(machine.home)' &
        sleep 0.5
        exit 0
        """)
        machine.makeFolder(".claude-test")
        let login = login
        let folder = machine.path(".claude-test")
        let task = Task { await login.run(.claude, home: folder) }
        let ready = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: machine.home + "/child.pid"), Date() < ready {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        _ = try cliPID()
        let childText = try String(contentsOfFile: machine.home + "/child.pid", encoding: .utf8)
        let child = try #require(pid_t(childText.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGKILL) }
        try await Task.sleep(nanoseconds: 800_000_000)

        task.cancel()
        let outcome = await task.value
        try Data().write(to: URL(fileURLWithPath: machine.home + "/after-stop"))
        try await Task.sleep(nanoseconds: 500_000_000)

        #expect(outcome == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: machine.home + "/child-answered"))
        #expect(FileManager.default.fileExists(atPath: folder))
    }
}
