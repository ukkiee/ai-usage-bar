import Testing
@testable import UsageCore

/// The colour constants and their contrast (AC-13). Values come from spec 4.7/4.8.
@Suite struct PaletteTests {
    @Test func contrastMatchesKnownWCAGPairs() {
        #expect(RGB(hex: "000000").contrast(with: RGB(hex: "FFFFFF")) == 21)
        // #777777 on white is the textbook 4.48:1 just under AA.
        #expect((RGB(hex: "777777").contrast(with: RGB(hex: "FFFFFF")) * 100).rounded() == 448)
    }

    @Test func theTextColoursAreTheOnesTheSpecFixed() {
        #expect(UsageLevel.allCases.map { Palette.text($0, .dark) } == ["7BD99A", "F0D66B", "F5A97A", "F08585"].map(RGB.init(hex:)))
        #expect(UsageLevel.allCases.map { Palette.text($0, .light) } == ["217644", "866100", "A74D19", "BA3942"].map(RGB.init(hex:)))
    }

    @Test func theBarColoursAreTheOnesTheSpecFixed() {
        #expect(UsageLevel.allCases.map { Palette.bar($0, .light) } == ["5CC47F", "E0BE3A", "EE9157", "E86A6A"].map(RGB.init(hex:)))
        #expect(UsageLevel.allCases.map { Palette.bar($0, .dark) } == UsageLevel.allCases.map { Palette.text($0, .dark) })
        #expect(Palette.chart(.dark) == RGB(hex: "9DB8F0"))
        #expect(Palette.chart(.light) == RGB(hex: "5B7FD1"))
        #expect(Palette.warning(.dark) == RGB(hex: "F5A97A"))
        #expect(Palette.warning(.light) == RGB(hex: "A74D19"))
    }

    @Test(arguments: ["E8E8E8", "F4F4F4"])
    func lightTextReadsAtFourPointFiveOnTheLightMenuBarAndPanel(background: String) {
        for level in UsageLevel.allCases {
            #expect(Palette.text(level, .light).contrast(with: RGB(hex: background)) >= 4.5, "\(level)")
        }
        #expect(Palette.staleText(.light).contrast(with: RGB(hex: background)) >= 4.5)
    }

    @Test func darkTextReadsAtFourPointFiveOnTheDarkPanel() {
        for level in UsageLevel.allCases {
            #expect(Palette.text(level, .dark).contrast(with: RGB(hex: "292929")) >= 4.5, "\(level)")
        }
        #expect(Palette.staleText(.dark).contrast(with: RGB(hex: "292929")) >= 4.5)
    }

    @Test func theLightChartColourReadsAtThreeOnThePanel() {
        #expect(Palette.chart(.light).contrast(with: RGB(hex: "F4F4F4")) >= 3)
    }

    /// Reset-highlight spec 4.3 and AC-5: the number in a Reset Credit row's circle.
    @Test func theCircleNumberIsBlackOnDarkAndWhiteOnLight() {
        #expect(Palette.circleNumber(.dark) == RGB(hex: "000000"))
        #expect(Palette.circleNumber(.light) == RGB(hex: "FFFFFF"))
    }

    @Test(arguments: [Appearance.dark, .light])
    func theCircleNumberReadsAtFourPointFiveOnEveryStage(appearance: Appearance) {
        for level in UsageLevel.allCases {
            #expect(Palette.circleNumber(appearance).contrast(with: Palette.text(level, appearance)) >= 4.5, "\(level)")
        }
    }

    /// Reset-highlight spec 4.2: a coloured chip's capsule is primary at 5%.
    @Test func aColouredChipsCapsuleIsPrimaryAtFivePercent() {
        #expect(Palette.stagedChipFill == 0.05)
        #expect(Palette.stagedChipOpenBorder == 1)
    }

    /// The panel's computed background (AC-13) with the capsule's primary
    /// (white on dark, black on light) mixed in at `Palette.stagedChipFill`.
    static func chipBackground(_ appearance: Appearance) -> RGB {
        let (panel, primary): (Double, Double) = appearance == .dark ? (0x29, 0xFF) : (0xF4, 0x00)
        let mixed = Int((panel + (primary - panel) * Palette.stagedChipFill).rounded())
        return RGB(hex: String(format: "%02X%02X%02X", mixed, mixed, mixed))
    }

    @Test func theChipBackgroundsAreTheOnesTheSpecMeasured() {
        #expect(Self.chipBackground(.dark) == RGB(hex: "343434"))
        #expect(Self.chipBackground(.light) == RGB(hex: "E8E8E8"))
    }

    /// Reset-highlight AC-5: every step's text on a coloured chip's capsule.
    @Test(arguments: [Appearance.dark, .light])
    func chipTextReadsAtFourPointFiveOnItsCapsule(appearance: Appearance) {
        for level in UsageLevel.allCases {
            #expect(Palette.text(level, appearance).contrast(with: Self.chipBackground(appearance)) >= 4.5, "\(level)")
        }
    }

    @Test(arguments: [(50, UsageLevel.green), (49, .yellow), (25, .yellow), (24, .orange), (10, .orange), (9, .red)])
    func theStepBoundariesAreFiftyTwentyFiveAndTen(left: Int, level: UsageLevel) {
        #expect(UsageLevel(left: left) == level)
    }
}
