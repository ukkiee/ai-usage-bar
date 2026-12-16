import Foundation
import Testing
@testable import UsageCore

/// The update line above the footer: which buttons each state offers.
@Suite struct PanelUpdateLineTests {
    private let version = ReleaseVersion(tag: "v1.3.0")!
    private let page = URL(string: "https://github.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0")!

    private func release(installable: Bool) throws -> LatestRelease {
        let base = "https://github.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/"
        let digest = "sha256:" + String(repeating: "ab", count: 32)
        let assets = ["AI-Usage-Bar-v1.3.0.dmg", "AI-Usage-Bar-v1.3.0.dmg.sig"].map { ReleaseAsset(name: $0, size: 10, digest: digest, url: base + $0) }
        return LatestRelease(version: version, tag: "v1.3.0", page: page, package: installable ? try UpdatePackage.select(assets, tag: "v1.3.0").get() : nil)
    }

    private func presses(_ status: UpdateStatus) -> [[PanelUpdateLine.Press]] {
        PanelUpdateLine.lines(status).map { $0.buttons.map(\.press) }
    }

    @Test func eachStateOffersItsOwnButtons() throws {
        let installable = try release(installable: true)
        #expect(presses(UpdateStatus()) == [])
        #expect(presses(UpdateStatus(notice: installable)) == [[.skip(version), .install]])
        #expect(presses(UpdateStatus(notice: try release(installable: false))) == [[.skip(version), .openPage(page)]])
        // A login holds the install back; pressed again once it ends, it goes on.
        #expect(presses(UpdateStatus(notice: installable, problem: .busy(.login))) == [[.skip(version), .install], []])
        // A stopped install leaves the release page, once.
        #expect(presses(UpdateStatus(notice: installable, problem: .stopped(.verify(.signatureInvalid)))) == [[.skip(version), .openPage(page)], []])
        #expect(presses(UpdateStatus(problem: .notInstalled(version))) == [[.openPage(ReleaseSource.releasesPage)]])
        #expect(presses(UpdateStatus(notice: installable, progress: UpdateProgress(version: version, stage: .downloading), problem: .busy(.login))) == [[]])
    }

    @Test func everyLineReadsInBothLanguagesWithTheVersionInItsButtonNames() throws {
        let failures: [SelfUpdateFailure] = [
            .place(.notAnApp), .place(.translocated), .place(.folderNotWritable), .download(.diskImage, .tooLarge), .verify(.digest(.signature)),
            .verify(.signatureInvalid), .bundle(.missing), .mount("x"), .codesign("x"), .copy("x"), .files(UpdateFilesFailure(path: "/", reason: "x")),
            .record("x"), .waiter("x"),
        ]
        let problems: [UpdateProblem] = [.busy(.login), .busy(.removal), .notInstalled(version)] + failures.map { .stopped($0) }
        let stages: [UpdateStage] = [.downloading, .verifying, .preparing, .restarting]
        let notice = try release(installable: true)
        for language in [AppLanguage.korean, .english] {
            AppLanguage.$override.withValue(language) {
                let lines = problems.flatMap { PanelUpdateLine.lines(UpdateStatus(notice: notice, problem: $0)) }
                    + stages.flatMap { PanelUpdateLine.lines(UpdateStatus(progress: UpdateProgress(version: version, stage: $0))) }
                for line in lines {
                    #expect(!line.text.isEmpty)
                    for button in line.buttons { #expect(button.name.contains("1.3.0"), "\(button.name)") }
                }
            }
        }
        let korean = PanelUpdateLine.lines(UpdateStatus(notice: notice)).first?.text
        let english = AppLanguage.$override.withValue(.english) { PanelUpdateLine.lines(UpdateStatus(notice: notice)).first?.text }
        #expect(korean == "1.3.0 버전이 나왔어요")
        #expect(english == "Version 1.3.0 is available")
    }
}
