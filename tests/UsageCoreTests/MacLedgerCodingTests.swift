import Foundation
import Testing
@testable import UsageCore

/// How a Mac Ledger is written and read (ADR 0005): a file is read whole or
/// not at all.
@Suite struct MacLedgerCodingTests {
    static let ledger = MacLedger(
        macID: "0123456789abcdef", macName: "MacBook Air", writtenAt: Date(timeIntervalSince1970: 1_796_000_000), timeZone: "Asia/Seoul",
        accounts: [MacLedgerAccount(
            loginIdentity: String(repeating: "a", count: 64), provider: .claude, name: "claude", isHidden: false,
            rows: [MacLedgerRow(day: LedgerDay(year: 2026, month: 12, day: 1), model: "claude-opus-5-5", speed: "standard", inferenceGeo: "global",
                                counts: TokenCounts(input: 1, output: 2, cacheRead: 3, cacheWrite5m: 4, cacheWrite1h: 5, tokenUsage: 15))]
        )],
        kind: .laptop, appVersion: "0.3.0"
    )

    /// The ledger written, with one field of one place replaced.
    func edited(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: MacLedgerCoding.encode(Self.ledger)) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    func editedRow(_ key: String, _ value: Any) throws -> Data {
        try edited { object in
            var accounts = object["accounts"] as! [[String: Any]]
            var rows = accounts[0]["rows"] as! [[String: Any]]
            rows[0][key] = value
            accounts[0]["rows"] = rows
            object["accounts"] = accounts
        }
    }

    func editedMac(_ key: String, _ value: Any?) throws -> Data {
        try edited { object in
            var mac = object["mac"] as! [String: Any]
            mac[key] = value
            object["mac"] = mac
        }
    }

    @Test func aFileFromAnAppThatWroteNoKindOrVersionReadsWithout() throws {
        let data = try edited { object in
            var mac = object["mac"] as! [String: Any]
            mac["kind"] = nil
            mac["app"] = nil
            object["mac"] = mac
        }
        var expected = Self.ledger
        expected.kind = nil
        expected.appVersion = nil

        #expect(MacLedgerCoding.decode(data) == .ledger(expected))
    }

    @Test func aKindThisVersionDoesNotKnowCostsOnlyTheIcon() throws {
        var expected = Self.ledger
        expected.kind = nil

        #expect(MacLedgerCoding.decode(try editedMac("kind", "tablet")) == .ledger(expected))
    }

    @Test func anAppVersionPastTheLongestTextMakesTheFileUnreadable() throws {
        let read = MacLedgerCoding.decode(try editedMac("app", String(repeating: "9", count: MacLedgerCoding.longestText + 1)))

        guard case .unreadable = read else {
            Issue.record("read as \(read)")
            return
        }
    }

    @Test func whatIsWrittenReadsBackTheSame() throws {
        #expect(MacLedgerCoding.decode(try MacLedgerCoding.encode(Self.ledger)) == .ledger(Self.ledger))
    }

    @Test func aHigherFormatIsANewerAppNotABrokenFile() throws {
        #expect(MacLedgerCoding.decode(try edited { $0["format"] = 2 }) == .newerFormat)
        #expect(MacLedgerCoding.decode(Data(#"{"format":2}"#.utf8)) == .newerFormat)
    }

    /// Each value as JSON text.
    @Test(arguments: [
        ("input", "-1"),
        ("tokens", "1.5"),
        ("day", #""2026-02-30""#),
        ("day", #""2026-1-01""#),
        ("day", #""２０２６-12-01""#),
        ("model", #""""#),
    ])
    func aRowOutOfBoundsLeavesTheWholeFileUnread(_ key: String, _ value: String) throws {
        let json = try JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed)
        guard case .unreadable = MacLedgerCoding.decode(try editedRow(key, json)) else {
            Issue.record("\(key) = \(value) was read")
            return
        }
    }

    @Test func idsAndProvidersOutsideTheirFormsLeaveTheWholeFileUnread() throws {
        let broken = [
            try edited { $0["mac"] = ["id": "0123456789ABCDEF", "name": "x"] },
            try edited { $0["mac"] = ["id": "０123456789abcde", "name": "x"] },
            try edited { $0["format"] = 0 },
            try edited { object in
                var accounts = object["accounts"] as! [[String: Any]]
                accounts[0]["provider"] = "gemini"
                object["accounts"] = accounts
            },
            try edited { object in
                var accounts = object["accounts"] as! [[String: Any]]
                accounts[0]["loginIdentity"] = "me@example.com"
                object["accounts"] = accounts
            },
            Data("not json".utf8),
        ]
        for data in broken {
            guard case .unreadable = MacLedgerCoding.decode(data) else {
                Issue.record("read: \(String(decoding: data, as: UTF8.self))")
                continue
            }
        }
    }

    @Test func macTotalsIsOnOnlyWhenTheSettingsFileSaysTrue() throws {
        let decode = { (text: String) in try JSONDecoder().decode(AppSettings.self, from: Data(text.utf8)).macTotals }
        #expect(try decode("{}") == false)
        #expect(try decode(#"{"macTotals":"yes"}"#) == false)
        #expect(try decode(#"{"macTotals":true}"#) == true)
        let written = String(decoding: try JSONEncoder().encode(AppSettings()), as: UTF8.self)
        #expect(!written.contains("macTotals"))
    }

    @Test func theSameHardwareGivesTheSameMacIDAndTheUUIDStaysOut() {
        var machine = FakeMachine()
        machine.mac = FakeMac(uuid: "AAAA-BBBB", name: " MacBook Air ")
        let first = MacTotalsMac.this(machine.environment)
        let again = MacTotalsMac.this(machine.environment)
        machine.mac = FakeMac(uuid: "CCCC-DDDD", name: nil)
        let other = MacTotalsMac.this(machine.environment)

        #expect(first == again)
        #expect(first.map { MacLedgerCoding.isMacID($0.id) } == true)
        #expect(first?.id.contains("AAAA") == false)
        #expect(first?.name == "MacBook Air")
        #expect(other?.id != first?.id)
        #expect(other?.name == "Mac")
    }
}
