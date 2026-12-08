import Foundation

/// Why a sign-out did not count. Each is logged; the screens show one line
/// whatever it was (spec 4.5).
public enum SignOutFailure: Equatable, Sendable {
    /// No `claude` or `codex` where the CLI search looks: nothing ran.
    case noCommand
    case couldNotStart(String)
    /// Still running at `CLISignOut.timeout`.
    case timedOut
    case exitCode(Int32)
    /// The CLI exited 0 but the folder still reads as signed in.
    case loginRemains
    /// The CLI exited 0 but the folder could not be read back: a Keychain
    /// that is blocked or failing, or a login file that cannot be read.
    case unconfirmed(String)
}

public enum SignOutResult: Equatable, Sendable {
    case signedOut
    case failed(SignOutFailure)
}

/// Signs one folder out through its Provider CLI, `claude auth logout` or
/// `codex logout`, then reads the folder back the usual read-only way
/// (spec 4.3, 4.4). The CLI deletes its own credential; the app only reads
/// (ADR 0001, ADR 0004). An exit code of 0 proves nothing by itself: both
/// CLIs exit 0 when nothing was signed in.
public struct CLISignOut: Sendable {
    /// Seconds the CLI gets before it is stopped and the sign-out fails.
    public static let timeout: Double = 30

    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    /// Runs the CLI once, never on a pseudo-terminal, and counts the sign-out
    /// only when it exited 0 and no login reads back for `home`.
    public func run(_ provider: Provider, home: String) async -> SignOutResult {
        guard let command = CLILogin(environment: environment).findCommand(provider) else {
            return failed(.noCommand, home: home)
        }
        let result: ProcessResult
        do {
            result = try await environment.processes.run(request(provider, home: home, command: command))
        } catch ProcessError.timedOut {
            return failed(.timedOut, home: home)
        } catch {
            return failed(.couldNotStart(String(describing: error)), home: home)
        }
        guard result.exitCode == 0 else { return failed(.exitCode(result.exitCode), home: home) }
        if let left = await loginLeft(provider, home: home) { return failed(left, home: home) }
        environment.log.log("sign-out: \(home): signed out")
        return .signedOut
    }

    /// The home goes in the provider's variable exactly as written, never
    /// resolved: Claude Code names its Keychain item after that spelling. The
    /// command's own folder leads PATH, as for a login (`CLILogin.request`):
    /// a CLI installed as a script needs its interpreter.
    func request(_ provider: Provider, home: String, command: String) -> ProcessRequest {
        var variables = environment.variables.filter { key, _ in
            key != "CLAUDECODE" && key != "CLAUDE_CONFIG_DIR" && !key.hasPrefix("CLAUDE_CODE_") && key != "CODEX_HOME"
        }
        let isDefault = home == environment.homeDirectory + "/." + provider.rawValue
        let arguments: [String]
        switch provider {
        case .claude:
            arguments = ["auth", "logout"]
            if !isDefault { variables["CLAUDE_CONFIG_DIR"] = home }
        case .codex:
            arguments = ["logout"]
            if !isDefault { variables["CODEX_HOME"] = home }
        }
        let path = (environment.variables["PATH"] ?? "").split(separator: ":").map(String.init)
        var folders: [String] = []
        for folder in [(command as NSString).deletingLastPathComponent] + path + ["/opt/homebrew/bin", "/usr/local/bin"] where !folders.contains(folder) {
            folders.append(folder)
        }
        variables["PATH"] = folders.joined(separator: ":")
        return ProcessRequest(executable: command, arguments: arguments, environment: variables,
                              currentDirectory: environment.homeDirectory, timeout: Self.timeout)
    }

    /// Why `home` does not read as signed out, or nil when no login is left.
    /// Claude: no Keychain item under that spelling (`notFound`, nothing else)
    /// and no token in `.credentials.json`. Codex: no `auth.json`, or one
    /// without `tokens`.
    func loginLeft(_ provider: Provider, home: String) async -> SignOutFailure? {
        switch provider {
        case .claude:
            let service = ClaudeKeychainService.name(home: home, homeDirectory: environment.homeDirectory)
            switch await environment.keychain.readGenericPassword(service: service) {
            case .notFound: break
            case .found: return .loginRemains
            case .blocked: return .unconfirmed("keychain blocked")
            case .failed(let why): return .unconfirmed("keychain: \(why)")
            }
            return fileLeft(home + "/.credentials.json") { blob in
                let oauth = blob["claudeAiOauth"] as? [String: Any]
                return ["accessToken", "refreshToken"].contains { !((oauth?[$0] as? String) ?? "").isEmpty }
            }
        case .codex:
            return fileLeft(home + "/auth.json") { blob in blob["tokens"] is [String: Any] }
        }
    }

    /// A login file read back: none there, or one whose JSON `holdsLogin`
    /// does not accept, is no login; one that cannot be read is unconfirmed.
    /// A file that is not a JSON object holds no login, as the usual read sees it.
    private func fileLeft(_ path: String, holdsLogin: ([String: Any]) -> Bool) -> SignOutFailure? {
        let files = environment.files
        switch files.presence(atPath: path) {
        case .absent: return nil
        case .unknown: return .unconfirmed("\((path as NSString).lastPathComponent) could not be looked at")
        case .present: break
        }
        let data: Data
        do {
            data = try files.contents(atPath: path)
        } catch {
            return .unconfirmed("\((path as NSString).lastPathComponent) could not be read: \(error)")
        }
        guard let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return holdsLogin(blob) ? .loginRemains : nil
    }

    private func failed(_ failure: SignOutFailure, home: String) -> SignOutResult {
        environment.log.log("sign-out: \(home): not signed out (\(failure))")
        return .failed(failure)
    }
}
