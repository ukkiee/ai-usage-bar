import Foundation
import Testing
@testable import UsageCore

/// A whole-number credit count an Int holds is shown as it is, even past 2^53
/// where a Double has no room for every whole number (AC-9).
@Suite struct LargeCreditCountTests {
    /// The answer with `available_count` written as `count`, digits as they come.
    func credits(_ count: String) -> Int? {
        let placeholder = 123_454_321
        let body = CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": placeholder]])
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
            .replacingOccurrences(of: String(placeholder), with: count)
        guard case .answer(let answer) = CodexUsage.parse(Data(text.utf8), now: FakeMachine.sampleMoment, log: RecordingLog()) else { return nil }
        return answer.resetCredits
    }

    @Test func aCountJustPastTwoToTheFiftyThirdIsExact() {
        #expect(credits("9007199254740993") == 9_007_199_254_740_993)
    }

    @Test func theLargestIntIsExact() {
        #expect(credits("9223372036854775807") == Int.max)
    }

    @Test func aCountPastIntOrWithAFractionDrawsNoLine() {
        #expect(credits("9223372036854775808") == nil)
        #expect(credits("2.5") == nil)
        #expect(credits("3.0") == 3)
    }

    @Test func aWholeNumberJustPastTwoToTheFiftyThirdIsExactForClaudeToo() throws {
        let value = try #require((try JSONSerialization.jsonObject(with: Data("[9007199254740993]".utf8)) as? [Any])?.first)
        #expect(ClaudeUsage.integer(value) == 9_007_199_254_740_993)
    }

    /// Written with a decimal point, a count is judged from its digits: a Double
    /// would make the first one its neighbour, the second whole, the third too big.
    @Test func aCountWithADecimalPointIsJudgedFromItsDigits() {
        #expect(credits("9007199254740993.0") == 9_007_199_254_740_993)
        #expect(credits("9007199254740992.5") == nil)
        #expect(credits("9223372036854775807.0") == Int.max)
    }

    /// Where only the parsed number is at hand, a value past where a Double holds
    /// every fraction is never taken for a whole number it may not be.
    @Test func aParsedNumberWithADecimalPointIsNeverAWrongWholeNumber() throws {
        func parsed(_ text: String) throws -> Any {
            try #require((try JSONSerialization.jsonObject(with: Data("[\(text)]".utf8)) as? [Any])?.first)
        }
        #expect(ClaudeUsage.integer(try parsed("9007199254740992.5")) == nil)
        #expect(ClaudeUsage.integer(try parsed("9007199254740993.0")) != 9_007_199_254_740_992)
        #expect(ClaudeUsage.integer(try parsed("9223372036854775807.0")) == Int.max)
        #expect(ClaudeUsage.integer(try parsed("3.0")) == 3)
        #expect(ClaudeUsage.integer(try parsed("2.5")) == nil)
    }
}
