import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// Which Claude credential answers, and that none is ever written (AC-5, ADR 0001).
/// The winning credential is observed in the Authorization header of the usage request.
@Suite struct ClaudeCredentialTests {
    static let expiry: Double = 1_796_130_071_781

    let machine = FakeMachine()

    init() {
        machine.makeClaudeHome()
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
    }

    func refresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    var bearerTokens: [String?] { machine.http.requests.map { $0.headers["Authorization"] } }

    func writeFileStore(_ object: Any) {
        machine.writeJSON(object, to: machine.claudeHome + "/.credentials.json")
    }

    func writeFileStore(raw: String) {
        try! raw.write(toFile: machine.claudeHome + "/.credentials.json", atomically: true, encoding: .utf8)
    }

    // MARK: Which store answers

    @Test func onATieTheKeychainAnswers() async {
        machine.keychainCredential(Claude.oauth(token: "from-keychain", expiresAtMs: Self.expiry))
        writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file", expiresAtMs: Self.expiry)])

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-keychain"])
    }

    @Test func aFileStoreThatExpiresLaterWinsOverTheKeychain() async {
        machine.keychainCredential(Claude.oauth(token: "from-keychain", expiresAtMs: Self.expiry - 1))
        writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file", expiresAtMs: Self.expiry)])

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-file"])
    }

    @Test func aKeychainItemThatExpiresLaterWinsOverTheFileStore() async {
        machine.keychainCredential(Claude.oauth(token: "from-keychain", expiresAtMs: Self.expiry + 1))
        writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file", expiresAtMs: Self.expiry)])

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-keychain"])
    }

    @Test func aFileStoreWithNoExpiryCannotDisplaceTheKeychain() async {
        machine.keychainCredential(Claude.oauth(token: "from-keychain"))
        writeFileStore(["claudeAiOauth": ["accessToken": "from-file"]])

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-keychain"])
    }

    @Test func aBrokenFileStoreLeavesTheKeychainAnswerStanding() async {
        machine.keychainCredential(Claude.oauth(token: "from-keychain"))
        writeFileStore(raw: "{ this is not json")

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-keychain"])
    }

    @Test func theFileStoreAnswersWhenTheKeychainHasNoItem() async {
        writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file")])

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-file"])
    }

