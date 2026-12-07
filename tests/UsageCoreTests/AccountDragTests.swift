import Foundation
import Testing
import UsageCore

/// A drag of an Account row by its ≡ handle in the settings screen: where the
/// lifted card and the gap it leaves go as the pointer moves, and what a drop
/// or a cancel saves.
@Suite struct AccountDragTests {
    let ids = ["/a", "/b", "/c", "/d"]
    /// Rows 40pt high with 2pt between them: row n starts at 42 × n.
    let layout = AccountDrag.Layout(rowHeight: 40, spacing: 2)

    func drag(_ id: String, to ys: Double?...) throws -> AccountDrag {
        var drag = try #require(AccountDrag(ids: ids, dragging: id))
        for y in ys { drag.pointer(at: y, layout: layout) }
        return drag
    }

    /// Drops the drag into the saved order the settings screen keeps and
    /// counts how often it saved.
    func dropped(_ drag: AccountDrag, saved order: [String]? = nil) -> (saves: Int, order: [String]) {
        var settings = AppSettings(order: order ?? ids)
        var saves = 0
        drag.drop { shown, source, destination in
            saves += 1
            settings.moveAccounts(shown, fromOffsets: source, toOffset: destination)
        }
        return (saves, settings.order)
    }

    @Test func theGhostStartsInTheDraggedRowsOwnPlace() throws {
        let drag = try drag("/a", to: 10)
        #expect(drag.shown == ["/a", "/b", "/c", "/d"])
        #expect(drag.gapIndex == 0)
    }

    @Test func theLowerHalfOfARowPutsTheGhostAfterIt() throws {
        let drag = try drag("/a", to: 42 + 30)
        #expect(drag.shown == ["/b", "/a", "/c", "/d"])
        #expect(drag.gapIndex == 1)
    }

    @Test func theUpperHalfOfARowPutsTheGhostBeforeIt() throws {
        let drag = try drag("/d", to: 42 + 5)
        #expect(drag.shown == ["/a", "/d", "/b", "/c"])
        #expect(drag.gapIndex == 1)
    }

    @Test func theGapBetweenRowsPutsTheGhostBetweenThem() throws {
        #expect(try drag("/d", to: 41).shown == ["/a", "/d", "/b", "/c"])
        #expect(try drag("/a", to: 2 * 42 - 1).shown == ["/b", "/a", "/c", "/d"])
    }

    @Test func aboveTheFirstRowIsTheTopAndBelowTheLastIsTheBottom() throws {
        #expect(try drag("/c", to: -5).shown == ["/c", "/a", "/b", "/d"])
        #expect(try drag("/a", to: 4 * 42 + 3).shown == ["/b", "/c", "/d", "/a"])
    }

    @Test func theGhostFollowsThePointerBothWays() throws {
        var drag = try drag("/a", to: 42 + 30)
        #expect(drag.shown == ["/b", "/a", "/c", "/d"])
        drag.pointer(at: 3 * 42 + 30, layout: layout)
        #expect(drag.shown == ["/b", "/c", "/d", "/a"])
        #expect(drag.gapIndex == 3)
        drag.pointer(at: 5, layout: layout)
        #expect(drag.shown == ["/a", "/b", "/c", "/d"])
    }

    @Test func aRowThatMovedAsideDoesNotBounceTheGhostBack() throws {
        // After the swap the pointer is over the ghost itself: it stays put.
        let drag = try drag("/a", to: 42 + 30, 42 + 30, 42 + 5)
        #expect(drag.shown == ["/b", "/a", "/c", "/d"])
    }

    @Test func leavingTheListShowsTheFirstOrderWithTheGapInItsOwnPlace() throws {
        let drag = try drag("/c", to: 30, nil)
        #expect(drag.shown == ids)
        #expect(drag.gapIndex == 2)
    }

    @Test func comingBackToTheListStartsFromTheFirstOrder() throws {
        // Off the list the rows are back in the first order, so over the
        // dragged row's own place the ghost stays there.
        let drag = try drag("/a", to: 3 * 42 + 30, nil, 30)
        #expect(drag.shown == ids)
        #expect(drag.gapIndex == 0)
    }

