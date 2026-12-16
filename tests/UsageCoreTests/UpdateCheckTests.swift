import Foundation
import Testing
@testable import UsageCore

/// The daily read of the latest release: what is sent, how the reply reads,
/// when the next one is due, and what the panel is told.
@Suite struct UpdateCheckTests {
    private let current = ReleaseVersion(bundleVersion: "1.2.0")!
    private let page = "https://github.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0"

    private func reply(_ object: [String: Any], status: Int = 200, headers: [String: String] = [:]) throws -> Result<ReleaseReply, ReleaseFetchFailure> {
        .success(ReleaseReply(status: status, body: try JSONSerialization.data(withJSONObject: object), headers: headers))
    }

    @Test func versionsCompareByNumberAndOnlyPlainTagsRead() {
        #expect(ReleaseVersion(tag: "v1.10")! > ReleaseVersion(tag: "v1.9")!)
        #expect(ReleaseVersion(tag: "1.2")! == ReleaseVersion(bundleVersion: "1.2.0")!)
        #expect(Set([ReleaseVersion(tag: "v1.2")!, ReleaseVersion(tag: "v1.2.0")!]).count == 1)
        for odd in ["v1.2.0-beta", "1.2.3.4", "V1.2", "v", "", "1..2", "+1.2", "\u{FF11}.2", "v1.2 ", "1234567890"] {
            #expect(ReleaseVersion(tag: odd) == nil, "\(odd)")
        }
    }

    @Test func theRequestNamesTheAppAndItsVersionAndNothingOfTheUser() {
        let request = UpdateCheck.request(appVersion: current)
        #expect(request.url.absoluteString == "https://api.github.com/repos/ukkiee/ai-usage-bar/releases/latest")
        #expect(request.headers.map(\.name) == ["Accept", "X-GitHub-Api-Version", "User-Agent", "Accept-Language"])
        #expect(request.headers.first { $0.name == "User-Agent" }?.value == "AIUsageBar/1.2.0")
        #expect(request.headers.first { $0.name == "Accept-Language" }?.value == "")
    }

    @Test func aNewerTagIsNewsAndOnlyThisRepositorysPageIsOpened() throws {
        guard case .newer(let release) = UpdateCheck.outcome(of: try reply(["tag_name": "v1.3.0", "html_url": page]), current: current) else {
            Issue.record("not newer")
            return
        }
        #expect(release.page.absoluteString == page)
        #expect(release.tag == "v1.3.0")
        #expect(release.package == nil)
        for elsewhere in ["https://example.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0", "http://github.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0",
                          "https://github.com/someone/ai-usage-bar/releases/tag/v1.3.0", "https://github.com/ukkiee/ai-usage-bar/releases/%2e%2e/x"] {
            guard case .newer(let moved) = UpdateCheck.outcome(of: try reply(["tag_name": "v1.3.0", "html_url": elsewhere]), current: current) else {
                Issue.record("not newer: \(elsewhere)")
                continue
            }
            #expect(moved.page == ReleaseSource.releasesPage, "\(elsewhere)")
        }
        guard case .current = UpdateCheck.outcome(of: try reply(["tag_name": "v1.2", "html_url": page]), current: current) else {
            Issue.record("the same version read as news")
            return
        }
    }

