/// Plan names the Providers used before their plans were renamed (spec 4.4
/// Plan). A Usage Reading saved by a version from before the rename holds the
/// old name; it is shown by the current one once it is read back from the
/// state file, until a read replaces it. A name read now is shown as the
/// parser spelled it, even an unknown tier that happens to match an old name.
public enum PlanName {
    /// Saved with every Reading: one without it was saved before the rename.
    public static let savedVersion = 2

    static let renamed: [Provider: [String: String]] = [
        .claude: ["Max 20x": "Ultra", "Max 5x": "Max"],
        .codex: ["Pro 20x": "Pro 200", "Pro 5x": "Pro 100"],
    ]

    /// The current name of a plan saved before the rename.
    public static func restored(_ plan: String, provider: Provider) -> String {
        renamed[provider]?[plan] ?? plan
    }
}
