import Foundation
@testable import UsageCore

extension UsageEngine {
    /// "Reset" in the dialog `row` opened: the claim goes to what the row
    /// named when the panel drew it.
    @discardableResult
    func press(_ row: PanelResetCreditRow, account: String) async -> Snapshot {
        await claimResetCredit(row.target)
    }
}
