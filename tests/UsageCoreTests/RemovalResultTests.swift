import Foundation
import Testing
@testable import UsageCore

/// Which removal results forget the Account (app-login spec 4.5, 4.9, 4.12-4;
/// AC-3, AC-5). The app takes the Account off the settings' list and the
/// Token Usage ledger exactly when `forgetsAccount` is true, so each result's
/// answer is pinned here from the spec, not from the implementation. Not
/// seen here: the app target acting on that answer (`AppDelegate` calling
/// `engine.accountRemoved`), which has no tests.
@Suite struct RemovalResultTests {
    /// Every kind of `RemovalResult`. `init(_:)` switches over every case,
    /// so a new result does not compile until it gets a kind here, and with
    /// it an expected answer.
    enum Kind: CaseIterable {
        case removed, signOutFailed, signedOutNotMoved, trashFailed, saveFailed, notRemovable, loggingIn

        init(_ result: RemovalResult) {
            switch result {
            case .removed: self = .removed
            case .signOutFailed: self = .signOutFailed
            case .signedOutNotMoved: self = .signedOutNotMoved
            case .trashFailed: self = .trashFailed
            case .saveFailed: self = .saveFailed
            case .notRemovable: self = .notRemovable
            case .loggingIn: self = .loggingIn
            }
        }

        /// Each result as a removal ends with it; every sign-out failure for
        /// `signOutFailed`.
        var examples: [RemovalResult] {
            switch self {
            case .removed: [.removed]
            case .signOutFailed:
                [.noCommand, .couldNotStart("no such file"), .timedOut, .exitCode(1), .loginRemains, .unconfirmed("keychain blocked")].map { .signOutFailed($0) }
            case .signedOutNotMoved: [.signedOutNotMoved]
            case .trashFailed: [.trashFailed]
            case .saveFailed: [.saveFailed]
            case .notRemovable: [.notRemovable]
            case .loggingIn: [.loggingIn]
            }
        }

        /// Forgotten: a removal that worked (a copy and a folder that stays
        /// included, both end as `removed`) and a folder signed out but not
        /// moved (4.12-4). Nothing changes after a failed sign-out, a failed
        /// Trash, a login running or a Default Account. A failed save leaves
        /// the settings holding the Account, so the app keeps it too.
        var forgets: Bool {
            switch self {
            case .removed, .signedOutNotMoved: true
            case .signOutFailed, .trashFailed, .saveFailed, .notRemovable, .loggingIn: false
            }
        }
    }

    @Test func eachResultForgetsTheAccountExactlyAsTheSpecSays() {
        for kind in Kind.allCases {
            for result in kind.examples {
                #expect(Kind(result) == kind, "\(result) is listed under \(kind)")
                #expect(result.forgetsAccount == kind.forgets, "\(result)")
            }
        }
    }
}
