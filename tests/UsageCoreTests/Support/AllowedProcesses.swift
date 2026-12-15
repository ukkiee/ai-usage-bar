import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The processes the app may run around a removal, a removal without a
/// sign-out and a new Account's leftover-login cleanup: the Provider CLI's own
/// sign-out (`claude auth logout`, `codex logout`), a Keychain read, and the
/// engine's `claude --version`. The app writes or deletes no credential itself
/// (ADR 0001), so anything else, `security delete-generic-password` say, is
/// refused. Not seen here: a credential changed without a process, such as a
/// Security framework call made in the app itself.
enum AllowedProcesses {
    static func allows(_ request: ProcessRequest) -> Bool {
        let name = (request.executable as NSString).lastPathComponent
        switch (name, request.arguments) {
        case ("claude", ["auth", "logout"]), ("codex", ["logout"]), ("claude", ["--version"]):
            return true
        default:
            return request.executable == SecurityCLIKeychain.securityPath && request.arguments.first == "find-generic-password"
        }
    }
}

extension FakeProcessRunner {
    /// Records a test issue for every process outside `AllowedProcesses`, at
    /// the run itself, whatever handler a test puts in front of the CLI.
    func refuseAllButAllowedProcesses() {
        allows = AllowedProcesses.allows
    }
}
