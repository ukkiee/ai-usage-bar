import Foundation
@testable import UsageCore

/// Plays `claude auth logout` and `codex logout` on the fake machine's process
/// runner, as measured (spec 7): both exit 0 whether or not a login was there.
/// Claude drops the Keychain item named after CLAUDE_CONFIG_DIR as written and
/// remakes a missing folder (`.claude.json`, `backups`); Codex drops
/// `auth.json` under CODEX_HOME and leaves its lock files and `tmp` behind.
/// Dropping Claude's `.credentials.json` and a signed-in Codex sign-out are
/// not measured: they stand for what the CLIs are expected to do. Any other
/// process the app runs on this machine is a test issue (`AllowedProcesses`).
final class FakeSignOutCLI: @unchecked Sendable {
    enum Behavior {
        case signsOut
        /// Exits 0 and changes nothing: a sign-out that did not take.
        case leavesLogin
        case exits(Int32)
        case timesOut
        case cannotStart
    }

    /// Shared with the runner's handler, which outlives this object when a
    /// test keeps only the machine.
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var behavior: Behavior
        init(_ behavior: Behavior) { self.behavior = behavior }
    }

    private let state: State
    let machine: FakeMachine

    var behavior: Behavior {
        get { state.lock.withLock { state.behavior } }
        set { state.lock.withLock { state.behavior = newValue } }
    }

    init(_ machine: FakeMachine, behavior: Behavior = .signsOut) {
        self.machine = machine
        let state = State(behavior)
        self.state = state
        machine.processes.refuseAllButAllowedProcesses()
        // Weak: the machine owns the runner that holds this handler.
        machine.processes.handler = { [weak machine] request in
            guard let machine else { throw ProcessError.couldNotStart("machine gone") }
            return try Self.run(request, behavior: state.lock.withLock { state.behavior }, on: machine)
        }
    }

    /// The sign-outs run so far; the engine also runs `claude --version`.
    var signOuts: [ProcessRequest] {
        machine.processes.runs.filter { $0.arguments == ["auth", "logout"] || $0.arguments == ["logout"] }
    }

    /// The commands where the CLI search finds them.
    func install(_ providers: [Provider] = [.claude, .codex], in folder: String = "/opt/homebrew/bin") {
        for provider in providers { machine.installCommand(provider.rawValue, in: folder) }
    }

    private static func run(_ request: ProcessRequest, behavior: Behavior, on machine: FakeMachine) throws -> ProcessResult {
        switch behavior {
        case .timesOut: throw ProcessError.timedOut
        case .cannotStart: throw ProcessError.couldNotStart("no such file")
        case .exits(let code): return ProcessResult(exitCode: code, stdout: Data())
        case .leavesLogin: return ProcessResult(exitCode: 0, stdout: Data())
        case .signsOut: break
        }
        let variables = request.environment ?? [:]
        let fm = FileManager.default
        if request.arguments == ["auth", "logout"] {
            let home = variables["CLAUDE_CONFIG_DIR"] ?? machine.home + "/.claude"
            machine.keychain.items[ClaudeKeychainService.name(home: home, homeDirectory: machine.home)] = nil
            try? fm.removeItem(atPath: home + "/.credentials.json")
            if !fm.fileExists(atPath: home) {
                try fm.createDirectory(atPath: home + "/backups", withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: URL(fileURLWithPath: home + "/.claude.json"))
            }
            return ProcessResult(exitCode: 0, stdout: Data("Successfully logged out from your Anthropic account.\n".utf8))
        }
        if request.arguments == ["logout"] {
            let home = variables["CODEX_HOME"] ?? machine.home + "/.codex"
            try? fm.removeItem(atPath: home + "/auth.json")
            if fm.fileExists(atPath: home) {
                for name in ["auth.json.lock", "auth.lock"] { fm.createFile(atPath: home + "/" + name, contents: Data()) }
                try? fm.createDirectory(atPath: home + "/tmp", withIntermediateDirectories: true)
            }
            return ProcessResult(exitCode: 0, stdout: Data())
        }
        if request.arguments == ["--version"] {
            return ProcessResult(exitCode: 0, stdout: Data("2.1.339 (Claude Code)\n".utf8))
        }
        return ProcessResult(exitCode: 2, stdout: Data())
    }
}
