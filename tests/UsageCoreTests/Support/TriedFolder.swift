import Foundation
@testable import UsageCore

/// A new Account's folder as the app's flow holds it: made through
/// `NewAccountFolder`, and each CLI run begun on it and run through it, as
/// `AddAccountFlow` does.
final class TriedFolder: @unchecked Sendable {
    let path: String
    let provider: Provider
    let folder: NewAccountFolder
    private let maker: RecordingFolderMaker

    private init(path: String, provider: Provider, folder: NewAccountFolder, maker: RecordingFolderMaker) {
        self.path = path
        self.provider = provider
        self.folder = folder
        self.maker = maker
    }

    static func make(_ plan: AccountCreationPlan, creation: AccountCreation, maker: RecordingFolderMaker) throws -> TriedFolder {
        let folder = NewAccountFolder(creation: creation, maker: maker)
        try creation.make(plan, with: folder)
        return TriedFolder(path: plan.folder, provider: plan.provider, folder: folder, maker: maker)
    }

    func beginRun() -> TriedRun { TriedRun(run: folder.beginRun()!) }

    /// The run a switch takes, or nil when the flow takes no more.
    func switchRun() -> TriedRun? { folder.beginRun().map(TriedRun.init) }

    /// Whether a switch could start one more CLI in the folder now.
    func beginsAnotherRun() -> Bool { folder.beginRun() != nil }

    /// The run's CLI in the folder, then its end, as the app runs it.
    func run(_ run: TriedRun, cli: CLILogin, method: LoginMethod = .browser,
             accounts: @escaping @Sendable () async -> [AccountSnapshot]) async -> NewAccountFolder.Step {
        await folder.run(run.run, provider: provider, method: method, cli: cli, accounts: accounts, conversation: nil)
    }

    /// The run's end told directly, its CLI's group ended. `exitStatus`: the
    /// CLI ran and exited with it; nil for one cancelled before it exited.
    @discardableResult
    func ended(_ run: TriedRun, _ outcome: CLILoginOutcome, exitStatus: Int32? = nil,
               accounts: @Sendable () async -> [AccountSnapshot]) async -> NewAccountFolder.Step {
        await folder.runEnded(run.run, CLILogin.Ended(outcome: outcome, exitStatus: exitStatus), provider: provider, accounts: accounts)
    }

    /// Every move to the Trash asked of the maker.
    var trashed: [String] { maker.trashed }
    /// Where each went.
    var trashedTo: [String] { maker.trashedTo }

    func beforeTrash(_ hook: @escaping @Sendable (String) -> Void) { maker.beforeTrash = hook }
}

struct TriedRun: Sendable {
    fileprivate let run: NewAccountFolder.Run
}