    @Test func aDropSavesOnceInTheOrderTheGhostShowed() throws {
        let drag = try drag("/a", to: 42 + 30, 3 * 42 + 30, 2 * 42 + 5)
        #expect(drag.shown == ["/b", "/c", "/a", "/d"])
        let result = dropped(drag)
        #expect(result.saves == 1)
        #expect(result.order == ["/b", "/c", "/a", "/d"])
    }

    @Test func aDropAtTheTopOrBottomSavesThatPlace() throws {
        #expect(dropped(try drag("/c", to: -5)).order == ["/c", "/a", "/b", "/d"])
        #expect(dropped(try drag("/a", to: 4 * 42 + 3)).order == ["/b", "/c", "/d", "/a"])
    }

    @Test func aDropOffTheListOrACancelSavesNothing() throws {
        let off = dropped(try drag("/a", to: 3 * 42 + 30, nil))
        #expect(off.saves == 0)
        #expect(off.order == ids)
        // Esc or a drop elsewhere ends the drag with no drop on the list.
        let cancelled = try drag("/a", to: 3 * 42 + 30)
        #expect(cancelled.shown == ["/b", "/c", "/d", "/a"])
        #expect(AccountDrag(ids: ids, dragging: "/a")?.shown == ids)
    }

    @Test func aDropInTheRowsOwnPlaceSavesNothing() throws {
        #expect(dropped(try drag("/b", to: 42 + 5)).saves == 0)
        #expect(dropped(try drag("/b", to: 42 + 30)).saves == 0)
        #expect(dropped(try drag("/b", to: 42 + 30, 3 * 42 + 30, 42 + 10)).saves == 0)
    }

    @Test func aHiddenAccountMovesLikeAnyOtherAndAGoneFolderKeepsItsPlace() throws {
        // "/c" is hidden, still listed in settings; "/gone" is saved but not listed.
        let saved = ["/a", "/gone", "/b", "/c", "/d"]
        let drag = try drag("/c", to: 5)
        #expect(drag.shown == ["/c", "/a", "/b", "/d"])
        let result = dropped(drag, saved: saved)
        #expect(result.saves == 1)
        #expect(result.order == ["/c", "/gone", "/a", "/b", "/d"])
    }

    // MARK: the lifted card

