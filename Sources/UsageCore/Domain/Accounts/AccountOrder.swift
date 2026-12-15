import Foundation

/// The order Accounts appear in everywhere.
enum AccountOrder {
    /// The first order: the Default Claude Account, the other Claude Accounts by
    /// name, then the same for Codex.
    static func initial(_ found: [FoundAccount]) -> [FoundAccount] {
        found.sorted { a, b in
            if a.provider != b.provider { return a.provider == .claude }
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.folderName < b.folderName
        }
    }

    /// The found Accounts in the saved order, and that order with every newcomer
    /// placed: right after the last Account of its Provider, or, with none yet,
    /// first (Claude) or last (Codex), which is where the first order puts them.
    /// An id the saved order holds twice keeps its first place only: one home is
    /// one Account, read once per refresh.
    static func arrange(_ found: [FoundAccount], saved: [String]) -> (accounts: [FoundAccount], order: [String]) {
        var seen: Set<String> = []
        var order = saved.filter { seen.insert($0).inserted }
        let provider = Dictionary(found.map { ($0.home, $0.provider) }, uniquingKeysWith: { first, _ in first })
        for newcomer in initial(found) where !order.contains(newcomer.home) {
            if let last = order.lastIndex(where: { provider[$0] == newcomer.provider }) {
                order.insert(newcomer.home, at: last + 1)
            } else if newcomer.provider == .claude {
                order.insert(newcomer.home, at: order.firstIndex { provider[$0] != nil } ?? order.endIndex)
            } else {
                order.append(newcomer.home)
            }
        }
        let byHome = Dictionary(found.map { ($0.home, $0) }, uniquingKeysWith: { first, _ in first })
        return (order.compactMap { byHome[$0] }, order)
    }
}
