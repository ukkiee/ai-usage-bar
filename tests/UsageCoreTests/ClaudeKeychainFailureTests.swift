import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// A Keychain read that fails for another reason than a missing item (`security`
/// exiting with anything but 0 or 44) says nothing about whether the login is
/// there, so the Account stays and reads as not connected (spec 4.14).
@Suite struct ClaudeKeychainFailureTests {
    let machine = FakeMachine()

    init() {
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
    }

    /// The live `security` adapter over the fake process runner.
    func refresh(securityExit: Int32) async -> Snapshot {
        machine.processes.handler = { _ in ProcessResult(exitCode: securityExit, stdout: Data()) }
        var environment = machine.environment
        environment.keychain = SecurityCLIKeychain(processes: machine.processes)
        return await UsageEngine(environment: environment).refresh()
    }

    @Test func aFailedKeychainReadWithNoFileStoreKeepsTheAccountAsNotConnected() async throws {
        machine.makeClaudeHome()

        let snapshot = await refresh(securityExit: 36)

        let account = try #require(snapshot.accounts.first)
        #expect(snapshot.accounts.count == 1)
        #expect(account.health(at: machine.clock.now()) == .connectionFailed)
        #expect(machine.http.requests.isEmpty)
        #expect(machine.terminal.requests.isEmpty)
    }

    @Test func aFailedKeychainReadLeavesAFileStoreToAnswer() async {
        machine.makeClaudeHome(fileCredential: Claude.oauth(token: "from-file"))

        _ = await refresh(securityExit: 36)

        #expect(machine.http.requests.map { $0.headers["Authorization"] } == ["Bearer from-file"])
    }

    @Test func aMissingKeychainItemWithNoFileStoreIsStillNoAccount() async {
        machine.makeClaudeHome()

        let snapshot = await refresh(securityExit: 44)

        #expect(snapshot.accounts.isEmpty)
    }
}
