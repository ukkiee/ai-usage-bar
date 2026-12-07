import Foundation

/// What some Token Usage would have cost at public API prices. When it leaves
/// out an Unpriced Model's tokens it is a lower bound, shown with a "+".
public struct APIEquivalentCost: Equatable, Sendable {
    public var dollars: Double
    public var isLowerBound: Bool

    public static let zero = APIEquivalentCost(dollars: 0)

    public init(dollars: Double, isLowerBound: Bool = false) {
        self.dollars = dollars
        self.isLowerBound = isLowerBound
    }

    public static func + (lhs: APIEquivalentCost, rhs: APIEquivalentCost) -> APIEquivalentCost {
        APIEquivalentCost(dollars: lhs.dollars + rhs.dollars, isLowerBound: lhs.isLowerBound || rhs.isLowerBound)
    }
}
