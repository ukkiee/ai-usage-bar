import Foundation
import Testing
@testable import UsageCore

/// A second launch while the app runs ends without a Menu-Bar Item.
@Suite struct SecondLaunchTests {
    static let bundleID = "io.github.ukkiee.ai-usage-bar"

    func app(_ bundleID: String?, _ pid: Int32) -> SecondLaunch.RunningApp {
        SecondLaunch.RunningApp(bundleIdentifier: bundleID, processIdentifier: pid)
    }

    @Test func anotherCopyAlreadyRunningEndsThisOne() {
        #expect(SecondLaunch.shouldQuit(bundleIdentifier: Self.bundleID, processIdentifier: 200, running: [app("com.apple.finder", 1), app(Self.bundleID, 100), app(Self.bundleID, 200)]))
    }

    @Test func theOnlyCopyGoesOn() {
        #expect(!SecondLaunch.shouldQuit(bundleIdentifier: Self.bundleID, processIdentifier: 200, running: [app("com.apple.finder", 1), app(Self.bundleID, 200)]))
    }

    /// The state folder's lock still decides for it (`StateFolderLockTests`).
    @Test func anUnbundledRunPassesTheBundleCheck() {
        #expect(!SecondLaunch.shouldQuit(bundleIdentifier: nil, processIdentifier: 200, running: [app(Self.bundleID, 100), app(nil, 300)]))
    }

    /// The copy an update opened: the list may still show the app it replaced.
    @Test func theCopyAnUpdateReplacedDoesNotEndTheNewOne() {
        let old = SecondLaunch.RunningApp(bundleIdentifier: Self.bundleID, processIdentifier: 100, launchDate: Date(timeIntervalSince1970: 1_000))
        let new = SecondLaunch.RunningApp(bundleIdentifier: Self.bundleID, processIdentifier: 200, launchDate: Date(timeIntervalSince1970: 2_000))
        #expect(SecondLaunch.shouldQuit(bundleIdentifier: Self.bundleID, processIdentifier: 200, launchDate: new.launchDate, running: [old, new]))
        #expect(!SecondLaunch.shouldQuit(bundleIdentifier: Self.bundleID, processIdentifier: 200, launchDate: new.launchDate, running: [old, new], replaced: 100))
        #expect(SecondLaunch.replacedProcess(in: ["/a/AIUsageBar", SecondLaunch.replacedFlag, "100"]) == 100)
        for odd in [["/a/AIUsageBar"], ["/a/AIUsageBar", SecondLaunch.replacedFlag], ["/a/AIUsageBar", SecondLaunch.replacedFlag, "+100"],
                    ["/a/AIUsageBar", SecondLaunch.replacedFlag, "1"], ["/a/AIUsageBar", SecondLaunch.replacedFlag, "99999999999"]] {
            #expect(SecondLaunch.replacedProcess(in: odd) == nil, "\(odd)")
        }
    }

    /// Two copies starting together, each seeing the other: exactly one stays.
    @Test func twoCopiesThatSeeEachOtherLeaveExactlyOne() {
        let both = [app(Self.bundleID, 100), app(Self.bundleID, 200)]
        let quits = [Int32(100), 200].map { SecondLaunch.shouldQuit(bundleIdentifier: Self.bundleID, processIdentifier: $0, running: both) }
        #expect(quits == [false, true])
    }

    @Test func theCopyLaunchedFirstStaysWhateverItsPid() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 1_001)
        let both = [
            SecondLaunch.RunningApp(bundleIdentifier: Self.bundleID, processIdentifier: 100, launchDate: late),
            SecondLaunch.RunningApp(bundleIdentifier: Self.bundleID, processIdentifier: 200, launchDate: early),
        ]
        let quits = [(Int32(100), late), (200, early)].map {
            SecondLaunch.shouldQuit(bundleIdentifier: Self.bundleID, processIdentifier: $0.0, launchDate: $0.1, running: both)
        }
        #expect(quits == [true, false])
    }

    @Test func aCopyMissingFromTheListStillCountsItself() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 1_001)
        let other = [SecondLaunch.RunningApp(bundleIdentifier: Self.bundleID, processIdentifier: 200, launchDate: late)]
        #expect(!SecondLaunch.shouldQuit(bundleIdentifier: Self.bundleID, processIdentifier: 100, launchDate: early, running: other))
    }
}
