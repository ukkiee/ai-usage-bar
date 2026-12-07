import Foundation
import Testing
@testable import UsageCore

/// The Account block's two columns (spec 4.8 계정 블록 머리): the logo above the Window
/// names on the left, the name, email and bars starting at one x on the right,
/// the same x in every block shown.
@Suite struct AccountHeadGridTests {
    /// With the email line the logo sits a little inside the two lines
    /// (32 points), at 28, so it does not outweigh the name.
    @Test func logoSitsJustInsideTheNameAndEmailLines() {
        #expect(AccountHeadGrid.logoSide(nameLine: 16, emailLine: 13) == 28)
        #expect(AccountHeadGrid.logoSide(nameLine: 16, emailLine: 13, nameEmailSpacing: 3) == 16 + 3 + 13 - AccountHeadGrid.emailLogoInset)
        #expect(AccountHeadGrid.emailLogoInset == 4)
    }

    /// The 28-point logo is narrower than "5시간" (30), so the Window names set
    /// the left column and the name and bars start 2 points further left than
    /// beside a 32-point logo. Without the email line the logo stays 16.
    @Test func smallerLogoLetsTheWindowNamesSetTheColumn() {
        let withEmail = AccountHeadGrid.logoSide(nameLine: 16, emailLine: 13)
        let withoutEmail = AccountHeadGrid.logoSide(nameLine: 16, emailLine: nil)
        let blocks = [
            AccountHeadGrid.Block(logo: withEmail, windowNames: [30, 22]),
            AccountHeadGrid.Block(logo: withoutEmail, windowNames: [30, 22]),
        ]
        let column = AccountHeadGrid.leftColumn(blocks, limit: 99)
        #expect(column == 30)
        #expect(AccountHeadGrid.rightColumnStart(leftColumn: column) == 40)
        #expect(withoutEmail == 16)
    }

    @Test func logoTakesTheNameLineWithoutAnEmail() {
        #expect(AccountHeadGrid.logoSide(nameLine: 16, emailLine: nil) == 16)
    }

    @Test func wideLogoSetsTheLeftColumn() {
        let blocks = [AccountHeadGrid.Block(logo: 32, windowNames: [30, 25])]
        #expect(AccountHeadGrid.leftColumn(blocks, limit: 99) == 32)
    }

    @Test func wideWindowNameSetsTheLeftColumn() {
        let blocks = [AccountHeadGrid.Block(logo: 32, windowNames: [30, 25, 48])]
        #expect(AccountHeadGrid.leftColumn(blocks, limit: 99) == 48)
    }

    /// One Account's long model name moves every block's names and bars, so
    /// they all start at one x.
    @Test func everyBlockSharesTheWidestColumn() {
        let blocks = [
            AccountHeadGrid.Block(logo: 32, windowNames: [30, 25]),
            AccountHeadGrid.Block(logo: 16, windowNames: [30, 25, 48]),
            AccountHeadGrid.Block(logo: 32, windowNames: []),
        ]
        #expect(AccountHeadGrid.leftColumn(blocks, limit: 99) == 48)
        #expect(AccountHeadGrid.leftColumn(blocks.reversed(), limit: 99) == 48)
        #expect(AccountHeadGrid.rightColumnStart(leftColumn: 48) == 48 + AccountHeadGrid.gap)
    }

    @Test func noBlocksTakeNoColumn() {
        #expect(AccountHeadGrid.leftColumn([], limit: 99) == 0)
    }

    /// The common names (Sonnet, the widest, is 42 points) widen the column;
    /// one past `commonNameLimit` does not, and goes on its own line.
    @Test func longNameGetsItsOwnLine() {
        #expect(AccountHeadGrid.commonNameLimit == 48)
        let blocks = [
            AccountHeadGrid.Block(logo: 32, windowNames: [30, 22, 42]),
            AccountHeadGrid.Block(logo: 32, windowNames: [30, 22, 132]),
        ]
        let column = AccountHeadGrid.leftColumn(blocks, limit: 99)
        #expect(column == 42)
        #expect(AccountHeadGrid.leftColumn(blocks.reversed(), limit: 99) == 42)
        #expect(AccountHeadGrid.hasOwnLine(nameWidth: 132, leftColumn: column))
        #expect(!AccountHeadGrid.hasOwnLine(nameWidth: 42, leftColumn: column))
        #expect(!AccountHeadGrid.hasOwnLine(nameWidth: 30, leftColumn: column))
    }

    /// A name just past the cap leaves the column at the logo's width, the
    /// same x in the block that has it and the one that does not.
    @Test func nameJustPastTheCapLeavesTheLogoColumn() {
        let blocks = [
            AccountHeadGrid.Block(logo: 32, windowNames: [30, 49]),
            AccountHeadGrid.Block(logo: 32, windowNames: [30, 22]),
        ]
        #expect(AccountHeadGrid.leftColumn(blocks, limit: 99) == 32)
        #expect(AccountHeadGrid.hasOwnLine(nameWidth: 49, leftColumn: 32))
    }

    /// Under a limit tighter than the cap, a name past the limit goes on its
    /// own line rather than squeeze the bar under its shortest length; the
    /// logo still fits whole.
    @Test func nameStopsAtTheLimit() {
        let blocks = [AccountHeadGrid.Block(logo: 32, windowNames: [45])]
        #expect(AccountHeadGrid.leftColumn(blocks, limit: 46) == 45)
        #expect(AccountHeadGrid.leftColumn(blocks, limit: 40) == 32)
        #expect(AccountHeadGrid.leftColumn(blocks, limit: 20) == 32)
    }

    /// What is left of a row once the bar keeps its shortest length and the
    /// percent and reset columns are whole: 348 − 4 gaps − 8 − 76 − 85 − 40.
    @Test func limitLeavesTheBarItsShortestLength() {
        let limit = AccountHeadGrid.leftColumnLimit(rowWidth: 348, percentColumn: 76, resetColumn: 85)
        #expect(limit == 348 - 4 * AccountHeadGrid.gap - AccountHeadGrid.resetSpacer - 76 - 85 - AccountHeadGrid.shortestTrack)
        #expect(AccountHeadGrid.gap == 10)
        #expect(AccountHeadGrid.shortestTrack == 40)
    }
}
