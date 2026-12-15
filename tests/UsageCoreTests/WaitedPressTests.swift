import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// A press that waited for the try before of its folder goes on when that try
/// only moved its folder away, so the plan now makes the folder.
@Suite(.serialized, .timeLimit(.minutes(1))) struct WaitedPressPlanTests {
    func pressAfterEarlierFlowEnded(waited: Bool) async throws -> (plan: AccountCreationPlan?, form: NewAccountForm, fixture: NewAccountFolderCleanupTests) {
        let fixture = NewAccountFolderCleanupTests()
        let prior = try await fixture.press(.codex, "again")
        let run = prior.beginRun()
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "again", accounts: [])
        let before = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        let accepted = form.accept(before, for: edit)
        try #require(accepted && before.plan?.createsFolder == false)
        let press = try #require(form.submission)
        if waited { form.waitForEarlierFlow(press) }
        _ = await prior.ended(run, .cancelled, accounts: { [] })
        await NewAccountFolder.waitForEarlierFlows(at: prior.path)
        form.endWait()
        let fresh = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        try #require(fresh.plan?.createsFolder == true)
        let flow = NewAccountFolder(creation: fixture.creation, maker: fixture.maker)
        let plan = try form.startLogin(after: fresh, for: press, accounts: [], creation: fixture.creation, maker: flow)
        return (plan, form, fixture)
    }

    @Test func aPressThatWaitedGoesOnToMakeTheFolder() async throws {
        let (plan, form, fixture) = try await pressAfterEarlierFlowEnded(waited: true)
        #expect(plan?.createsFolder == true)
        #expect(form.sheet.problem == nil)
        #expect(fixture.maker.log.first == .folder(fixture.machine.home + "/.codex-again"))
    }

    @Test func aPressThatDidNotWaitIsAskedAgain() async throws {
        let (plan, form, _) = try await pressAfterEarlierFlowEnded(waited: false)
        #expect(plan == nil)
        #expect(form.sheet.problem == AddAccountSheet.planChanged)
        #expect(form.submission != nil)
    }
}

/// A press's wait for an earlier flow excuses only that press's first look,
/// and only a plan that changed by the old folder going away.
@Suite(.serialized, .timeLimit(.minutes(1))) struct WaitedPressScopeTests {
    @Test func aNewSharedLinkDuringTheWaitAsksForAnotherPress() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let prior = try await fixture.press(.codex, "again")
        let run = prior.beginRun()
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "again", accounts: [])
        let before = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        let accepted = form.accept(before, for: edit)
        try #require(accepted)
        try #require(before.plan?.createsFolder == false && before.plan?.links.isEmpty == true)
        let press = try #require(form.submission)
        form.waitForEarlierFlow(press)
        fixture.machine.makeShared(".codex/config.toml")
        _ = await prior.ended(run, .cancelled, accounts: { [] })
        await NewAccountFolder.waitForEarlierFlows(at: prior.path)
        form.endWait()
        let fresh = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        try #require(fresh.plan?.createsFolder == true && fresh.plan?.links.map(\.name) == ["config.toml"])
        let made = fixture.maker.log.count
        let flow = NewAccountFolder(creation: fixture.creation, maker: fixture.maker)
        let plan = try form.startLogin(after: fresh, for: press, accounts: [], creation: fixture.creation, maker: flow)
        #expect(plan == nil)
        #expect(form.sheet.problem == AddAccountSheet.planChanged)
        #expect(fixture.maker.log.count == made)
        #expect(!fixture.exists(prior.path + "/config.toml"))
    }

    @Test func aSecondPressOfTheSameEditGetsNoWait() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let prior = try await fixture.press(.codex, "again")
        let run = prior.beginRun()
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "again", accounts: [])
        let accepted = form.accept(await fixture.creation.sheet(provider: .codex, name: "again", accounts: []), for: edit)
        try #require(accepted)
        let first = try #require(form.submission)
        form.waitForEarlierFlow(first)
        fixture.machine.makeShared(".codex/config.toml")
        form.endWait()
        // The earlier flow still holds its folder: the first press's plan changed otherwise.
        let changed = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        let one = try form.startLogin(after: changed, for: first, accounts: [], creation: fixture.creation, maker: fixture.maker)
        try #require(one == nil && form.sheet.problem == AddAccountSheet.planChanged)
        _ = await prior.ended(run, .cancelled, accounts: { [] })
        try #require(!NewAccountFolder.isEarlierFlowOpen(at: prior.path))
        let second = try #require(form.submission)
        let fresh = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        try #require(fresh.plan?.createsFolder == true)
        let made = fixture.maker.log.count
        let flow = NewAccountFolder(creation: fixture.creation, maker: fixture.maker)
        let two = try form.startLogin(after: fresh, for: second, accounts: [], creation: fixture.creation, maker: flow)
        #expect(two == nil)
        #expect(form.sheet.problem == AddAccountSheet.planChanged)
        #expect(fixture.maker.log.count == made)
    }
}
