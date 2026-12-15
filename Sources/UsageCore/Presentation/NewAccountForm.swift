import Foundation

/// The new-account sheet between keystrokes. Each check answers one edit of the
/// service and name, and checks finish in any order; the login button and
/// Return act only on the answer for the edit the sheet shows now, and only
/// after the press checks the folder once more, so a slow check of an earlier
/// input, or a folder that gained a login since, can never make a folder or
/// start a CLI.
public struct NewAccountForm: Equatable, Sendable {
    public private(set) var sheet: AddAccountSheet
    /// Edits so far. An answer is matched to the edit it was asked for, not to
    /// the text: two names can be one Swift string ("K" and the Kelvin sign
    /// U+212A) and still be different names to discovery.
    private var edits = 0
    /// Folders earlier tries made whose links could not all be made, one per
    /// path: the next try of a folder takes it on, and leaving the flow
    /// judges every one.
    public private(set) var unclaimed: [MadeFolder] = []
    /// The name screen was left: nothing more is made and no CLI starts.
    private var left = false
    /// The press that waited for an earlier flow of its folder: its first
    /// judgement takes the wait's exception, and no later press inherits it.
    private var waited: Check?

    /// One edit of the sheet: what a check is asked for.
    public struct Check: Equatable, Sendable {
        public let provider: Provider
        public let name: String
        fileprivate let edit: Int
    }

    public init(provider: Provider = .claude) {
        sheet = AddAccountSheet(provider: provider, name: "", folderText: "", hint: "", problem: nil, canLogIn: false)
    }

    /// The service or name the user picked or typed, on every edit, even one
    /// that reads the same as before. The plan in hand answers an earlier edit,
    /// so it goes at once with the button; what the input alone decides (the
    /// folder, the hint, the name rule) shows at once, and the previous check's
    /// problem goes. A failed try's reason goes too once the input differs from
    /// the one tried; the same input checked again after the try keeps it.
    /// `accounts` lend the hint its sharing Account.
    @discardableResult
    public mutating func edit(provider: Provider, name: String, accounts: [AccountSnapshot]) -> Check {
        edits += 1
        var phase = sheet.phase
        if case .failed = phase, !Self.answers(sheet, Check(provider: provider, name: name, edit: edits)) { phase = .editing }
        sheet = AccountCreation.preview(provider: provider, name: name, accounts: accounts, phase: phase)
        return current
    }

    /// A finished check, taken only when it answers the edit shown now and no
    /// login is running. Returns whether it was taken.
    @discardableResult
    public mutating func accept(_ checked: AddAccountSheet, for check: Check) -> Bool {
        guard sheet.phase != .running, isCurrent(check), Self.answers(checked, check) else { return false }
        sheet = checked
        return true
    }

    public mutating func setPhase(_ phase: AddAccountSheet.Phase) {
        sheet.phase = phase
    }

    /// What the button would carry out now; nil until the shown edit's check
    /// passed, and while a press waits for an earlier flow of its folder.
    public var loginPlan: AccountCreationPlan? {
        guard !left, sheet.canLogIn, sheet.phase != .running, !sheet.waitsForEarlierFlow else { return nil }
        return sheet.plan
    }

    /// A press of `check` waits for an earlier flow of the same folder to end
    /// (`NewAccountFolder.waitForEarlierFlows`): the button is off and the
    /// wait shows. An edit meanwhile ends it.
    public mutating func waitForEarlierFlow(_ check: Check) {
        guard isCurrent(check) else { return }
        sheet.waitsForEarlierFlow = true
        waited = check
    }

    /// The wait of a press is over, or was let go.
    public mutating func endWait() {
        sheet.waitsForEarlierFlow = false
    }

    /// The edit the button would act on, to be checked once more before
    /// anything is made; nil while the button is off.
    public var submission: Check? {
        loginPlan == nil ? nil : current
    }

    /// The press itself. `fresh` is a check of `submission` made after the
    /// press, and `accounts` the Accounts listed once it answered. The folder
    /// and links are made, and the plan whose CLI to start comes back, only
    /// while the sheet still shows that edit, `fresh` still answers the same
    /// plan with the button on, and a last look at the folder finds no login
    /// file and no listed Account there: a login that appeared in the folder,
    /// even while the Keychain was asked, a CLI gone missing or an edit
    /// meanwhile makes nothing, and a different answer takes the sheet, saying
    /// the folder changed when its new plan could still be carried out. When
    /// making fails the plan goes with the button; the next try waits for a new
    /// check, which leaves what was made and plans only what is still missing.
    public mutating func startLogin(after fresh: AddAccountSheet, for check: Check, accounts: [AccountSnapshot], creation: AccountCreation, maker: any AccountFolderMaker) throws -> AccountCreationPlan? {
        let pressWaited = waited == check
        waited = nil
        guard isCurrent(check), var plan = loginPlan, Self.answers(fresh, check) else { return nil }
        if pressWaited, fresh.canLogIn, let next = fresh.plan, Self.onlyFreedByEarlierFlow(plan, next) {
            // The earlier flow moved its folder away while this press waited:
            // the folder is made afresh, as the wait was for.
            plan = next
            sheet.plan = next
        }
        guard fresh.canLogIn, fresh.plan == plan else {
            var answer = fresh
            answer.phase = sheet.phase
            if fresh.canLogIn { answer.problem = AddAccountSheet.planChanged }
            answer.showingRepeatedFailureOnce()
            sheet = answer
            return nil
        }
        if let refusal = creation.refusalBeforeMaking(plan, accounts: accounts) {
            sheet.problem = refusal
            sheet.plan = nil
            sheet.canLogIn = false
            sheet.showingRepeatedFailureOnce()
            return nil
        }
        let flow = maker as? NewAccountFolder
        if let flow, let earlier = unclaimed.first(where: { $0.path == plan.folder }) { flow.takeOn(earlier) }
        do {
            try creation.make(plan, with: maker)
        } catch {
            if let made = flow?.madeFolder {
                unclaimed.removeAll { $0.path == made.path }
                unclaimed.append(made)
            }
            // A folder made but not told to be the one made gets nothing more.
            loginFailed(error is UnconfirmedFolder ? AddAccountSheet.folderUnknown : AddAccountSheet.folderFailed)
            throw error
        }
        if let made = flow?.madeFolder { unclaimed.removeAll { $0 === made } }
        // The login starts: an ask to press again no longer applies.
        sheet.problem = nil
        return plan
    }

