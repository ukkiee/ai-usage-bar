import CoreGraphics
import Testing
@testable import UsageCore

/// A screen is measured again only when its page is made from other values
/// or sits under another height cap; otherwise the fit last measured stands.
/// Each measure here gives the next number, so a kept fit shows as an older one.
@Suite struct PanelFitsTests {
    @Test func samePageUnderSameCapIsNotMeasuredAgain() {
        var fits = PanelFits<Int>()
        var measures = 0
        let first = fits.fit(.settings, showing: ["a", 3], maxHeight: 600) { measures += 1; return measures }
        let second = fits.fit(.settings, showing: ["a", 3], maxHeight: 600) { measures += 1; return measures }
        #expect(first == 1)
        #expect(second == 1)
        #expect(measures == 1)
    }

    @Test func anyValueChangedMeasuresAgain() {
        var fits = PanelFits<Int>()
        var measures = 0
        _ = fits.fit(.usage, showing: ["a", 3], maxHeight: 600) { measures += 1; return measures }
        let second = fits.fit(.usage, showing: ["a", 4], maxHeight: 600) { measures += 1; return measures }
        let third = fits.fit(.usage, showing: ["b", 4], maxHeight: 600) { measures += 1; return measures }
        let back = fits.fit(.usage, showing: ["a", 3], maxHeight: 600) { measures += 1; return measures }
        #expect([second, third, back] == [2, 3, 4])
    }

    @Test func otherCapMeasuresAgain() {
        var fits = PanelFits<Int>()
        var measures = 0
        _ = fits.fit(.settings, showing: ["a"], maxHeight: 600) { measures += 1; return measures }
        let lower = fits.fit(.settings, showing: ["a"], maxHeight: 400) { measures += 1; return measures }
        #expect(lower == 2)
    }

    @Test func eachScreenKeepsItsOwnFit() {
        var fits = PanelFits<Int>()
        var measures = 0
        _ = fits.fit(.usage, showing: ["a"], maxHeight: 600) { measures += 1; return measures }
        _ = fits.fit(.settings, showing: ["a"], maxHeight: 600) { measures += 1; return measures }
        let usage = fits.fit(.usage, showing: ["a"], maxHeight: 600) { measures += 1; return measures }
        let settings = fits.fit(.settings, showing: ["a"], maxHeight: 600) { measures += 1; return measures }
        #expect([usage, settings] == [1, 2])
    }

    @Test func valuesOfAnotherTypeOrCountAreAnotherPage() {
        var fits = PanelFits<Int>()
        var measures = 0
        _ = fits.fit(.usage, showing: [1], maxHeight: 600) { measures += 1; return measures }
        let text = fits.fit(.usage, showing: ["1"], maxHeight: 600) { measures += 1; return measures }
        let double = fits.fit(.usage, showing: [1.0], maxHeight: 600) { measures += 1; return measures }
        let more = fits.fit(.usage, showing: [1.0, 1.0], maxHeight: 600) { measures += 1; return measures }
        #expect([text, double, more] == [2, 3, 4])
    }

    @Test func absentValueIsAValueOfItsOwn() {
        var fits = PanelFits<Int>()
        var measures = 0
        _ = fits.fit(.usage, showing: [String?.none], maxHeight: 600) { measures += 1; return measures }
        let still = fits.fit(.usage, showing: [String?.none], maxHeight: 600) { measures += 1; return measures }
        let present = fits.fit(.usage, showing: [String?("a")], maxHeight: 600) { measures += 1; return measures }
        let gone = fits.fit(.usage, showing: [String?.none], maxHeight: 600) { measures += 1; return measures }
        #expect([still, present, gone] == [1, 2, 3])
    }
}
