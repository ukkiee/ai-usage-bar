import Foundation

/// What the panel's line says while an install runs.
public enum UpdateStage: Equatable, Sendable {
    case downloading
    case verifying
    case preparing
    /// Handed to the waiter; the app is quitting.
    case restarting
}

public enum SelfUpdateFailure: Error, Equatable, Sendable {
    case place(UpdatePlaceRefusal)
    case download(UpdateFileRole, UpdateDownloadFailure)
    case verify(UpdateVerifyFailure)
    case bundle(UpdateBundleRefusal)
    /// hdiutil attach failed.
    case mount(String)
    case codesign(String)
    /// ditto into the staging folder failed.
    case copy(String)
    case files(UpdateFilesFailure)
    /// The version being installed could not be written down, so the next
    /// launch could not tell whether it worked: nothing was replaced.
    case record(String)
    /// The waiter did not start; nothing was replaced.
    case waiter(String)
}

/// A verified app copied next to the installed one, ready for the waiter.
public struct PreparedUpdate: Equatable, Sendable {
    public let version: ReleaseVersion
    /// The running app's bundle, replaced in place.
    public let installed: String
    /// A hidden folder beside `installed`, so both renames stay on one volume.
    public let stage: String
    public let newBundle: String
    public let backup: String

    public init(version: ReleaseVersion, installed: String, stage: String, newBundle: String, backup: String) {
        self.version = version
        self.installed = installed
        self.stage = stage
        self.newBundle = newBundle
        self.backup = backup
    }
}

/// Downloads, checks and stages an update. Never touches the installed app:
/// the waiter replaces it once this process has ended.
public struct SelfUpdatePreparer: Sendable {
    public static let attachDeadline: Double = 60
    public static let checkDeadline: Double = 60
    public static let copyDeadline: Double = 120
    public static let detachDeadline: Double = 30
    public static let stagePrefix = ".ai-usage-bar-update."
    /// Info.plist is a few KiB.
    static let infoPlistLimit = 1024 * 1024

    public let ports: UpdatePorts
    public let processes: any ProcessRunner
    public let current: ReleaseVersion
    public let publicKey: Data

    public init(ports: UpdatePorts, processes: any ProcessRunner, current: ReleaseVersion, publicKey: Data = UpdateTrust.publicKey) {
        self.ports = ports
        self.processes = processes
        self.current = current
        self.publicKey = publicKey
    }

    private var files: any UpdateFiles { ports.files }

    /// The download folder (and the mount inside it) is gone when this
    /// returns, whatever happened; the stage is left only on success.
    public func prepare(_ release: LatestRelease, package: UpdatePackage, bundlePath: String,
                        progress: @Sendable (UpdateStage) async -> Void) async -> Result<PreparedUpdate, SelfUpdateFailure> {
        let installed = (bundlePath as NSString).standardizingPath
        if case .failure(let refusal) = UpdatePlace.check(bundlePath: installed, isWritable: files.isWritable) { return .failure(.place(refusal)) }
        await progress(.downloading)
        let work: String
        do { work = try files.makeUniqueFolder(in: files.temporaryDirectory, prefix: "ai-usage-bar-update.") } catch { return .failure(.files(error)) }
        defer { files.remove(work) }
        let diskImage = work + "/" + package.diskImage.name
        let signature = work + "/" + package.signature.name
        for (file, path) in [(package.diskImage, diskImage), (package.signature, signature)] {
            if case .failure(let failure) = await ports.downloader.download(file, to: path) { return .failure(.download(file.role, failure)) }
        }

        await progress(.verifying)
        do {
            let image = try files.read(diskImage, limit: UpdateFileRole.diskImage.byteLimit)
            let signed = try files.read(signature, limit: UpdateFileRole.signature.byteLimit)
            if case .failure(let failure) = UpdateVerify.check(diskImage: image, signatureFile: signed, package: package, crypto: ports.crypto, publicKey: publicKey) {
                return .failure(.verify(failure))
            }
        } catch {
            return .failure(.files(error))
        }

        await progress(.preparing)
        let mount = work + "/mount"
        do { try files.makeFolder(mount) } catch { return .failure(.files(error)) }
        if let reason = await run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount, diskImage], Self.attachDeadline) {
            return .failure(.mount(reason))
        }
        let staged = await stage(from: mount + "/" + UpdateBundle.name, version: release.version, installed: installed)
        if await run("/usr/bin/hdiutil", ["detach", mount], Self.detachDeadline) != nil {
            _ = await run("/usr/bin/hdiutil", ["detach", "-force", mount], Self.detachDeadline)
        }
        return staged
    }

    private func stage(from app: String, version: ReleaseVersion, installed: String) async -> Result<PreparedUpdate, SelfUpdateFailure> {
        guard files.exists(app) else { return .failure(.bundle(.missing)) }
        let info: Data
        do { info = try files.read(app + "/Contents/Info.plist", limit: Self.infoPlistLimit) } catch { return .failure(.bundle(.unreadable)) }
        if case .failure(let refusal) = UpdateBundle.check(infoPlist: info, expected: version, current: current) { return .failure(.bundle(refusal)) }
        if let reason = await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app], Self.checkDeadline) {
            return .failure(.codesign(reason))
        }
        let stage: String
        do { stage = try files.makeUniqueFolder(in: (installed as NSString).deletingLastPathComponent, prefix: Self.stagePrefix) } catch {
            return .failure(.files(error))
        }
        let newBundle = stage + "/" + UpdateBundle.name
        if let reason = await run("/usr/bin/ditto", [app, newBundle], Self.copyDeadline) {
            files.remove(stage)
            return .failure(.copy(reason))
        }
        return .success(PreparedUpdate(version: version, installed: installed, stage: stage, newBundle: newBundle, backup: stage + "/previous.app"))
    }

    /// Nil on exit 0, else why.
    private func run(_ executable: String, _ arguments: [String], _ deadline: Double) async -> String? {
        let name = (executable as NSString).lastPathComponent
        do {
            let result = try await processes.run(ProcessRequest(executable: executable, arguments: arguments, timeout: deadline))
            if result.exitCode == 0 { return nil }
            let said = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return said.isEmpty ? "\(name) exited \(result.exitCode)" : "\(name) exited \(result.exitCode): \(said)"
        } catch {
            return "\(name): \(error)"
        }
    }
}

