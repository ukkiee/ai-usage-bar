import Foundation
import Testing
@testable import UsageCore

/// The settings' version line: its one button and the lines under it in each
/// update state, and that it offers the panel update line's own press.
@Suite struct SettingsVersionUpdateTests {
    private let version = ReleaseVersion(tag: "v1.3.0")!
    private let page = URL(string: "https://github.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0")!

    private func release() throws -> LatestRelease {
        let base = "https://github.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/"
        let digest = "sha256:" + String(repeating: "ab", count: 32)
        let assets = ["AI-Usage-Bar-v1.3.0.dmg", "AI-Usage-Bar-v1.3.0.dmg.sig"].map { ReleaseAsset(name: $0, size: 10, digest: digest, url: base + $0) }
        return LatestRelease(version: version, tag: "v1.3.0", page: page, package: try UpdatePackage.select(assets, tag: "v1.3.0").get())
    }

    /// Through `SettingsModel`, as the app builds it from `AppState.updates`.
    private func line(_ status: UpdateStatus) -> SettingsVersionUpdate {
        SettingsModel(snapshot: Snapshot(), settings: AppSettings(), launchAtLogin: true, version: "1.2.0", homeDirectory: "/fixed", now: .now,
                      updates: status).general.update
    }

    private struct Seen: Equatable {
        var notes: [String]
        var tones: [SettingsVersionUpdate.Tone]
        var title: String
        var name: String
        var action: SettingsVersionUpdate.Action?
    }

    private func seen(_ status: UpdateStatus, in language: AppLanguage) -> Seen {
        AppLanguage.$override.withValue(language) {
            let update = line(status)
            return Seen(notes: update.notes.map(\.text), tones: update.notes.map(\.tone), title: update.button.title, name: update.button.name, action: update.button.action)
        }
    }

    @Test func eachStateSaysItsLinesAndOffersItsButtonInBothLanguages() throws {
        let notice = try release()
        let downloading = UpdateProgress(version: version, stage: .downloading)
        let failed = UpdateStatus(notice: notice, problem: .stopped(.verify(.signatureInvalid)))

        #expect(seen(UpdateStatus(), in: .korean) == Seen(notes: [], tones: [], title: "업데이트 확인", name: "지금 업데이트 확인", action: .checkNow))
        #expect(seen(UpdateStatus(), in: .english) == Seen(notes: [], tones: [], title: "Check Now", name: "Check for updates now", action: .checkNow))
        #expect(seen(UpdateStatus(byHand: .upToDate), in: .korean)
            == Seen(notes: ["최신 버전이에요"], tones: [.plain], title: "업데이트 확인", name: "지금 업데이트 확인", action: .checkNow))
        #expect(seen(UpdateStatus(byHand: .checking), in: .english)
            == Seen(notes: ["Checking…"], tones: [.plain], title: "Check Now", name: "Check for updates now", action: nil))

        // A newer version, found by hand or known already: Update, as on the
        // panel, naming the version, and under it, where "You're up to date"
        // goes, that one is out, without the number the button gives.
        for status in [UpdateStatus(notice: notice), UpdateStatus(notice: notice, byHand: .newer(version))] {
            #expect(seen(status, in: .korean)
                == Seen(notes: ["새 버전이 나왔어요"], tones: [.plain], title: "1.3.0 업데이트", name: "1.3.0 버전으로 업데이트", action: .press(.install)))
            #expect(seen(status, in: .english)
                == Seen(notes: ["A new version is available"], tones: [.plain], title: "Update to 1.3.0", name: "Update to version 1.3.0",
                        action: .press(.install)))
        }

        // Under way: the progress line, and the button drawn but not pressable.
        let installing = UpdateStatus(notice: notice, progress: downloading)
        #expect(seen(installing, in: .korean)
            == Seen(notes: ["1.3.0 버전을 내려받는 중…"], tones: [.progress], title: "1.3.0 업데이트", name: "1.3.0 버전으로 업데이트", action: nil))
        #expect(seen(installing, in: .english)
            == Seen(notes: ["Downloading version 1.3.0…"], tones: [.progress], title: "Update to 1.3.0", name: "Update to version 1.3.0", action: nil))

        // Stopped: why, in the warning colour, and the release page the panel offers next.
        #expect(seen(failed, in: .korean) == Seen(notes: ["1.3.0 버전이 나왔어요", "서명이 맞지 않아 설치하지 않았어요."], tones: [.plain, .warning],
                                                  title: "내려받기", name: "1.3.0 버전 릴리스 페이지 열기", action: .press(.openPage(page))))
        #expect(seen(failed, in: .english) == Seen(notes: ["Version 1.3.0 is available", "The signature didn't match, so nothing was installed."],
                                                   tones: [.plain, .warning], title: "Download", name: "Open the release page for version 1.3.0",
                                                   action: .press(.openPage(page))))

        // Held back by a login: pressed again once it ends, it goes on.
        #expect(seen(UpdateStatus(notice: notice, problem: .busy(.login)), in: .korean)
            == Seen(notes: ["계정 로그인이 진행 중이에요. 로그인을 마친 뒤 다시 눌러 주세요."], tones: [.warning],
                    title: "1.3.0 업데이트", name: "1.3.0 버전으로 업데이트", action: .press(.install)))
    }

    /// Skipped on the panel after "Check Now" found it: the keeper's notice is
    /// gone while the press's result still says newer. The line is back to "Check Now".
    @Test func aSkippedVersionLeavesCheckNowWithNothingUnderIt() {
        #expect(seen(UpdateStatus(byHand: .newer(version)), in: .korean)
            == Seen(notes: [], tones: [], title: "업데이트 확인", name: "지금 업데이트 확인", action: .checkNow))
    }

    /// The press is the one the panel's update line offers for the same
    /// status, so both reach `UpdateController.press` with the same value.
    @Test func theButtonPressesWhatThePanelsUpdateLineDoes() throws {
        let notice = try release()
        for status in [UpdateStatus(notice: notice), UpdateStatus(notice: notice, problem: .busy(.removal)),
                       UpdateStatus(notice: notice, problem: .stopped(.download(.diskImage, .tooLarge))), UpdateStatus(problem: .notInstalled(version))] {
            let panel = PanelUpdateLine.lines(status).flatMap(\.buttons).filter { !$0.press.isSkip }
            let button = line(status).button
            #expect(panel.count == 1)
            #expect(button.action == panel.first.map { .press($0.press) })
            #expect(button.name == panel.first?.name)
        }
    }
}
