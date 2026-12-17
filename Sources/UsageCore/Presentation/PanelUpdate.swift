import Foundation

/// What the app knows of updates this run, kept in `AppState` and drawn by
/// `PanelUpdateLine.lines` and, through it, the settings screen's version
/// line (`SettingsVersionUpdate`).
public struct UpdateStatus: Equatable, Sendable {
    /// The release to tell about (`UpdateKeeper.notice`).
    public var notice: LatestRelease?
    /// An install under way.
    public var progress: UpdateProgress?
    public var problem: UpdateProblem?
    /// "Check Now" in the settings, from the press until the panel opens again.
    public var byHand: UpdateCheckByHand?

    public init(notice: LatestRelease? = nil, progress: UpdateProgress? = nil, problem: UpdateProblem? = nil, byHand: UpdateCheckByHand? = nil) {
        self.notice = notice
        self.progress = progress
        self.problem = problem
        self.byHand = byHand
    }

    /// A newer version is there to install: the panel's update line tells of
    /// it, as the notice or as the install under way. The Menu-Bar Item's
    /// update badge follows this, so it comes and goes with that line. A
    /// problem line alone names no version left to install.
    public var tellsOfNewVersion: Bool {
        PanelUpdateLine.lines(self).contains { $0.id != .problem }
    }

    /// The panel opens again: a finished check's result is old news. One
    /// still out keeps its line, so its button stays off until it ends.
    public mutating func panelOpened() {
        if byHand != .checking { byHand = nil }
    }
}

/// "Check Now" and the line under it in the settings.
public enum UpdateCheckByHand: Equatable, Sendable {
    case checking
    case newer(ReleaseVersion)
    case upToDate
    case failed
    /// GitHub asked to wait after the latest failure: nothing was sent.
    case heldBack

    public init(_ run: UpdateKeeper.CheckByHand) {
        switch run {
        case .heldBack: self = .heldBack
        case .ran(.newer(let release)): self = .newer(release.version)
        // No release at all is no newer one either.
        case .ran(.current), .ran(.noRelease): self = .upToDate
        // A tag that does not read says nothing either way.
        case .noVersion, .ran(.unknownVersion), .ran(.failed): self = .failed
        }
    }

    public static var buttonTitle: String { localized("업데이트 확인", en: "Check Now") }
    /// What VoiceOver reads: "Check Now" alone does not say what it checks.
    public static var buttonName: String { localized("지금 업데이트 확인", en: "Check for updates now") }

    /// Nil for `newer`: the version found is told by the notice, which the
    /// update line and the version line both draw. Once that version is
    /// skipped there is nothing left to tell.
    public var text: String? {
        switch self {
        case .checking: localized("확인하는 중…", en: "Checking…")
        case .newer: nil
        case .upToDate: localized("최신 버전이에요", en: "You're up to date")
        case .failed: localized("확인하지 못했어요", en: "Couldn't check for updates")
        case .heldBack: localized("확인하지 못했어요. 잠시 뒤 다시 눌러 주세요.", en: "Couldn't check for updates. Try again in a while.")
        }
    }

    /// Drawn in the warning colour.
    public var isProblem: Bool { self == .failed || self == .heldBack }
}

/// The settings' version line: one button beside the version and the lines
/// under it. While the panel has an update line, they are that line's text
/// and its next step (Update, Download, or nothing during an install), taken
/// from `PanelUpdateLine.lines`, so both screens say and do the same. Skip
/// stays on the panel. With no update line, the button is "Check Now".
/// An Update button with no line under it gets `availableText`.
public struct SettingsVersionUpdate: Equatable, Sendable {
    public enum Tone: Hashable, Sendable {
        case plain
        /// An install under way.
        case progress
        case warning
    }

    public struct Note: Hashable, Sendable {
        public var text: String
        public var tone: Tone
    }

    public enum Action: Equatable, Sendable {
        case checkNow
        /// A press the panel's update line offers too (`UpdateController.press`).
        case press(PanelUpdateLine.Press)
    }

    public struct Button: Equatable, Sendable {
        public var title: String
        /// What VoiceOver reads.
        public var name: String
        /// Nil while a check or an install is under way: drawn, not pressable.
        public var action: Action?
    }

    public var notes: [Note]
    public var button: Button

