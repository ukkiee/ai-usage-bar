import Testing
import UsageCore

/// How the Reset Credit popover moves over its chip (spec 4.15 칩): it grows
/// up out of its tail on the chip, or only fades in with reduced motion, and
/// the list read after it opens never makes it unroll downward.
@Suite struct ResetCreditPopoverMotionTests {
    @Test func thePopoverGrowsUpFromItsTailUnlessMotionIsReduced() {
        #expect(ResetCreditPopoverMotion.opening(reduceMotion: false) == .growFromTail)
        #expect(ResetCreditPopoverMotion.opening(reduceMotion: true) == .fadeOnly)
        #expect(ResetCreditPopoverMotion.fadeDuration == 0.15)
    }

    @Test func aSizeChangeAfterTheListIsReadDoesNotAnimate() {
        #expect(ResetCreditPopoverMotion.animatesResize == false)
    }

    typealias Lines = ResetCreditPopoverTests

    static func items(_ count: Int) -> [ResetCreditItem] {
        (0..<count).map { ResetCreditItem(id: "c\($0)", kind: .weekly, expiresAt: Lines.at("2026-12-09 14:00:00")) }
    }

    /// The opening as the engine draws it: nothing read, then reading, then
    /// the list. The popover opens as tall as the list it will hold.
    @Test func thePopoverOpensAtTheListsHeightAndTheListDoesNotResizeIt() throws {
        let opened = try #require(Lines.line(nil, count: 2))
        let reading = try #require(Lines.line(nil, count: 2, loading: true))
        let read = try #require(Lines.line(Self.items(2), count: 2))

        #expect(opened.rows.isEmpty && opened.statusText == "불러오는 중…")
        #expect(ResetCreditPopoverMotion.rowSlots(for: opened) == 2)
        #expect(ResetCreditPopoverMotion.rowSlots(for: read) == 2)
        #expect(ResetCreditPopoverMotion.resizes([opened, reading, read]) == [])
    }

    @Test func aFailedReadKeepsTheHeightItOpenedAt() throws {
        let opened = try #require(Lines.line(nil, count: 3))
        let failed = try #require(Lines.line(nil, count: 3, failed: true))

        #expect(failed.statusText == "목록을 불러오지 못했어요")
        #expect(ResetCreditPopoverMotion.resizes([opened, failed]) == [])
    }

    @Test func aListLongerThanTheCountGrowsItOnceUpward() throws {
        let opened = try #require(Lines.line(nil, count: 1))
        let read = try #require(Lines.line(Self.items(2), count: 1))

        #expect(ResetCreditPopoverMotion.resizes([opened, read]) == [1])
    }

    @Test func theRoomKeptBeforeTheListIsCapped() {
        #expect(ResetCreditPopoverMotion.reservedRowsCap == 6)
        #expect(ResetCreditPopoverMotion.rowSlots(rows: 0, count: Int.max) == 6)
        #expect(ResetCreditPopoverMotion.rowSlots(rows: 0, count: nil) == 0)
        #expect(ResetCreditPopoverMotion.rowSlots(rows: 8, count: 2) == 8)
    }

    @Test func theListIsAskedForOnceTheOpeningEnds() {
        #expect(ResetCreditPopoverMotion.readStartLimit == 0.5)
    }

    @Test func thePopoverSitsOnTheChipsTopEdgeInEitherCoordinateSystem() {
        #expect(ResetCreditPopoverMotion.chipTopEdge(anchorIsFlipped: false) == .maxY)
        #expect(ResetCreditPopoverMotion.chipTopEdge(anchorIsFlipped: true) == .minY)
    }
}
