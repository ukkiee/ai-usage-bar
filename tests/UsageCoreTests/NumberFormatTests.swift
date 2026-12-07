import Testing
import UsageCore

/// How token counts and API-Equivalent Costs read in the panel (spec 4.6, AC-17).
@Suite struct NumberFormatTests {
    @Test(arguments: [
        (812, "812"),
        (999, "999"),
        (1_000, "1.0K"),
        (48_200, "48.2K"),
        (99_949, "99.9K"),
        (99_950, "100K"),
        (100_000, "100K"),
        (312_400, "312K"),
        (999_499, "999K"),
        (999_500, "1.0M"),
        (12_400_000, "12.4M"),
        (312_000_000, "312M"),
        (1_200_000_000, "1.2B"),
        (1_234_000_000_000, "1,234B"),
        (0, "0"),
    ])
    func tokens(count: Int, shown: String) {
        #expect(NumberFormat.tokens(count) == shown)
    }

    @Test(arguments: [
        (18.2, "$18.20"),
        (0.274, "$0.27"),
        (0.275, "$0.28"),
        (99.99, "$99.99"),
        (99.996, "$100"),
        (100, "$100"),
        (468.4, "$468"),
        (468.5, "$469"),
        (1_234.2, "$1,234"),
        (1_234_567.8, "$1,234,568"),
        (0, "$0.00"),
    ])
    func dollars(amount: Double, shown: String) {
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: amount)) == shown)
    }

    @Test func aCostThatLeavesOutAnUnpricedModelEndsInAPlus() {
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: 18.2, isLowerBound: true)) == "$18.20+")
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: 1_234, isLowerBound: true)) == "$1,234+")
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: 1_234, isLowerBound: false)) == "$1,234")
    }
}