    @Test func aKeychainBlobWithoutTheOAuthFieldFallsThroughToTheFile() async {
        machine.keychain.items["Claude Code-credentials"] = .found(#"{"somethingElse": {}}"#)
        writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file")])

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-file"])
    }

    @Test func keychainOutputThatIsNotJSONFallsThroughToTheFile() async {
        machine.keychain.items["Claude Code-credentials"] = .found("not json at all")
        writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file")])

        _ = await refresh()

        #expect(bearerTokens == ["Bearer from-file"])
    }

    @Test(arguments: [
        "absent",
        "unreadable",
        "no oauth field",
    ])
    func withNoCredentialAnywhereTheFolderIsNoAccountAndNothingIsRequested(fileStore: String) async {
        switch fileStore {
        case "unreadable": writeFileStore(raw: "{ this is not json")
        case "no oauth field": writeFileStore(["somethingElse": [:]])
        default: break
        }

        let snapshot = await refresh()

        #expect(machine.http.requestCount == 0)
        #expect(snapshot.accounts.isEmpty)
    }

    /// A prompt means the item exists but nobody can answer; the file store's copy
    /// may be stale, so it must not stand in.
    @Test func aBlockedKeychainReadIsNotAnsweredByTheFileStore() async {
        machine.keychain.items["Claude Code-credentials"] = .blocked
        writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file")])

        _ = await refresh()

        #expect(machine.http.requestCount == 0)
        #expect(machine.log.text.contains("keychain read timed out"))
    }

    // MARK: Expiry and 401

    @Test func anExpiredTokenIsNotSentAndTheLoginReadsExpired() async {
        machine.keychainCredential(Claude.oauth(expiresAtMs: FakeMachine.sampleMoment.timeIntervalSince1970 * 1000 - 1))

        let snapshot = await refresh()

        #expect(machine.http.requestCount == 0)
        #expect(snapshot.accounts.map(\.problem) == [.loginExpired])
    }

    @Test func aRejectedTokenReadsAsAnExpiredLogin() async {
        machine.keychainCredential(Claude.oauth())
        machine.http.reply(to: Claude.usageURL, status: 401, body: Data("{}".utf8))

        let snapshot = await refresh()

        #expect(snapshot.accounts.map(\.problem) == [.loginExpired])
    }

    // MARK: Read-only

    @Test(arguments: ["keychain", "file", "both", "neither", "blocked"])
    func readingNeverWritesAClaudeCredential(stores: String) async {
        let before = (try? Data(contentsOf: URL(fileURLWithPath: machine.claudeHome + "/.credentials.json")))
        if stores == "keychain" || stores == "both" { machine.keychainCredential(Claude.oauth()) }
        if stores == "blocked" { machine.keychain.items["Claude Code-credentials"] = .blocked }
        if stores == "file" || stores == "both" {
            writeFileStore(["claudeAiOauth": Claude.oauth(token: "from-file", expiresAtMs: Self.expiry + 5)])
        }
        let fileBefore = (try? Data(contentsOf: URL(fileURLWithPath: machine.claudeHome + "/.credentials.json"))) ?? before

        _ = await refresh()
        _ = await refresh()

        #expect(machine.writesUnderHome.isEmpty)
        #expect(machine.processes.runs.isEmpty)
        #expect((try? Data(contentsOf: URL(fileURLWithPath: machine.claudeHome + "/.credentials.json"))) == fileBefore)
    }

    // MARK: Keychain item names

    @Test func theDefaultAccountUsesTheBareServiceName() async {
        machine.keychainCredential(Claude.oauth())

        _ = await refresh()

        #expect(machine.keychain.servicesRead == ["Claude Code-credentials"])
    }

    @Test func anotherHomeAddsTheFirstEightHexDigitsOfTheSHA256OfItsPath() {
        // shasum -a 256 of the bytes "/Users/tester/.claude-sub"
        #expect(ClaudeKeychainService.name(home: "/Users/tester/.claude-sub", homeDirectory: "/Users/tester")
                == "Claude Code-credentials-d8f8e7c2")
        #expect(ClaudeKeychainService.name(home: "/Users/tester/.claude", homeDirectory: "/Users/tester")
                == "Claude Code-credentials")
    }

    @Test func thePathIsHashedInNFC() {
        let decomposed = "/Users/tester/.claude-cafe\u{301}"
        // shasum -a 256 of the NFC bytes "/Users/tester/.claude-caf\xc3\xa9"
        #expect(ClaudeKeychainService.name(home: decomposed, homeDirectory: "/Users/tester")
                == "Claude Code-credentials-7c53806c")
    }

    @Test func theCredentialStoreAsksTheKeychainUnderTheHashedNameForAnotherHome() async {
        let sub = machine.home + "/.claude-sub"
        machine.makeClaudeHome(at: sub)
        let service = ClaudeKeychainService.name(home: sub, homeDirectory: machine.home)
        machine.keychainCredential(Claude.oauth(token: "sub-token"), service: service)

        let oauth = await ClaudeCredentialStore(environment: machine.environment).read(home: sub)

        #expect(service != "Claude Code-credentials")
        #expect(machine.keychain.servicesRead == [service])
        #expect(oauth?.accessToken == "sub-token")
    }
}

/// The live Keychain reader, driven through a fake process runner: never the real Keychain.
@Suite struct SecurityCLIKeychainTests {
    @Test func itAsksTheSignedSecurityToolForThePasswordOnly() async {
        let processes = FakeProcessRunner()
        processes.handler = { _ in ProcessResult(exitCode: 0, stdout: Data("{\"a\":1}\n".utf8)) }

        let read = await SecurityCLIKeychain(processes: processes).readGenericPassword(service: "Claude Code-credentials")

        #expect(read == .found("{\"a\":1}"))
        #expect(processes.runs.map(\.executable) == ["/usr/bin/security"])
        #expect(processes.runs.map(\.arguments) == [["find-generic-password", "-s", "Claude Code-credentials", "-w"]])
    }

    @Test func exitFortyFourMeansNoItem() async {
        let processes = FakeProcessRunner()
        processes.handler = { _ in ProcessResult(exitCode: 44, stdout: Data()) }

        #expect(await SecurityCLIKeychain(processes: processes).readGenericPassword(service: "x") == .notFound)
    }

    @Test func aReadThatTimesOutIsBlockedRatherThanMissing() async {
        let processes = FakeProcessRunner()
        processes.handler = { _ in throw ProcessError.timedOut }

        #expect(await SecurityCLIKeychain(processes: processes).readGenericPassword(service: "x") == .blocked)
    }
}
