import Foundation

/// What the app knows of updates this run, kept in `AppState` and drawn by
/// `PanelUpdateLine.lines`.
public struct UpdateStatus: Equatable, Sendable {
    /// The release to tell about (`UpdateKeeper.notice`).
    public var notice: LatestRelease?
    /// An install under way.
    public var progress: UpdateProgress?
    public var problem: UpdateProblem?

    public init(notice: LatestRelease? = nil, progress: UpdateProgress? = nil, problem: UpdateProblem? = nil) {
        self.notice = notice
        self.progress = progress
        self.problem = problem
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
    }

    public struct Button: Equatable, Sendable, Identifiable {
        public var title: String
        /// What VoiceOver reads: the title with the version it acts on.
        public var name: String
        public var press: Press
        public var id: String { title }
    }

    public var id: Kind
    public var text: String
    public var buttons: [Button]

    public static var skipTitle: String { localized("건너뛰기", en: "Skip") }
    public static var installTitle: String { localized("설치하고 다시 열기", en: "Install and Relaunch") }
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
            let next = installs
                ? Button(title: installTitle, name: localized("\(version) 버전 설치하고 다시 열기", en: "Install version \(version) and relaunch"), press: .install)
                : download(notice.page, version: version)
            lines.append(PanelUpdateLine(id: .notice, text: localized("\(version) 버전이 나왔어요", en: "Version \(version) is available"), buttons: [skip, next]))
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
