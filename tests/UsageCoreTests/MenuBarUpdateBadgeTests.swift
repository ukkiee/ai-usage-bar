import Foundation
import Testing
@testable import UsageCore

/// The Menu-Bar Item's update badge: when it shows and what VoiceOver reads
/// for it. A skip and a finished install are in `UpdateKeeperTests`, which
/// has the keeper that decides them.
@Suite struct MenuBarUpdateBadgeTests {
    private let version = ReleaseVersion(tag: "v1.3.0")!
    private let page = URL(string: "https://github.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0")!

    private func release(installable: Bool) throws -> LatestRelease {
        let base = "https://github.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/"
        let digest = "sha256:" + String(repeating: "ab", count: 32)
        let assets = ["AI-Usage-Bar-v1.3.0.dmg", "AI-Usage-Bar-v1.3.0.dmg.sig"].map { ReleaseAsset(name: $0, size: 10, digest: digest, url: base + $0) }
        return LatestRelease(version: version, tag: "v1.3.0", page: page, package: installable ? try UpdatePackage.select(assets, tag: "v1.3.0").get() : nil)
    }

    private func badge(_ status: UpdateStatus) -> Bool {
        MenuBarModel(snapshot: Snapshot(), now: .now, updates: status).showsUpdateBadge
    }

    @Test func aNewerVersionShowsTheBadgeUntilItIsInstalled() throws {
        let notice = try release(installable: true)
        #expect(!badge(UpdateStatus()))
        #expect(badge(UpdateStatus(notice: notice)))
        // Only the release page to offer: still a newer version.
        #expect(badge(UpdateStatus(notice: try release(installable: false))))
        // Under way, or held back or stopped: not installed yet.
        #expect(badge(UpdateStatus(notice: notice, progress: UpdateProgress(version: version, stage: .preparing))))
        #expect(badge(UpdateStatus(notice: notice, problem: .busy(.removal))))
        #expect(badge(UpdateStatus(notice: notice, problem: .stopped(.verify(.signatureInvalid)))))
        // The keeper's notice is gone (skipped, or this run is that version):
        // a check's result or a missed install alone shows nothing.
        #expect(!badge(UpdateStatus(byHand: .newer(version))))
        #expect(!badge(UpdateStatus(problem: .notInstalled(version))))
    }

    @Test func voiceOverHearsTheBadgeLastInBothLanguages() throws {
        let status = UpdateStatus(notice: try release(installable: true))
        func label(_ updates: UpdateStatus, _ language: AppLanguage) -> String {
            AppLanguage.$override.withValue(language) { MenuBarAccessibility.label(snapshot: Snapshot(), now: .now, updates: updates) }
        }
        #expect(label(status, .korean) == "AI 사용량, 업데이트 있음")
        #expect(label(status, .english) == "AI usage, update available")
        #expect(label(UpdateStatus(), .korean) == "AI 사용량")
        #expect(label(UpdateStatus(), .english) == "AI usage")
    }
}