    /// The name screen was left. A press still waiting or checking makes
    /// nothing and starts no CLI, and the folders the form's tries made come
    /// back once, to be judged.
    public mutating func leave() -> [MadeFolder] {
        left = true
        sheet.waitsForEarlierFlow = false
        defer { unclaimed = [] }
        return unclaimed
    }

    /// Only an existing folder in the plan turned into one to make, of the
    /// same path, service and sharing Account, and the links differ only by
    /// what the folder that went away held: a name it held, skipped then, is
    /// linked now. Any other link, a new name or another destination, is a
    /// change the press was not shown.
    private static func onlyFreedByEarlierFlow(_ planned: AccountCreationPlan, _ fresh: AccountCreationPlan) -> Bool {
        guard !planned.createsFolder, fresh.createsFolder, planned.provider == fresh.provider,
              planned.folder == fresh.folder, planned.sharedFrom == fresh.sharedFrom else { return false }
        let freed = planned.skipped.filter { $0.reason == .alreadyInFolder }.map { PlannedLink(name: $0.name, destination: $0.destination) }
        let stillSkipped = planned.skipped.filter { $0.reason != .alreadyInFolder }
        func key(_ name: String, _ destination: String) -> String { name + "\u{0}" + destination }
        let links = { (list: [PlannedLink]) in list.map { key($0.name, $0.destination) }.sorted() }
        let skips = { (list: [SkippedLink]) in list.sorted { key($0.name, $0.destination) < key($1.name, $1.destination) } }
        return links(fresh.links) == links(planned.links + freed) && skips(fresh.skipped) == skips(stillSkipped)
    }

    /// A try that ended without a login. Its plan goes with the button until
    /// the sheet is checked again, which keeps the button off while the CLI is
    /// missing.
    public mutating func loginFailed(_ reason: String) {
        edits += 1
        sheet.plan = nil
        sheet.canLogIn = false
        sheet.phase = .failed(reason)
    }

    private var current: Check { Check(provider: sheet.provider, name: sheet.name, edit: edits) }

    private func isCurrent(_ check: Check) -> Bool {
        check.edit == edits && Self.answers(sheet, check)
    }

    /// Scalar by scalar: Swift's `==` takes canonically equivalent names as one.
    private static func answers(_ sheet: AddAccountSheet, _ check: Check) -> Bool {
        sheet.provider == check.provider && sheet.name.unicodeScalars.elementsEqual(check.name.unicodeScalars)
    }
}

/// The words of Add Account's screens before the login: the service list,
/// then the name.
public enum AddAccountScreens {
    public static var servicesGuide: String { localized("로그인할 서비스를 고르세요.", en: "Choose a service to sign in to.") }
    public static var continueTitle: String { localized("계속", en: "Continue") }

    public static func serviceName(_ provider: Provider) -> String { provider == .claude ? "Claude" : "Codex" }

    /// "Add Claude Account".
    public static func nameTitle(_ provider: Provider) -> String {
        localized(serviceName(provider) + " 계정 추가", en: "Add " + serviceName(provider) + " Account")
    }

    /// "Sign In Again" as it opens: ready, the CLI not started. Codex's CLI drops
    /// the folder's login as soon as it starts, so only the button starts it.
    public static func relogin(_ account: AccountSnapshot, homeDirectory: String, commandFound: Bool) -> AddAccountSheet {
        .relogin(account, homeDirectory: homeDirectory, commandFound: commandFound, phase: .editing)
    }
}

/// Whether a move of the panel's screens ends what Add Account's form was
/// typing (`NewAccountForm.leave`): ‹, ⌘,, the panel closing (`closed`),
/// a "Sign In Again", or any other way off its screens. The form shows on the
/// name screen and on the login screen after it: a reopened panel keeps only
/// the login screen (`reopen`), and a failed try's press is still the form's
/// there. A login already started goes on (`running`), the panel closed or not.
extension PanelNavigation {
    public static func leavesNameInput(from old: PanelNavigation, to new: PanelNavigation, running: PanelLogin?) -> Bool {
        // Any screen shown above or instead of the form's ends it: the service
        // list pushed over a reopened login screen, or "Sign In Again", which
        // takes the one form the screens keep.
        guard running == nil, old.path.contains(where: isFormScreen) else { return false }
        return !isFormScreen(new.screen)
    }

    /// Where the panel is once closed: where its next opening starts.
    public func closed(running: PanelLogin?) -> PanelNavigation {
        var next = self
        next.reopen(running: running)
        return next
    }

    private static func isFormScreen(_ screen: PanelScreen) -> Bool {
        switch screen {
        case .newAccountName, .newAccountLogin: true
        default: false
        }
    }
}