    public init(_ status: UpdateStatus) {
        let lines = PanelUpdateLine.lines(status)
        notes = lines.compactMap { line in line.text.map { Note(text: $0, tone: Self.tone(line.id)) } }
        if let progress = status.progress {
            let install = PanelUpdateLine.install(progress.version)
            button = Button(title: install.title, name: install.name, action: nil)
        } else if let next = lines.flatMap(\.buttons).first(where: { !$0.press.isSkip }) {
            button = Button(title: next.title, name: next.name, action: .press(next.press))
            // Beside the running version, a button with another number reads
            // as a label, not news. A line that holds the install back keeps
            // this place, as the check's own lines do.
            if notes.isEmpty, next.press == .install {
                notes = [Note(text: Self.availableText, tone: .plain)]
            }
        } else {
            if let byHand = status.byHand, let text = byHand.text {
                notes.append(Note(text: text, tone: byHand.isProblem ? .warning : .plain))
            }
            button = Button(title: UpdateCheckByHand.buttonTitle, name: UpdateCheckByHand.buttonName,
                            action: status.byHand == .checking ? nil : .checkNow)
        }
    }

    /// No version number: the Update button beside it names one.
    public static var availableText: String { localized("새 버전이 나왔어요", en: "A new version is available") }

    private static func tone(_ kind: PanelUpdateLine.Kind) -> Tone {
        switch kind {
        case .notice: .plain
        case .progress: .progress
        case .problem: .warning
        }
    }
}

public struct UpdateProgress: Equatable, Sendable {
    public var version: ReleaseVersion
    public var stage: UpdateStage

    public init(version: ReleaseVersion, stage: UpdateStage) {
        self.version = version
        self.stage = stage
    }
}

/// Why the panel says an install did not happen.
public enum UpdateProblem: Equatable, Sendable {
    /// Not started: a relaunch would cut this work short.
    case busy(UpdateBusy)
    /// Stopped in this run, before anything was replaced.
    case stopped(SelfUpdateFailure)
    /// Found at the next launch: the app is still not this version.
    case notInstalled(ReleaseVersion)

    /// Only work under way holds an install back; after any other problem
    /// the way left is the release page.
    var leavesInstall: Bool {
        if case .busy = self { return true }
        return false
    }
}

