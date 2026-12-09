import Foundation
import Testing
@testable import UsageCore

/// Every write to the settings file goes through `SettingsStore.update`, which
/// reads, changes and writes under one lock: two writers that overlap (the
/// engine saving the first order, the panel saving the chart unit, the settings
/// window) both keep their change.
@Suite(.timeLimit(.minutes(1))) struct SettingsWriteTests {
    let machine = FakeMachine()

    /// Holds the first reader of the settings file until a second one has read
    /// it too, or half a second has passed. Without a lock both read the same
    /// old file and the later write drops the earlier change.
    final class OverlappingReads: FileSystem, @unchecked Sendable {
        let base: any FileSystem
        let settingsPath: String
        private let lock = NSLock()
        private var reads = 0
        let secondRead = DispatchSemaphore(value: 0)
        let firstRead = DispatchSemaphore(value: 0)

        init(base: any FileSystem, settingsPath: String) {
            self.base = base
            self.settingsPath = settingsPath
        }

        func contents(atPath path: String) throws -> Data {
            if path == settingsPath {
                let count = lock.withLock { reads += 1; return reads }
                if count == 1 {
                    firstRead.signal()
                    HoldsAThread.check()
                    _ = secondRead.wait(timeout: .now() + 0.5)
                } else if count == 2 {
                    secondRead.signal()
                }
            }
            return try base.contents(atPath: path)
        }
        func fileExists(atPath path: String) -> Bool { base.fileExists(atPath: path) }
        func isDirectory(atPath path: String) -> Bool { base.isDirectory(atPath: path) }
        func contentsOfDirectory(atPath path: String) throws -> [String] { try base.contentsOfDirectory(atPath: path) }
        func symbolicLinkDestination(atPath path: String) -> String? { base.symbolicLinkDestination(atPath: path) }
        func resolvingSymlinks(inPath path: String) -> String { base.resolvingSymlinks(inPath: path) }
        func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }
        func writeAtomically(_ data: Data, toPath path: String) throws { try base.writeAtomically(data, toPath: path) }
        func isExecutableFile(atPath path: String) -> Bool { base.isExecutableFile(atPath: path) }
    }

    func overlapping() -> (Environment, OverlappingReads) {
        var environment = machine.environment
        let files = OverlappingReads(base: machine.files, settingsPath: SettingsStore(environment: environment).path)
        environment.files = files
        return (environment, files)
    }

    /// Runs `second` on another thread as soon as `first` has read the file.
    func overlap(_ files: OverlappingReads, first: @escaping @Sendable () async -> Void, second: @escaping @Sendable () -> Void) async {
        let other = Task.detached {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    files.firstRead.wait()
                    second()
                    done.resume()
                }
            }
        }
        await first()
        await other.value
    }

    @Test(.holdsAThread) func twoOverlappingChangesBothStay() async throws {
        let (environment, files) = overlapping()
        let store = SettingsStore(environment: environment)

        await overlap(files, first: {
            _ = try? store.update { $0.chartUnit = .tokens }
        }, second: {
            _ = try? store.update { $0.accounts["/a"] = AccountSettings(name: "one") }
        })

        let saved = SettingsStore(environment: machine.environment).load()
        #expect(saved.chartUnit == .tokens)
        #expect(saved.accounts["/a"]?.name == "one")
    }

    /// The race the panel's chart unit had with the engine: the engine saves
    /// the first order as it finds the Accounts.
    @Test(.holdsAThread) func theEnginesFirstOrderAndAChartUnitPickedMeanwhileBothStay() async throws {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex")
        let (environment, files) = overlapping()
        let engine = UsageEngine(environment: environment)

        await overlap(files, first: {
            _ = await engine.restore()
        }, second: {
            _ = try? SettingsStore(environment: environment).update { $0.chartUnit = .tokens }
        })

        let saved = SettingsStore(environment: machine.environment).load()
        #expect(saved.order == [".claude", ".codex"].map(machine.path))
        #expect(saved.chartUnit == .tokens)
    }

    @Test func anUpdateThatChangesNothingWritesNothing() throws {
        let store = SettingsStore(environment: machine.environment)
        try store.update { $0.chartUnit = .tokens }
        let writes = machine.files.writes.count

        try store.update { $0.chartUnit = .tokens }

        #expect(machine.files.writes.count == writes)
    }

    @Test func anUpdateHandsBackTheSettingsAsSaved() throws {
        let store = SettingsStore(environment: machine.environment)
        try store.update { $0.order = ["/b"] }

        let after = try store.update { $0.chartUnit = .tokens }

        #expect(after == AppSettings(order: ["/b"], chartUnit: .tokens))
    }
}
