import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The live pseudo-terminal, with /bin/sh standing in for the program: output,
/// typed keys, the environment and folder it starts in, and the stop procedure.
///
/// Every wait is bounded, so a stop that never returns fails the test instead of
/// hanging the run; a program still running at the end is killed with its group.
@Suite(.serialized, .timeLimit(.minutes(1))) final class PTYLauncherTests {
    let folder: String
    private var started: [PTYSession] = []

    /// How long one step may take before the test calls it hung. Generous: with
    /// every test running at once on a few cores (3 on the CI runner), a step
    /// that takes milliseconds alone can wait seconds for a thread to go on
    /// with. A test takes at most two such steps, inside its one-minute limit.
    static let hangLimit: Double = 20

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pty-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    deinit {
        for session in started { killpg(session.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(atPath: folder)
    }

    func start(_ script: String, environment: [String: String] = ["PATH": "/usr/bin:/bin"]) throws -> PTYSession {
        let session = try PTYLauncher().start(TerminalRequest(executable: "/bin/sh", arguments: ["-c", script], environment: environment, currentDirectory: folder)) as! PTYSession
        started.append(session)
        return session
    }

    /// Everything printed until the program exits, `marker` appears, or `seconds` pass.
    func output(of session: PTYSession, within seconds: Double = PTYLauncherTests.hangLimit, until marker: String? = nil) async -> (text: String, exited: Bool) {
        var text = Data()
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            switch await session.read(waiting: 0.2) {
            case .output(let data):
                text.append(data)
                if let marker, String(decoding: text, as: UTF8.self).contains(marker) { return (String(decoding: text, as: UTF8.self), false) }
            case .quiet: continue
            case .exited: return (String(decoding: text, as: UTF8.self), true)
            }
        }
        return (String(decoding: text, as: UTF8.self), false)
    }

    /// `stop` within `seconds`, or false. A stop that hangs is released by killing
    /// the program's group, so the test ends either way.
    func stop(_ session: PTYSession, grace: Double, within seconds: Double = PTYLauncherTests.hangLimit) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await session.stop(grace: grace); return true }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return false }
            let first = await group.next() ?? false
            if !first { killpg(session.processIdentifier, SIGKILL) }
            group.cancelAll()
            return first
        }
    }

    func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    @Test func itRunsOnATerminalOfFortyByOneHundredTwentyInTheGivenFolderWithOnlyTheGivenEnvironment() async throws {
        let session = try start("pwd; stty size; [ -t 0 ] && echo on-a-tty; echo \"x=$X home=$HOME\"", environment: ["PATH": "/usr/bin:/bin", "X": "1"])

        let (text, exited) = await output(of: session)
        #expect(await stop(session, grace: 1))

        let real = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        #expect(text.contains(real))
        #expect(text.contains("40 120"))
        #expect(text.contains("on-a-tty"))
        #expect(text.contains("x=1 home="))
        #expect(exited)
    }

    @Test func typedKeysReachTheProgram() async throws {
        let session = try start("read line; echo \"got:$line\"")
        try await Task.sleep(nanoseconds: 200_000_000)

        await session.write(Data("ping\r".utf8))
        let (text, _) = await output(of: session, until: "got:ping")
        #expect(await stop(session, grace: 1))

        #expect(text.contains("got:ping"))
    }

    @Test func aProgramThatIgnoresSigtermIsKilledWithEverythingItStarted() async throws {
        let marker = folder + "/child.pid"
        let session = try start("trap '' TERM; sleep 30 & echo $! > '\(marker)'; echo ready; while :; do sleep 0.1; done")
        _ = await output(of: session, until: "ready")
        let child = try #require(pid_t((try String(contentsOfFile: marker, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGKILL) }

        let stopped = await stop(session, grace: 0.5)

        #expect(stopped, "stop did not return within \(Self.hangLimit) s")
        #expect(!isAlive(session.processIdentifier))
        // The orphaned child is reaped by launchd, not by us; give that a moment.
        let gone = Date().addingTimeInterval(2)
        while isAlive(child), Date() < gone { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(!isAlive(child))
    }

    /// The program has exited already while its child, ignoring SIGTERM and
    /// SIGHUP, runs on: `stop` returns only once the child is ended too.
    @Test func stopEndsWhatTheProgramLeftRunningAfterItExited() async throws {
        let script = """
        /usr/bin/perl -e '
          my $dir = shift;
          $SIG{HUP} = $SIG{TERM} = "IGNORE";
          open(my $id, ">", "$dir/child.pid") or die; print $id $$; close $id;
          print "ready\\n";
          for (1..200) {
            if (-e "$dir/after-stop") { open(my $answer, ">", "$dir/child-answered") or die; close $answer; exit 0; }
            select(undef, undef, undef, 0.05);
          }
        ' '\(folder)' &
        sleep 0.3
        exit 0
        """
        let session = try start(script)
        let ready = Date().addingTimeInterval(Self.hangLimit)
        while !FileManager.default.fileExists(atPath: folder + "/child.pid"), Date() < ready {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        _ = await output(of: session, within: 1)
        let child = try #require(pid_t((try String(contentsOfFile: folder + "/child.pid", encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGKILL) }

        let stopped = await stop(session, grace: 0.5)
        try Data().write(to: URL(fileURLWithPath: folder + "/after-stop"))
        try await Task.sleep(nanoseconds: 500_000_000)

        #expect(stopped, "stop did not return within \(Self.hangLimit) s")
        #expect(!FileManager.default.fileExists(atPath: folder + "/child-answered"))
    }

    @Test func aProgramThatCannotBeFoundDoesNotStart() {
        #expect(throws: ProcessError.self) {
            try PTYLauncher().start(TerminalRequest(executable: folder + "/missing", arguments: [], environment: [:], currentDirectory: folder))
        }
    }

    /// A program's terminal hangs up once its session lets go of it, even while
    /// a program started after it still runs (that one holds no copy of the
    /// terminal), and even when the app itself was started with SIGHUP ignored.
    /// Otherwise a program that ignores TERM outlives the app, or a test run
    /// killed halfway, for good.
    @Test func aProgramEndsOnceItsSessionLetsGo() async throws {
        let previous = signal(SIGHUP, SIG_IGN)
        defer { signal(SIGHUP, previous) }
        var first: PTYSession? = try PTYLauncher().start(TerminalRequest(
            executable: "/bin/sh", arguments: ["-c", "trap '' TERM; echo ready; while :; do sleep 0.05; done"],
            environment: ["PATH": "/usr/bin:/bin"], currentDirectory: folder)) as? PTYSession
        guard let leader = first?.processIdentifier else {
            Issue.record("the first program did not start")
            return
        }
        defer { killpg(leader, SIGKILL) }
        let firstReady = await output(of: first!, until: "ready").text
        let later = try start("echo ready; while :; do sleep 0.05; done")
        let laterReady = await output(of: later, until: "ready").text
        #expect(firstReady.contains("ready") && laterReady.contains("ready"))
        weak var released = first

        first = nil

        #expect(released == nil)

        var status: Int32 = 0
        var ended = false
        let deadline = Date().addingTimeInterval(Self.hangLimit)
        while Date() < deadline {
            if waitpid(leader, &status, WNOHANG) == leader {
                ended = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(ended)
    }
}
