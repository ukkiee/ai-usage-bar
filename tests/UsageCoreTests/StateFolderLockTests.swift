import Foundation
import Testing
@testable import UsageCore

/// One process holds a state folder's lock (AC-36, AC-6, spec 4.14): a copy that
/// finds `instance.lock` held by another ends before it makes a Menu-Bar Item, whatever
/// list of running copies it saw, so the Delegated Refresh limit holds between
/// processes too. Each case starts this test binary again as real child
/// processes; the worker tests run only in those children.
@Suite(.timeLimit(.minutes(1))) struct StateFolderLockTests {
    static let rootVariable = "USAGEBAR_LOCK_WORKER_ROOT"
    static let idVariable = "USAGEBAR_LOCK_WORKER_ID"
    static var inWorker: Bool { ProcessInfo.processInfo.environment[rootVariable] != nil }

    let machine = FakeMachine()

    /// This test binary again, running `test` alone. Fails the test when the
    /// arguments it was started with cannot be reused.
    func startWorker(_ test: String, id: String) throws -> Process {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var named = false
        for index in arguments.indices where arguments[index] == "--filter" && index + 1 < arguments.count {
            arguments[index + 1] = test
            named = true
        }
        if !named { arguments += ["--filter", test] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = arguments
        var variables = ProcessInfo.processInfo.environment
        variables[Self.rootVariable] = machine.root
        variables[Self.idVariable] = id
        process.environment = variables
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    func outcome(_ id: String) -> String? {
        try? String(contentsOfFile: machine.root + "/outcome-" + id, encoding: .utf8)
    }

    func finish(_ process: Process) async throws {
        for _ in 0..<3000 where process.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        if process.isRunning { process.terminate() }
        try #require(!process.isRunning, "the worker process did not end")
    }

    @Test func aSecondProcessCannotTakeTheLockTheFirstHolds() async throws {
        guard case .held(let held) = SecondLaunch.holdStateFolder(machine.environment) else {
            Issue.record("the first process could not take the lock")
            return
        }
        #expect(FileManager.default.fileExists(atPath: machine.state + "/instance.lock"))

        try await finish(try startWorker("lockWorkerTakesTheStateFolder", id: "while-held"))
        #expect(outcome("while-held") == "quit")

        held.release()
        try await finish(try startWorker("lockWorkerTakesTheStateFolder", id: "after-release"))
        #expect(outcome("after-release") == "ran")
    }

    /// Both start together on one home with an expired Claude login and meet
    /// right before writing the attempt record, the moment two processes
    /// without a lock between them would both claim it.
    @Test func twoProcessesOnOneStateFolderStartClaudeCodeOnce() async throws {
        machine.makeClaudeAccount(".claude", token: "old", expiresAtMs: (machine.clock.now().timeIntervalSince1970 - 60) * 1000)
        let workers = try ["a", "b"].map { try startWorker("lockWorkerRefreshesAnExpiredLogin", id: $0) }
        for worker in workers { try await finish(worker) }

        let outcomes = ["a", "b"].map { outcome($0) ?? "none" }
        #expect(outcomes.sorted() == ["quit", "ran"])
        let starts = ["a", "b"].compactMap { try? String(contentsOfFile: machine.root + "/starts-" + $0, encoding: .utf8) }.compactMap { Int($0) }
        #expect(starts.reduce(0, +) == 1)
    }

    // MARK: Run only as a child process

    /// The worker's view of the parent's machine: its home and state folder.
    func workerEnvironment() throws -> (environment: Environment, root: String, id: String) {
        let variables = ProcessInfo.processInfo.environment
        let root = try #require(variables[Self.rootVariable])
        let id = try #require(variables[Self.idVariable])
        var environment = machine.environment
        environment.homeDirectory = root + "/home"
        environment.stateDirectory = root + "/state"
        return (environment, root, id)
    }

    @Test(.enabled(if: StateFolderLockTests.inWorker))
    func lockWorkerTakesTheStateFolder() throws {
        let (environment, root, id) = try workerEnvironment()
        let hold = SecondLaunch.holdStateFolder(environment)
        try (hold.endsThisCopy ? "quit" : "ran").write(toFile: root + "/outcome-" + id, atomically: true, encoding: .utf8)
        if case .held(let held) = hold { held.release() }
    }

    @Test(.enabled(if: StateFolderLockTests.inWorker))
    func lockWorkerRefreshesAnExpiredLogin() async throws {
        let worker = try workerEnvironment()
        var environment = worker.environment
        let root = worker.root, id = worker.id
        let peer = id == "a" ? "b" : "a"
        @Sendable func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: root + "/" + name) }
        @Sendable func waitFor(_ condition: () -> Bool) { for _ in 0..<2000 where !condition() { usleep(5_000) } }

        guard case .held(let held) = SecondLaunch.holdStateFolder(environment) else {
            try "quit".write(toFile: root + "/outcome-" + id, atomically: true, encoding: .utf8)
            return
        }
        try "ran".write(toFile: root + "/outcome-" + id, atomically: true, encoding: .utf8)
        // The peer has tried the lock while this one holds it.
        waitFor { exists("outcome-" + peer) }

        let bin = machine.home + "/.local/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin + "/claude", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        environment.variables["PATH"] = bin
        machine.terminal.play.refresh = .never
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.files.beforeWrite { path in
            guard path.hasSuffix("/delegated-refresh.json") else { return }
            FileManager.default.createFile(atPath: root + "/ready-" + id, contents: Data())
            let peerQuit = { (try? String(contentsOfFile: root + "/outcome-" + peer, encoding: .utf8)) == "quit" }
            waitFor { exists("ready-" + peer) || peerQuit() }
        }
        _ = await UsageEngine(environment: environment).refresh()
        try String(machine.terminal.requests.count).write(toFile: root + "/starts-" + id, atomically: true, encoding: .utf8)
        held.release()
    }
}
