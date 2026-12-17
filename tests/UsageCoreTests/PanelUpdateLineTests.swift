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
                    // A line without text is told by a button that names the version.
                    if let text = line.text {
                        #expect(!text.isEmpty)
                    } else {
                        #expect(line.buttons.contains { $0.title.contains("1.3.0") })
                    }
                    for button in line.buttons { #expect(button.name.contains("1.3.0"), "\(button.name)") }
                }
            }
        }
    }

    private struct Seen: Equatable {
        var text: String?
        var titles: [String]
        var names: [String]
    }

    private func seen(_ status: UpdateStatus, in language: AppLanguage) -> [Seen] {
        AppLanguage.$override.withValue(language) {
            PanelUpdateLine.lines(status).map { Seen(text: $0.text, titles: $0.buttons.map(\.title), names: $0.buttons.map(\.name)) }
        }
    }

    /// Update says the version itself, so the notice has no text of its own;
    /// Download does not, so the line still says which version is out.
    @Test func theUpdateButtonNamesTheVersionAndTheLineSaysNoMore() throws {
        let installable = UpdateStatus(notice: try release(installable: true))
        #expect(seen(installable, in: .korean) == [Seen(text: nil, titles: ["건너뛰기", "1.3.0 업데이트"], names: ["1.3.0 버전 건너뛰기", "1.3.0 버전으로 업데이트"])])
        #expect(seen(installable, in: .english) == [Seen(text: nil, titles: ["Skip", "Update to 1.3.0"], names: ["Skip version 1.3.0", "Update to version 1.3.0"])])

        let pageOnly = UpdateStatus(notice: try release(installable: false))
        #expect(seen(pageOnly, in: .korean)
            == [Seen(text: "1.3.0 버전이 나왔어요", titles: ["건너뛰기", "내려받기"], names: ["1.3.0 버전 건너뛰기", "1.3.0 버전 릴리스 페이지 열기"])])
        #expect(seen(pageOnly, in: .english)
            == [Seen(text: "Version 1.3.0 is available", titles: ["Skip", "Download"], names: ["Skip version 1.3.0", "Open the release page for version 1.3.0"])])

        // Progress and problems stay text.
        let installing = UpdateStatus(notice: try release(installable: true), progress: UpdateProgress(version: version, stage: .downloading))
        #expect(seen(installing, in: .korean) == [Seen(text: "1.3.0 버전을 내려받는 중…", titles: [], names: [])])
        let busy = UpdateStatus(notice: try release(installable: true), problem: .busy(.login))
        #expect(seen(busy, in: .english) == [
            Seen(text: nil, titles: ["Skip", "Update to 1.3.0"], names: ["Skip version 1.3.0", "Update to version 1.3.0"]),
            Seen(text: "An account sign-in is in progress. Finish it, then try again.", titles: [], names: []),
        ])
    }

    /// A line that is its buttons alone draws no symbol, so the buttons are
    /// not left beside an empty gap; a line that says something keeps it.
    @Test func onlyALineWithTextDrawsTheSymbol() throws {
        let installable = try release(installable: true)
        func icons(_ status: UpdateStatus) -> [PanelUpdateLine.Kind: Bool] {
            Dictionary(uniqueKeysWithValues: PanelUpdateLine.lines(status).map { ($0.id, $0.showsIcon) })
        }
        #expect(icons(UpdateStatus(notice: installable)) == [.notice: false])
        #expect(icons(UpdateStatus(notice: try release(installable: false))) == [.notice: true])
        #expect(icons(UpdateStatus(notice: installable, progress: UpdateProgress(version: version, stage: .downloading))) == [.progress: true])
        #expect(icons(UpdateStatus(notice: installable, problem: .busy(.login))) == [.notice: false, .problem: true])
        #expect(icons(UpdateStatus(notice: installable, problem: .stopped(.verify(.signatureInvalid)))) == [.notice: true, .problem: true])
        #expect(icons(UpdateStatus(problem: .notInstalled(version))) == [.problem: true])
    }
}