/// The /bin/sh script that swaps the bundles after the app has quit. It runs
/// in its own session so the app's end does not take it along, and gets every
/// path as a positional argument: none is ever part of the script's text.
public enum UpdateSwap {
    public static let shell = "/bin/sh"
    public static let opener = "/usr/bin/open"
    /// The app's quit has nothing to wait for; the rest is slack for a slow Mac.
    public static let exitWait: Duration = .seconds(20)
    /// $0 in the script, as ps shows it.
    public static let name = "ai-usage-bar-update"

    /// How the script ended, for the tests and anyone reading its exit status.
    public enum Exit: Int32, Sendable {
        case swapped = 0
        /// The app was still running at `exitWait`: nothing changed.
        case appStillRunning = 3
        /// The installed bundle could not be moved aside: nothing changed.
        case oldNotMoved = 4
        /// The new bundle did not move in; the old one is back in place.
        case restored = 5
        /// Neither moved back: the old bundle is left in the stage as `backup`.
        case restoreFailed = 6
        /// Swapped, but open failed.
        case notOpened = 7
    }

    /// The new copy is told which process it replaced (`SecondLaunch.replacedFlag`),
    /// so a list of running apps that still shows the old one cannot end it.
    public static let script = """
        pid=$1 tenths=$2 app=$3 new=$4 backup=$5 stage=$6 opener=$7 flag=$8
        waited=0
        while kill -0 "$pid" 2>/dev/null; do
            if [ "$waited" -ge "$tenths" ]; then rm -rf "$stage"; exit 3; fi
            sleep 0.1
            waited=$((waited + 1))
        done
        if ! mv "$app" "$backup"; then rm -rf "$stage"; exit 4; fi
        if ! mv "$new" "$app"; then
            if mv "$backup" "$app"; then rm -rf "$stage"; exit 5; fi
            exit 6
        fi
        "$opener" "$app" --args "$flag" "$pid"
        opened=$?
        rm -rf "$stage"
        if [ "$opened" -ne 0 ]; then exit 7; fi
        exit 0
        """

    /// Arguments for `shell`. The installed app is opened by its path, not by
    /// bundle ID, which could pick another copy on the Mac.
    public static func arguments(_ update: PreparedUpdate, waitingFor pid: Int32, wait: Duration = exitWait, opener: String = opener) -> [String] {
        let tenths = wait.components.seconds * 10 + wait.components.attoseconds / 100_000_000_000_000_000
        return ["-c", script, name, String(pid), String(tenths), update.installed, update.newBundle, update.backup, update.stage, opener,
                SecondLaunch.replacedFlag]
    }
}

/// What the next launch makes of the version an install was started for.
public enum UpdateAftermath: Equatable, Sendable {
    /// No install was started.
    case none
    case installed(ReleaseVersion)
    /// This app is not that version: the swap did not happen.
    case notInstalled(ReleaseVersion)

    public static func after(installing: ReleaseVersion?, current: ReleaseVersion?) -> UpdateAftermath {
        guard let installing else { return .none }
        return current == installing ? .installed(installing) : .notInstalled(installing)
    }
}

/// Work a relaunch would cut short, which holds an install back.
public enum UpdateBusy: Equatable, Sendable {
    /// A CLI login (a new Account or "Sign In Again") is running: quitting
    /// ends its CLI, and the user would have to start over.
    case login
    /// An Account's removal is signing out or moving its folder.
    case removal

    /// Asked when "Install and Relaunch" is pressed and again right before
    /// the app quits. A login comes first: it is the one the user sees.
    public static func of(loginRunning: Bool, removalRunning: Bool) -> UpdateBusy? {
        if loginRunning { return .login }
        if removalRunning { return .removal }
        return nil
    }

    /// How long the app waits for a refresh under way (it may be running
    /// Claude Code for a Delegated Refresh) before it quits for the swap
    /// anyway, as the Quit button would.
    public static let refreshWait: Duration = .seconds(60)
}