    @Test func eachKindOfFailureStaysApart() throws {
        #expect(UpdateCheck.outcome(of: try reply([:], status: 404), current: current) == .noRelease)
        #expect(UpdateCheck.outcome(of: try reply([:], status: 403, headers: ["Retry-After": "60"]), current: current) == .failed(.status(403), retry: .after(60)))
        #expect(UpdateCheck.outcome(of: try reply([:], status: 429, headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "2000000000"]), current: current)
            == .failed(.status(429), retry: .at(Date(timeIntervalSince1970: 2_000_000_000))))
        #expect(UpdateCheck.outcome(of: try reply([:], status: 500, headers: ["x-ratelimit-remaining": "12", "x-ratelimit-reset": "2000000000"]), current: current)
            == .failed(.status(500), retry: nil))
        #expect(UpdateCheck.outcome(of: try reply(["tag_name": 3]), current: current) == .failed(.malformed))
        #expect(UpdateCheck.outcome(of: try reply(["tag_name": "v2-beta", "html_url": page]), current: current) == .unknownVersion(tag: "v2-beta"))
        #expect(UpdateCheck.outcome(of: .failure(.transport("offline")), current: current) == .failed(.transport("offline")))
        #expect(UpdateCheck.outcome(of: .failure(.tooLarge), current: current) == .failed(.tooLarge))
    }

    @Test func redirectsAreFollowedOnlyToGitHubsAPIOverHTTPS() {
        #expect(UpdateCheck.followsRedirect(to: URL(string: "https://api.github.com/repositories/1/releases/latest")))
        for refused in ["http://api.github.com/x", "https://api.github.com.example.com/x", "https://user@api.github.com/x", "https://api.github.com:8443/x", "https://github.com/x"] {
            #expect(!UpdateCheck.followsRedirect(to: URL(string: refused)), "\(refused)")
        }
    }

    @Test func aCheckIsDueADayAfterAnAnswerAndBacksOffAfterFailures() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let hour: TimeInterval = 3600
        #expect(UpdateSchedule.isDue(UpdateRecord(), now: start))

        let answered = UpdateRecord().after(.noRelease, at: start)
        #expect(!UpdateSchedule.isDue(answered, now: start.addingTimeInterval(23 * hour)))
        #expect(UpdateSchedule.isDue(answered, now: start.addingTimeInterval(24 * hour)))
        // A clock set back leaves the answer in the future: due, not silent until then.
        #expect(UpdateSchedule.isDue(answered, now: start.addingTimeInterval(-hour)))

        let once = UpdateRecord().after(.failed(.transport("offline")), at: start)
        #expect(!UpdateSchedule.isDue(once, now: start.addingTimeInterval(59 * 60)))
        #expect(UpdateSchedule.isDue(once, now: start.addingTimeInterval(hour)))
        let twice = once.after(.failed(.status(410)), at: start.addingTimeInterval(hour))
        #expect(!UpdateSchedule.isDue(twice, now: start.addingTimeInterval(23 * hour)))

        let told = UpdateRecord().after(.failed(.status(429), retry: .after(3 * hour)), at: start)
        #expect(!UpdateSchedule.isDue(told, now: start.addingTimeInterval(2 * hour)))
        #expect(UpdateSchedule.isDue(told, now: start.addingTimeInterval(3 * hour)))
        let far = UpdateRecord().after(.failed(.status(429), retry: .after(30 * 24 * hour)), at: start)
        #expect(far.notBefore == start.addingTimeInterval(UpdateSchedule.interval))

        // An answer after failures starts the count over.
        let back = twice.after(.noRelease, at: start.addingTimeInterval(2 * hour))
        #expect(back.failures == 0 && back.lastFailed == nil)
    }

    @Test func aSkippedVersionAndOlderOnesAreNotToldButALaterOneIs() {
        let release = { (tag: String) in LatestRelease(version: ReleaseVersion(tag: tag)!, tag: tag, page: ReleaseSource.releasesPage) }
        var record = UpdateRecord(latest: release("v1.3.0"))
        #expect(record.notice(current: current, enabled: true)?.version.description == "1.3.0")
        #expect(record.notice(current: current, enabled: false) == nil)
        #expect(record.notice(current: ReleaseVersion(bundleVersion: "1.3")!, enabled: true) == nil)
        record.skipped = ReleaseVersion(tag: "v1.3.0")
        #expect(record.notice(current: current, enabled: true) == nil)
        record.latest = release("v1.4.0")
        #expect(record.notice(current: current, enabled: true)?.version.description == "1.4.0")
    }

    @Test func onlyAFalseTurnsTheCheckOff() throws {
        func decoded(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }
        #expect(try decoded("{}").checksForUpdates)
        #expect(try decoded(#"{"checksForUpdates": "no"}"#).checksForUpdates)
        #expect(try !decoded(#"{"checksForUpdates": false}"#).checksForUpdates)
        // A file that never had it stays as it was.
        let written = String(decoding: try JSONEncoder().encode(AppSettings()), as: UTF8.self)
        #expect(!written.contains("checksForUpdates"))
        let off = String(decoding: try JSONEncoder().encode(AppSettings(checksForUpdates: false)), as: UTF8.self)
        #expect(try !decoded(off).checksForUpdates)
    }
}
