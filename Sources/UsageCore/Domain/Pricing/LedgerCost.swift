import Foundation

extension TokenLedger {
    /// One Account's API-Equivalent Cost in `period`. Tokens of an Unpriced
    /// Model (every model, with no table) are left out and make it a lower bound.
    public func cost(account: String, period: TokenPeriod, prices: PriceTable?) -> APIEquivalentCost {
        cost(prices: prices) { $0.account == account && period.contains($0.day, today: today) }
    }

    /// One Account's API-Equivalent Cost on one date, for the Usage Chart.
    public func cost(account: String, day: LedgerDay, prices: PriceTable?) -> APIEquivalentCost {
        cost(prices: prices) { $0.account == account && $0.day == day }
    }

    private func cost(prices: PriceTable?, where included: (LedgerKey) -> Bool) -> APIEquivalentCost {
        var total = APIEquivalentCost.zero
        for (key, counts) in rows where included(key) && !counts.isZero {
            if let price = prices?.price(for: key.model) {
                total.dollars += price.cost(of: counts, modifiers: [key.speed, key.inferenceGeo])
            } else {
                total.isLowerBound = true
            }
        }
        return total
    }
}
