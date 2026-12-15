import Foundation
import Testing
@testable import UsageCore

/// The Reset Credit line is a row of its own under the Window rows: the name
/// "Reset credits" on the left, the chip "N available" (or a dimmed "None") on
/// the right, and the chip's VoiceOver name "Reset credits, N available";
/// the panel passes them on as made.
@Suite struct ResetCreditChipNameTests {
    static let nine = PanelModelTests.nine
    static let seoul = PanelModelTests.seoul

    static func account(count: Int?) -> AccountSnapshot {
        var account = PanelModelTests.account([UsageWindow(id: UsageWindow.weeklyID, used: 10)], name: "codex", provider: .codex)
        account.resetCredits = count
        account.resetCreditList = ResetCreditList(items: [])
        return account
    }

    @Test(arguments: [(2, "2회 사용 가능", "한도 재설정 2회 사용 가능", true), (1, "1회 사용 가능", "한도 재설정 1회 사용 가능", true), (0, "0회", "한도 재설정 0회 사용 가능", false)])
    func theLineNamesItsChipByItself(count: Int, chip: String, name: String, opens: Bool) throws {
        let line = PanelResetCredits(account: Self.account(count: count), count: count, now: Self.nine, timeZone: Self.seoul)

        #expect(PanelResetCredits.screenTitle == "한도 재설정")
        #expect(line.count == count)
        #expect(line.chipText == chip)
        #expect(line.accessibilityLabel == name)
        #expect(line.isChipEnabled == opens)
        let shown = try #require(PanelModel(snapshot: Snapshot(accounts: [Self.account(count: count)]), now: Self.nine, timeZone: Self.seoul).accounts.first?.resetCreditLine)
        #expect(shown.chipText == chip)
        #expect(shown.accessibilityLabel == name)
    }

    @Test func aCountNotKnownIsNamedWithoutOne() {
        let line = PanelResetCredits(account: Self.account(count: nil), count: nil, now: Self.nine, timeZone: Self.seoul)

        #expect(line.chipText == "")
        #expect(line.accessibilityLabel == "한도 재설정")
    }

    /// The line's name sits in the left column but is not a Window name: the
    /// column is as wide with the line as without it.
    @Test func theLineDoesNotWidenTheLeftColumn() throws {
        let with = try #require(PanelModel(snapshot: Snapshot(accounts: [Self.account(count: 2)]), now: Self.nine, timeZone: Self.seoul).accounts.first)
        var plain = Self.account(count: nil)
        plain.resetCreditList = ResetCreditList(items: nil)
        let without = try #require(PanelModel(snapshot: Snapshot(accounts: [plain]), now: Self.nine, timeZone: Self.seoul).accounts.first)
        func column(_ account: PanelAccount) -> Double {
            AccountHeadGrid.leftColumn([AccountHeadGrid.Block(logo: 0, windowNames: account.windows.map { Double($0.name.count) * 7 })], limit: 100)
        }

        #expect(with.resetCreditLine != nil && without.resetCreditLine == nil)
        #expect(!with.windows.map(\.name).contains(PanelResetCredits.screenTitle))
        #expect(column(with) == column(without))
    }

    @Test func theMenuAndTheSpokenSharesKeepTheirWords() {
        #expect(UsageShown.allCases.map(\.menuName) == ["남은 양", "사용한 양"])
        #expect(UsageShown.allCases.map(MenuBarAccessibility.word) == ["남음", "사용"])
    }
}
