import Foundation
import Testing
@testable import UsageCore

/// The Application layer's strings when the app runs in English. Expected
/// values come from the screen terms table and the i18n report, not from the
/// code; the Korean side is covered by the other suites.
@Suite(.timeLimit(.minutes(1))) struct EnglishApplicationTests {
    let machine = FakeMachine()

    private func english<T>(_ body: () throws -> T) rethrows -> T {
        try AppLanguage.$override.withValue(.english, operation: body)
    }

    @Test func theSettingsScreenUsesTheTermsTable() {
        english {
            #expect(SettingsModel.title == "Settings")
            let sections = SettingsModel.sectionTitles
            #expect([sections.accounts, sections.display, sections.general] == ["Accounts", "Display", "General"])
            #expect(SettingsModel.addAccountTitle == "Add Account")
            #expect(SettingsModel.newAccountTitle == "Sign In to a New Account")
            #expect(SettingsModel.addFolderTitle == "Add Existing Folder…")
            #expect(SettingsAccountRow.showTitle == "Show")
            #expect(SettingsAccountRow.modelLimitsTitle == "Model limits")
            #expect(SettingsAccountRow.reloginTitle == "Sign In Again")
            #expect(PanelDisplay.usageShownTitle == "Show usage as")
            #expect(PanelDisplay.resetTimesTitle == "Reset times")
            #expect(ResetTimes.allCases.map(\.label) == ["Automatic", "Time left", "Clock time"])
            #expect(SettingsMacTotals.confirmTitle == "Turn On")
        }
    }

    @Test func theGeneralSectionSaysLaunchAtLoginRefreshAndVersion() {
        let general = english {
            SettingsModel(snapshot: Snapshot(), settings: AppSettings(), launchAtLogin: true, version: "0.1.0", homeDirectory: machine.home, now: .now).general
        }
        english {
            #expect(general.launchAtLoginTitle == "Launch at login")
            #expect(general.refreshTitle == "Refresh")
            #expect(general.refreshText == "Every 5 minutes")
            #expect(general.versionTitle == "Version")
        }
    }

    /// The display switches are told apart by a key that is the same in every
    /// language, so a row keeps its identity whatever the titles say.
    @Test func theDisplaySwitchesKeepTheirIdsAcrossLanguages() {
        let korean = AppLanguage.$override.withValue(.korean) { PanelDisplay.items }
        let english = english { PanelDisplay.items }
        #expect(korean.map(\.id) == english.map(\.id))
        #expect(Set(english.map(\.id)).count == 3)
        #expect(english.map(\.title) == ["Tokens · API-equivalent cost", "Chart", "Account email"])
        #expect(korean.map(\.title) == ["토큰 · API 환산 금액", "그래프", "계정 이메일"])
    }

    @Test func theRemovalCardReadsInEnglishWordOrder() async throws {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let account = try #require(snapshot.accounts.first { $0.name == "claude-sub" })
        let card = english { AccountRemoval(environment: machine.environment).confirmation(for: account) }

        #expect(card.title == "Remove claude-sub")
        #expect(card.note == "Signs out and moves the folder to the Trash.")
        english {
            #expect(RemovalConfirmation.openTitle == "Remove Account")
            #expect(RemovalConfirmation.removeWithoutSignOutTitle == "Remove Without Signing Out")
            #expect(RemovalConfirmation.openName("claude-sub") == "Remove claude-sub")
            #expect(RemovalConfirmation.removeName("claude-sub") == "Remove claude-sub")
            #expect(RemovalConfirmation.removeWithoutSignOutName("claude-sub") == "Remove claude-sub without signing out")
            #expect(RemovalResult.signOutFailed(.timedOut).failureText == "Couldn't sign out")
        }
    }

    @Test func aCopysCardSaysWhyItIsNotSignedOut() {
        let card = english {
            RemovalConfirmation(accountID: "x", title: RemovalConfirmation.title("codex-copy"), isCopy: true, trashLock: nil)
        }
        #expect(card.note == "Not signed out: it's a copy of another account's login. Only the folder goes to the Trash.")
    }

    @Test func theNewAccountSheetExplainsItsRefusalsInEnglish() {
        english {
            let refused = AccountCreation.preview(provider: .claude, name: "work!", accounts: [])
            #expect(refused.problem == "Names may use only letters, digits, - and _")
            let sheet = AccountCreation.preview(provider: .claude, name: "work", accounts: [])
            #expect(sheet.folderText == "Folder: ~/.claude-work")
            #expect(sheet.hint == "Settings, skills and plugins are shared with the default account. User MCP servers must be added separately.")
            #expect(AddAccountSheet.commandMissing(.codex) == "Couldn't find the codex command")
            #expect(LoginScreen(provider: .claude).title == "Sign In to Claude")
            #expect(CLILogin.failure(status: 1, progress: nil, method: .browser) == "Couldn't sign in (exit code 1)")
        }
    }

    /// A Korean string pasted into the English side would show to every
    /// English user; this catches it for the fixed strings.
    @Test func noEnglishStringHoldsKorean() {
        let strings: [String] = english {
            [
                SettingsModel.title, SettingsModel.noAccounts, SettingsModel.displayNote, SettingsModel.addAccountTitle,
                SettingsModel.newAccountTitle, SettingsModel.addFolderTitle, SettingsMacTotals.confirmText,
                SettingsMacTotals.confirmTitle, SettingsMacTotals.cancelTitle, SettingsMacDevice.thisMacTag,
                SettingsAccountRow.copyWarningText, SettingsAccountRow.reloginTitle, SettingsAccountRow.showTitle,
                SettingsAccountRow.modelLimitsTitle, SettingsAccountRow.hiddenTagText, SettingsAccountRow.copyTagText,
                SettingsAccountInfo.nameTitle, SettingsAccountInfo.badgeTitle, SettingsAccountInfo.badgeHelp, SettingsAccountInfo.folderTitle,
                PanelDisplay.usageShownTitle, PanelDisplay.resetTimesTitle,
                RemovalConfirmation.cancelTitle, RemovalConfirmation.openTitle, RemovalConfirmation.removeTitle,
                RemovalConfirmation.signOutNote, RemovalConfirmation.copyNote, RemovalConfirmation.sharedNote,
                RemovalConfirmation.copyTrashNote, RemovalConfirmation.keptSignOutNote, RemovalConfirmation.signingOut,
                RemovalConfirmation.signOutFailed, RemovalConfirmation.removeWithoutSignOutTitle, RemovalConfirmation.signedOutNotMoved,
                RemovalConfirmation.acknowledgeTitle, RemovalConfirmation.linkedNote, RemovalConfirmation.outsideHomeNote,
                RemovalConfirmation.protectedNote, RemovalConfirmation.trashFailed, RemovalConfirmation.saveFailed,
                RemovalConfirmation.notRemovable, RemovalConfirmation.loggingIn,
                AddAccountSheet.title, AddAccountSheet.providerTitle, AddAccountSheet.nameTitle, AddAccountSheet.logInTitle,
                AddAccountSheet.cancelTitle, AddAccountSheet.waitingText, AddAccountSheet.nameRule, AddAccountSheet.alreadyLoggedIn,
                AddAccountSheet.notAFolder, AddAccountSheet.folderFailed, AddAccountSheet.folderUnknown, AddAccountSheet.planChanged,
                AddAccountSheet.earlierFlowText, AddAccountSheet.clearingLeftoverText, AddAccountSheet.leftoverNotCleared,
                ExistingFolderCheck.noLogin, ExistingFolderCheck.alreadyListed,
                CLILogin.noClaudeLogin, CLILogin.timedOut, CLILogin.noCodexAuthFile,
                LoginScreen.guide, LoginScreen.waitingText, LoginScreen.cancelName, LoginScreen.codeTitle, LoginScreen.codePlaceholder,
                LoginScreen.pasteTitle, LoginScreen.copyLinkTitle, LoginScreen.openBrowserTitle, LoginScreen.codeAskedAgain,
                LoginScreen.codeNotOneLine, LoginScreen.deviceCodeTitle, LoginScreen.deviceCodeGuide, LoginScreen.deviceCodeAddressTitle,
                LoginScreen.deviceCodeCodeTitle, LoginScreen.deviceCodePending, LoginScreen.copyCodeTitle, LoginScreen.deviceCodeCaution,
                LoginScreen.deviceCodeWaitingText, LoginScreen.deviceCodeUnavailable, CodexAuthFile.notSetAside,
            ] + SettingsMacTotals.confirmDetails + PanelDisplay.items.map(\.title) + ResetTimes.allCases.map(\.label)
        }
        let korean = strings.filter { $0.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }
        #expect(korean.isEmpty, "Korean in English strings: \(korean)")
    }
}