    /// Lifts "/b" with the pointer 10pt below its top.
    func lifted(_ id: String = "/b", grab: Double = 10) throws -> AccountDrag {
        let index = Double(try #require(ids.firstIndex(of: id)))
        return try #require(AccountDrag(ids: ids, dragging: id, liftedAt: index * 42 + grab, layout: layout))
    }

    @Test func theCardStartsOverItsRowAndFollowsThePointerKeepingWhereItWasGrabbed() throws {
        var drag = try lifted()
        #expect(drag.cardTop(layout: layout, margin: 8) == 42)
        #expect(drag.shown == ids)
        drag.move(to: 100, onList: true, layout: layout)
        #expect(drag.cardTop(layout: layout, margin: 8) == 90)
        drag.move(to: 20, onList: true, layout: layout)
        #expect(drag.cardTop(layout: layout, margin: 8) == 10)
    }

    @Test func theRowsStepAsideLiveAsTheCardPasses() throws {
        var drag = try lifted()
        drag.move(to: 2 * 42 + 10, onList: true, layout: layout)
        #expect(drag.shown == ["/a", "/b", "/c", "/d"])
        drag.move(to: 2 * 42 + 25, onList: true, layout: layout)
        #expect(drag.shown == ["/a", "/c", "/b", "/d"])
        #expect(drag.gapIndex == 2)
        drag.move(to: 3 * 42 + 25, onList: true, layout: layout)
        #expect(drag.shown == ["/a", "/c", "/d", "/b"])
        drag.move(to: 5, onList: true, layout: layout)
        #expect(drag.shown == ["/b", "/a", "/c", "/d"])
        #expect(drag.gapIndex == 0)
    }

    @Test func theCardStaysWithinTheListAndItsMargins() throws {
        var drag = try lifted()
        drag.move(to: -300, onList: false, layout: layout)
        #expect(drag.cardTop(layout: layout, margin: 8) == -8)
        drag.move(to: 900, onList: false, layout: layout)
        #expect(drag.cardTop(layout: layout, margin: 8) == 3 * 42 + 8)
    }

    @Test func offTheListTheCardStillFollowsButTheRowsGoBack() throws {
        var drag = try lifted()
        drag.move(to: 2 * 42 + 30, onList: true, layout: layout)
        #expect(drag.shown == ["/a", "/c", "/b", "/d"])
        drag.move(to: 2 * 42 + 30, onList: false, layout: layout)
        #expect(drag.shown == ids)
        #expect(drag.gapIndex == 1)
        #expect(drag.cardTop(layout: layout, margin: 8) == 2 * 42 + 20)
    }

    @Test func releasingOnTheListSavesOnceAndSettlesTheCardIntoTheGap() throws {
        var drag = try lifted()
        drag.move(to: 3 * 42 + 25, onList: true, layout: layout)
        var settings = AppSettings(order: ids)
        var saves = 0
        let save: ([String], IndexSet, Int) -> Void = { shown, source, destination in
            saves += 1
            settings.moveAccounts(shown, fromOffsets: source, toOffset: destination)
        }
        drag.release(onList: true, save: save)
        drag.release(onList: true, save: save)
        #expect(saves == 1)
        #expect(settings.order == ["/a", "/c", "/d", "/b"])
        #expect(drag.isReleased)
        #expect(drag.cardTop(layout: layout, margin: 8) == 3 * 42)
        // Once let go, a late pointer moves nothing.
        drag.move(to: 5, onList: true, layout: layout)
        drag.pointer(at: 5, layout: layout)
        #expect(drag.shown == ["/a", "/c", "/d", "/b"])
        #expect(drag.cardTop(layout: layout, margin: 8) == 3 * 42)
    }

    @Test func releasingOffTheListOrACancelPutsTheCardBackAndSavesNothing() throws {
        var saves = 0
        var off = try lifted()
        off.move(to: 3 * 42 + 25, onList: true, layout: layout)
        off.release(onList: false) { _, _, _ in saves += 1 }
        #expect(off.shown == ids)
        #expect(off.cardTop(layout: layout, margin: 8) == 42)
        var cancelled = try lifted()
        cancelled.move(to: 3 * 42 + 25, onList: true, layout: layout)
        cancelled.cancel()
        cancelled.release(onList: true) { _, _, _ in saves += 1 }
        #expect(cancelled.shown == ids)
        #expect(cancelled.isReleased)
        #expect(saves == 0)
    }

    @Test func theListHoldsThePointerWithinItsRowsWidthAndMargins() {
        // Four rows: 4 × 40 + 3 × 2 = 166pt tall, 8pt of margin each way.
        #expect(layout.contains(x: 10, y: -8, width: 300, rows: 4, margin: 8))
        #expect(layout.contains(x: 10, y: 166 + 8, width: 300, rows: 4, margin: 8))
        #expect(!layout.contains(x: 10, y: -9, width: 300, rows: 4, margin: 8))
        #expect(!layout.contains(x: 10, y: 166 + 9, width: 300, rows: 4, margin: 8))
        #expect(!layout.contains(x: -1, y: 50, width: 300, rows: 4, margin: 8))
        #expect(!layout.contains(x: 301, y: 50, width: 300, rows: 4, margin: 8))
    }

    @Test func anIdNotListedStartsNoDrag() {
        #expect(AccountDrag(ids: ids, dragging: "/z") == nil)
        #expect(AccountDrag(ids: ids, dragging: "/z", liftedAt: 0, layout: layout) == nil)
    }

    // MARK: the list changing under the drag

    /// Counts the saves of a release on the list into the saved `order`.
    func released(_ drag: inout AccountDrag, saved order: [String]) -> (saves: Int, order: [String]) {
        var settings = AppSettings(order: order)
        var saves = 0
        drag.release(onList: true) { shown, source, destination in
            saves += 1
            settings.moveAccounts(shown, fromOffsets: source, toOffset: destination)
        }
        return (saves, settings.order)
    }

    @Test func anAccountFoundMidDragTakesItsPlaceAndTheDropSavesTheOrderShownNow() throws {
        // Two rows, "/a" lifted 10pt down and taken past "/b"; a refresh then
        // lists "/c" (and hides "/b", which keeps it listed) before the drop
        // on the lower half of "/c".
        var drag = try #require(AccountDrag(ids: ["/a", "/b"], dragging: "/a", liftedAt: 10, layout: layout))
        drag.move(to: 42 + 30, onList: true, layout: layout)
        #expect(drag.shown == ["/b", "/a"])
        drag.relist(["/a", "/b", "/c"], layout: layout)
        #expect(drag.shown == ["/b", "/a", "/c"])
        #expect(drag.gapIndex == 1)
        #expect(drag.cardTop(layout: layout, margin: 8) == 42 + 20)
        drag.move(to: 2 * 42 + 30, onList: true, layout: layout)
        #expect(drag.shown == ["/b", "/c", "/a"])
        #expect(drag.gapIndex == 2)
        let result = released(&drag, saved: ["/a", "/b"])
        #expect(result.saves == 1)
        #expect(result.order == ["/b", "/c", "/a"])
        #expect(drag.cardTop(layout: layout, margin: 8) == 2 * 42)
    }

    @Test func anAccountRemovedMidDragLeavesTheGapAndTheDropOnTheRowsLeft() throws {
        // "/d" taken up over the upper half of "/b"; then "/a" is removed and
        // leaves the saved order. The pointer has not moved: it is now over
        // "/c", the second row.
        var drag = try #require(AccountDrag(ids: ids, dragging: "/d", liftedAt: 3 * 42 + 10, layout: layout))
        drag.move(to: 42 + 5, onList: true, layout: layout)
        #expect(drag.shown == ["/a", "/d", "/b", "/c"])
        drag.relist(["/b", "/c", "/d"], layout: layout)
        #expect(drag.shown == ["/b", "/d", "/c"])
        #expect(drag.gapIndex == 1)
        drag.move(to: 42 + 5, onList: true, layout: layout)
        let result = released(&drag, saved: ["/b", "/c", "/d"])
        #expect(result.saves == 1)
        #expect(result.order == ["/b", "/d", "/c"])
    }

    @Test func theDraggedAccountGoneMidDragCancelsItAndSavesNothing() throws {
        var drag = try lifted()
        drag.move(to: 3 * 42 + 25, onList: true, layout: layout)
        drag.relist(["/a", "/c", "/d"], layout: layout)
        #expect(drag.isReleased)
        // Back on the next refresh, it does not pick the drag up again.
        drag.relist(ids, layout: layout)
        drag.move(to: 5, onList: true, layout: layout)
        let result = released(&drag, saved: ids)
        #expect(result.saves == 0)
        #expect(result.order == ids)
    }

    @Test func offTheListAChangedListIsShownAsItIsNowAndADropSavesNothing() throws {
        var drag = try lifted()
        drag.move(to: 3 * 42 + 25, onList: true, layout: layout)
        drag.move(to: 3 * 42 + 25, onList: false, layout: layout)
        drag.relist(["/a", "/e", "/b", "/c", "/d"], layout: layout)
        #expect(drag.shown == ["/a", "/e", "/b", "/c", "/d"])
        #expect(drag.gapIndex == 2)
        var saves = 0
        drag.release(onList: false) { _, _, _ in saves += 1 }
        #expect(saves == 0)
        #expect(drag.shown == ["/a", "/e", "/b", "/c", "/d"])
    }

    @Test func theSameListAgainLeavesARowThatSteppedAsideWhereItIs() throws {
        // The settings screen hands every pointer move the rows as listed;
        // when they have not changed the gap must not hop back.
        var drag = try #require(AccountDrag(ids: ids, dragging: "/a", liftedAt: 10, layout: layout))
        drag.move(to: 42 + 30, onList: true, layout: layout)
        drag.move(to: 42 + 5, onList: true, layout: layout)
        #expect(drag.shown == ["/b", "/a", "/c", "/d"])
        drag.relist(ids, layout: layout)
        #expect(drag.shown == ["/b", "/a", "/c", "/d"])
    }
}