/// One small line above the panel's footer: the new version and its buttons,
/// an install's progress, or why an install did not happen (in the warning
/// colour). A screen never shows two buttons of the same name.
public struct PanelUpdateLine: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case notice
        case progress
        case problem
    }

    public enum Press: Equatable, Sendable {
        case skip(ReleaseVersion)
        case install
        case openPage(URL)

        var isSkip: Bool {
            if case .skip = self { return true }
            return false
        }
    }

    public struct Button: Equatable, Sendable, Identifiable {
        public var title: String
        /// What VoiceOver reads: the title with the version it acts on.
        public var name: String
        public var press: Press
        public var id: String { title }
    }

    public var id: Kind
    /// Nil when the line's button already names the version
    /// (`installTitle`): the line is its buttons alone.
    public var text: String?
    public var buttons: [Button]
    /// The leading symbol labels the line's text; a line that is its buttons
    /// alone draws none, so the buttons are not left beside an empty gap.
    public var showsIcon: Bool { text != nil }

    public static var skipTitle: String { localized("건너뛰기", en: "Skip") }
    /// Korean leaves out the particle after the number ("로"/"으로"), which
    /// depends on how the version is read aloud.
    public static func installTitle(_ version: ReleaseVersion) -> String {
        localized("\(version) 업데이트", en: "Update to \(version)")
    }
    public static var downloadTitle: String { localized("내려받기", en: "Download") }

    public static func lines(_ status: UpdateStatus) -> [PanelUpdateLine] {
        if let progress = status.progress {
            return [PanelUpdateLine(id: .progress, text: stageText(progress), buttons: [])]
        }
        var lines: [PanelUpdateLine] = []
        if let notice = status.notice {
            let version = notice.version
            let skip = Button(title: skipTitle, name: localized("\(version) 버전 건너뛰기", en: "Skip version \(version)"), press: .skip(version))
            let installs = notice.package != nil && status.problem?.leavesInstall ?? true
            let next = installs ? install(version) : download(notice.page, version: version)
            lines.append(PanelUpdateLine(id: .notice, text: installs ? nil : availableText(version), buttons: [skip, next]))
        }
        if let problem = status.problem {
            var buttons: [Button] = []
            if status.notice == nil, !problem.leavesInstall {
                var version: ReleaseVersion?
                if case .notInstalled(let missed) = problem { version = missed }
                buttons = [download(ReleaseSource.releasesPage, version: version)]
            }
            lines.append(PanelUpdateLine(id: .problem, text: problemText(problem), buttons: buttons))
        }
        return lines
    }

    static func install(_ version: ReleaseVersion) -> Button {
        Button(title: installTitle(version), name: localized("\(version) 버전으로 업데이트", en: "Update to version \(version)"), press: .install)
    }

    static func availableText(_ version: ReleaseVersion) -> String {
        localized("\(version) 버전이 나왔어요", en: "Version \(version) is available")
    }

    private static func download(_ page: URL, version: ReleaseVersion?) -> Button {
        let name = version.map { localized("\($0) 버전 릴리스 페이지 열기", en: "Open the release page for version \($0)") }
            ?? localized("릴리스 페이지 열기", en: "Open the release page")
        return Button(title: downloadTitle, name: name, press: .openPage(page))
    }

    static func stageText(_ progress: UpdateProgress) -> String {
        let version = progress.version
        switch progress.stage {
        case .downloading: return localized("\(version) 버전을 내려받는 중…", en: "Downloading version \(version)…")
        case .verifying: return localized("내려받은 파일을 확인하는 중…", en: "Checking the download…")
        case .preparing: return localized("설치를 준비하는 중…", en: "Preparing to install…")
        case .restarting: return localized("다시 여는 중…", en: "Relaunching…")
        }
    }

    static func problemText(_ problem: UpdateProblem) -> String {
        switch problem {
        case .busy(.login):
            return localized("계정 로그인이 진행 중이에요. 로그인을 마친 뒤 다시 눌러 주세요.", en: "An account sign-in is in progress. Finish it, then try again.")
        case .busy(.removal):
            return localized("계정을 지우는 중이에요. 끝난 뒤 다시 눌러 주세요.", en: "An account is being removed. Try again once it's done.")
        case .notInstalled(let version):
            return localized("\(version) 버전을 설치하지 못했어요.", en: "Version \(version) wasn't installed.")
        case .stopped(let failure):
            return stoppedText(failure)
        }
    }

    private static func stoppedText(_ failure: SelfUpdateFailure) -> String {
        switch failure {
        case .place(.notAnApp):
            return localized("앱 번들로 실행한 게 아니라서 설치하지 않았어요.", en: "Not running as an app bundle, so nothing was installed.")
        case .place(.translocated):
            return localized("macOS가 임시 위치에서 연 앱이라 설치하지 않았어요. 앱을 응용 프로그램 폴더로 옮겨 다시 열어 주세요.",
                             en: "macOS opened this copy from a temporary location. Move the app to Applications and open it again.")
        case .place(.folderNotWritable), .place(.appNotWritable):
            return localized("앱이 있는 폴더에 쓸 권한이 없어 설치하지 않았어요.", en: "No permission to write where the app is, so nothing was installed.")
        case .download:
            return localized("새 버전을 내려받지 못했어요.", en: "Couldn't download the new version.")
        case .verify(.size), .verify(.digest):
            return localized("내려받은 파일이 손상돼 설치하지 않았어요.", en: "The download was damaged, so nothing was installed.")
        case .verify(.signatureUnreadable), .verify(.signatureInvalid):
            return localized("서명이 맞지 않아 설치하지 않았어요.", en: "The signature didn't match, so nothing was installed.")
        case .bundle:
            return localized("디스크 이미지 속 앱이 이 버전과 달라 설치하지 않았어요.", en: "The app in the disk image doesn't match this release, so nothing was installed.")
        case .mount:
            return localized("디스크 이미지를 열지 못했어요.", en: "Couldn't open the disk image.")
        case .codesign:
            return localized("앱의 코드 서명이 온전하지 않아 설치하지 않았어요.", en: "The app's code signature isn't intact, so nothing was installed.")
        case .copy, .files:
            return localized("설치할 파일을 준비하지 못했어요.", en: "Couldn't prepare the files to install.")
        case .record, .waiter:
            return localized("다시 열 준비를 하지 못해 설치하지 않았어요.", en: "Couldn't set up the relaunch, so nothing was installed.")
        }
    }
}
