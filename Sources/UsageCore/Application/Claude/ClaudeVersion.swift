import Foundation

/// The installed Claude Code's version, which its Reset Credit requests carry
/// in their User-Agent: `claude --version` run on the `claude` that a
/// Delegated Refresh would start. It reads no credential.
struct ClaudeVersion {
    let environment: Environment

    static let timeout: Double = 10

    /// nil when there is no `claude`, it fails, or it prints no version.
    func read() async -> String? {
        guard let claude = DelegatedRefresh(environment: environment).findClaude() else { return nil }
        var variables = environment.variables
        variables["DISABLE_AUTOUPDATER"] = "1"
        do {
            let result = try await environment.processes.run(ProcessRequest(executable: claude, arguments: ["--version"], environment: variables, timeout: Self.timeout))
            guard result.exitCode == 0 else {
                environment.log.log("claude --version exited \(result.exitCode)")
                return nil
            }
            return Self.parse(String(decoding: result.stdout, as: UTF8.self))
        } catch {
            environment.log.log("claude --version did not run: \(error)")
            return nil
        }
    }

    /// The first word that starts with numbers between dots, up to where they
    /// end: "2.1.334 (Claude Code)" is "2.1.334", "2.2.0-beta" is "2.2.0".
    static func parse(_ output: String) -> String? {
        for word in output.split(whereSeparator: { $0.isWhitespace }) {
            var number = String(word.prefix { $0 == "." || ($0.isASCII && $0.isNumber) })
            while number.hasSuffix(".") { number.removeLast() }
            let parts = number.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) { return number }
        }
        return nil
    }
}
