import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The live process runner at its time limit (app-login spec 4.3): the whole
/// process group stops, not only the process it started, so what a CLI started
/// itself does not outlive it. Runs only `/bin/sh` and `sleep`.
@Suite(.timeLimit(.minutes(1))) struct ProcessGroupTimeoutTests {
    /// Whether `pid` is gone within `seconds`. A child left behind is
    /// handed to launchd when its parent dies, which reaps it at once.
    func isGone(_ pid: pid_t, within seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    @Test func aCommandPastItsTimeLimitStopsWithWhatItStarted() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("process-group-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let childFile = folder + "/child"
        let request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", "sleep 60 & echo $! > \"$1\"; sleep 60", "sh", childFile], timeout: 1)

        await #expect(throws: ProcessError.timedOut) { try await FoundationProcessRunner().run(request) }

        let text = String(decoding: FileManager.default.contents(atPath: childFile) ?? Data(), as: UTF8.self)
        let child = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        let gone = await isGone(child, within: 3)
        // Not left running past the test when the runner leaves it.
        if !gone { kill(child, SIGKILL) }
        #expect(gone, "the shell's own sleep \(child) outlived the time limit")
    }

    /// `trap '' TERM` is inherited: the shell and its sleeps all ignore the
    /// polite stop, as a hung CLI may.
    @Test func aCommandThatIgnoresTheStopIsKilledWithWhatItStarted() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("process-group-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let childFile = folder + "/child"
        let request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", "trap '' TERM; sleep 60 & echo $! > \"$1\"; sleep 60", "sh", childFile], timeout: 1)

        await #expect(throws: ProcessError.timedOut) { try await FoundationProcessRunner().run(request) }

        let text = String(decoding: FileManager.default.contents(atPath: childFile) ?? Data(), as: UTF8.self)
        let child = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        let group = getpgid(child)
        let gone = await isGone(child, within: 6)
        // The shell ignores SIGTERM too: its whole group goes when the runner leaves it.
        if !gone { kill(group > 0 && group != getpgrp() ? -group : child, SIGKILL) }
        #expect(gone, "the shell's own sleep \(child) outlived the time limit")
    }

    /// The time-limit failure comes only once nothing of the group is left:
    /// a caller that changes nothing on that failure (a removal whose sign-out
    /// timed out) must not see the CLI act afterwards. The shell ignores the
    /// polite stop, so only the kill ends it.
    @Test func theTimeLimitFailureComesOnlyOnceTheGroupHasEnded() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("process-group-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let groupFile = folder + "/group"
        let request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", "trap '' TERM; echo $$ > \"$1\"; sleep 60 & sleep 60", "sh", groupFile], timeout: 1)

        await #expect(throws: ProcessError.timedOut) { try await FoundationProcessRunner().run(request) }

        let ended = { (group: pid_t) in kill(-group, 0) != 0 && errno == ESRCH }
        let text = String(decoding: FileManager.default.contents(atPath: groupFile) ?? Data(), as: UTF8.self)
        let group = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        try #require(group > 1 && group != getpgrp())
        let endedAtFailure = ended(group)
        // Not left running past the test when the runner leaves it.
        if !endedAtFailure { kill(-group, SIGKILL) }
        #expect(endedAtFailure, "group \(group) was still running when the time limit was reported")
    }

    @Test func aCommandWithinItsTimeLimitStillReturnsItsExitCode() async throws {
        let request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", "exit 3"], timeout: 10)

        let result = try await FoundationProcessRunner().run(request)

        #expect(result.exitCode == 3)
    }
}
