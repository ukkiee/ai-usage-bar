import Foundation
import Testing
@testable import UsageCore

/// The waiter script run for real by /bin/sh on folders in a temporary
/// directory whose names hold spaces, quotes and a $: the paths travel as
/// arguments, so none of them can change what the script does.
@Suite struct UpdateSwapTests {
    private struct Rig {
        let root: String
        let installed: String
        let update: PreparedUpdate
        let opened: String
        let opener: String

        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateSwapTests-\(UUID().uuidString)").path
            root = base + "/Apps $(touch pwned) 'q\""
            installed = root + "/AI Usage Bar.app"
            let stage = root + "/.ai-usage-bar-update.abc"
            update = PreparedUpdate(version: ReleaseVersion(tag: "1.3.0")!, installed: installed, stage: stage, newBundle: stage + "/AI Usage Bar.app",
                                    backup: stage + "/previous.app")
            opened = base + "/opened.txt"
            opener = base + "/fake open"
            let files = FileManager.default
            try files.createDirectory(atPath: installed, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: URL(fileURLWithPath: installed + "/version"))
            try files.createDirectory(atPath: update.newBundle, withIntermediateDirectories: true)
            try Data("new".utf8).write(to: URL(fileURLWithPath: update.newBundle + "/version"))
            // Records every argument it was given, one line each.
            try Data("#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done >> \"$(dirname \"$0\")/opened.txt\"\n".utf8)
                .write(to: URL(fileURLWithPath: opener))
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener)
        }

        var installedVersion: String? { try? String(contentsOfFile: installed + "/version", encoding: .utf8) }
        var openedArguments: [String] { ((try? String(contentsOfFile: opened, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

        func remove() { try? FileManager.default.removeItem(atPath: (opened as NSString).deletingLastPathComponent) }

        /// Runs the script as the app would, waiting for `pid`.
        func swap(waitingFor pid: Int32, wait: Duration = .seconds(10)) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: UpdateSwap.shell)
            process.arguments = UpdateSwap.arguments(update, waitingFor: pid, wait: wait, opener: opener)
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    /// A process that ends after `seconds`; Foundation reaps it, so kill -0 sees it gone.
    private func sleeper(_ seconds: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = [seconds]
        try process.run()
        return process
    }

    @Test func theNewBundleReplacesTheOldOnceTheAppHasEndedAndOpensByPath() throws {
        let rig = try Rig()
        defer { rig.remove() }
        let app = try sleeper("0.3")
        let pid = app.processIdentifier
        let exit = try rig.swap(waitingFor: pid)
        #expect(exit == UpdateSwap.Exit.swapped.rawValue)
        #expect(!app.isRunning)
        #expect(rig.installedVersion == "new")
        #expect(rig.openedArguments == [rig.installed, "--args", SecondLaunch.replacedFlag, String(pid)])
        // What the new copy finds in its own arguments: open passes those after --args.
        #expect(SecondLaunch.replacedProcess(in: ["/x/AIUsageBar"] + rig.openedArguments.dropFirst(2)) == pid)
        #expect(!FileManager.default.fileExists(atPath: rig.update.stage))
        #expect(!FileManager.default.fileExists(atPath: rig.root + "/pwned"))
        #expect(!FileManager.default.fileExists(atPath: "pwned"))
    }

    @Test func aNewBundleThatCannotMoveInPutsTheOldOneBack() throws {
        let rig = try Rig()
        defer { rig.remove() }
        try FileManager.default.removeItem(atPath: rig.update.newBundle)
        let exit = try rig.swap(waitingFor: try sleeper("0.1").processIdentifier)
        #expect(exit == UpdateSwap.Exit.restored.rawValue)
        #expect(rig.installedVersion == "old")
        #expect(rig.openedArguments.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.update.stage))
    }

    @Test func anAppThatDoesNotEndInTimeIsLeftAsItWas() throws {
        let rig = try Rig()
        defer { rig.remove() }
        let app = try sleeper("30")
        defer { app.terminate() }
        let exit = try rig.swap(waitingFor: app.processIdentifier, wait: .milliseconds(300))
        #expect(exit == UpdateSwap.Exit.appStillRunning.rawValue)
        #expect(app.isRunning)
        #expect(rig.installedVersion == "old")
        #expect(rig.openedArguments.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.update.newBundle))
    }

    @Test func theWaitIsSentInTenthsWithEveryPathAsItsOwnArgument() {
        let update = PreparedUpdate(version: ReleaseVersion(tag: "1.3.0")!, installed: "/a", stage: "/s", newBundle: "/s/n", backup: "/s/b")
        let arguments = UpdateSwap.arguments(update, waitingFor: 42, wait: .milliseconds(2500))
        #expect(Array(arguments.dropFirst(3)) == ["42", "25", "/a", "/s/n", "/s/b", "/s", UpdateSwap.opener, SecondLaunch.replacedFlag])
    }
}
