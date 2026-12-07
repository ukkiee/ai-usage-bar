import CryptoKit
import Foundation

/// The `claudeAiOauth` part of a Claude credential: only what the app reads.
public struct ClaudeOAuth: Equatable, Sendable {
    public var accessToken: String
    public var expiresAt: Date?
    public var rateLimitTier: String?
    public var subscriptionType: String?
    /// Only compared, as a fingerprint, to find copies of one login.
    public var refreshToken: String? = nil

    /// A token with no expiry is taken as valid; the usage call finds out.
    public func isValid(at now: Date) -> Bool {
        guard !accessToken.isEmpty else { return false }
        guard let expiresAt else { return true }
        return expiresAt > now
    }

    /// The plan by its current name: tier "…_max_20x" is "Ultra" and "…_max_5x"
    /// is "Max" (the plans once sold as Max 20x and Max 5x). Another tier keeps
    /// its spelling with a capital first letter ("default_claude_team" → "Team",
    /// "future_enterprise" → "Future_enterprise"); with no tier, the
    /// subscription the same way ("pro" → "Pro", "futurePlus" → "FuturePlus").
    /// "default_claude_ai" is the tier every plan below Max shares and names no plan.
    public var planName: String {
        var tier = (rateLimitTier ?? "").trimmingCharacters(in: .whitespaces)
        for prefix in ["default_claude_", "claude_", "default_"] where tier.hasPrefix(prefix) {
            tier.removeFirst(prefix.count)
            break
        }
        if let renamed = Self.tierNames[tier.lowercased()] { return renamed }
        if !tier.isEmpty, tier != "ai" { return tier.prefix(1).uppercased() + tier.dropFirst() }
        let subscription = (subscriptionType ?? "").trimmingCharacters(in: .whitespaces)
        return subscription.prefix(1).uppercased() + subscription.dropFirst()
    }

    static let tierNames = ["max_20x": "Ultra", "max_5x": "Max"]
}

public enum ClaudeCredentialLookup: Equatable, Sendable {
    case found(ClaudeOAuth)
    case absent
    /// The Keychain could not be read: a prompt nobody answers, or `security`
    /// failing for another reason than a missing item, with no file store to
    /// answer instead. Whether a login is there is unknown, so the Account stays.
    case blocked

    /// A credential was read.
    public var isFound: Bool {
        if case .found = self { return true }
        return false
    }
}

/// Reads a Claude Account's credential. Read-only: nothing here, nor anywhere in
/// the app, writes a Claude credential (ADR 0001).
public struct ClaudeCredentialStore: Sendable {
    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    /// The Keychain item and `<home>/.credentials.json` can both hold a credential:
    /// a login that moved to the file store leaves its old Keychain item behind,
    /// never refreshed again. So the one that expires later wins, and a tie or a
    /// missing expiry keeps the Keychain's.
    public func read(home: String) async -> ClaudeOAuth? {
        if case .found(let oauth) = await lookup(home: home) { return oauth }
        return nil
    }

    public func lookup(home: String) async -> ClaudeCredentialLookup {
        guard case .read(let keychain, let stored) = await readStores(home: home) else { return .blocked }
        guard let keychain else { return stored.map(ClaudeCredentialLookup.found) ?? .absent }
        if let stored, let mine = stored.expiresAt, let theirs = keychain.expiresAt, mine > theirs {
            return .found(stored)
        }
        return .found(keychain)
    }

    /// Whether either store holds a credential with an access token: what a
    /// CLI that exited 0 must leave to count as logged in. Unlike `lookup`, no
    /// store is picked first, so an empty `claudeAiOauth` in one store does not
    /// hide the other's token. A Keychain `lookup` takes as blocked confirms
    /// nothing.
    public func holdsToken(home: String) async -> Bool {
        guard case .read(let keychain, let stored) = await readStores(home: home) else { return false }
        return [keychain, stored].contains { $0.map { !$0.accessToken.isEmpty } ?? false }
    }

    private enum Stores {
        case read(keychain: ClaudeOAuth?, file: ClaudeOAuth?)
        case blocked
    }

    /// Both stores as `lookup` and `holdsToken` see them.
    private func readStores(home: String) async -> Stores {
        let service = ClaudeKeychainService.name(home: home, homeDirectory: environment.homeDirectory)
        switch await environment.keychain.readGenericPassword(service: service) {
        case .found(let text):
            return .read(keychain: Self.oauth(from: Data(text.utf8)), file: readFileStore(home: home))
        case .blocked:
            // The item exists but a prompt nobody can answer is in the way. The file
            // store's copy may be one Claude Code stopped refreshing, so it must not
            // stand in.
            environment.log.log("claude \(home): keychain read timed out (prompt?), skipping this read")
            return .blocked
        case .notFound:
            return .read(keychain: nil, file: readFileStore(home: home))
        case .failed(let why):
            // A file store still answers, as when the Keychain holds no item; with
            // none, the folder must not drop out of the Accounts over a read that failed.
            environment.log.log("claude \(home): keychain read failed (\(why))")
            guard let stored = readFileStore(home: home) else { return .blocked }
            return .read(keychain: nil, file: stored)
        }
    }

    /// Whether the Keychain holds, or may hold, a Claude login for `home`: any
    /// answer but "no such item". Unlike `lookup`, an item whose text does not
    /// parse counts, so the new-account sheet never logs in over it.
    public func keychainMayHoldLogin(home: String) async -> Bool {
        let service = ClaudeKeychainService.name(home: home, homeDirectory: environment.homeDirectory)
        return await environment.keychain.readGenericPassword(service: service) != .notFound
    }

    private func readFileStore(home: String) -> ClaudeOAuth? {
        guard let data = try? environment.files.contents(atPath: home + "/.credentials.json") else { return nil }
        return Self.oauth(from: data)
    }

    static func oauth(from data: Data) -> ClaudeOAuth? {
        guard let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = blob["claudeAiOauth"] as? [String: Any] else { return nil }
        let expiresAt = ClaudeUsage.number(oauth["expiresAt"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        return ClaudeOAuth(
            accessToken: oauth["accessToken"] as? String ?? "",
            expiresAt: expiresAt,
            rateLimitTier: oauth["rateLimitTier"] as? String,
            subscriptionType: oauth["subscriptionType"] as? String,
            refreshToken: oauth["refreshToken"] as? String
        )
    }
}

public enum ClaudeKeychainService {
    public static let base = "Claude Code-credentials"

    /// The Default Account (`~/.claude`) uses the bare name. Any other home adds the
    /// first 8 hex digits of the SHA-256 of its path: NFC, absolute, exactly as
    /// written (no symlink resolution, no trailing slash), because that is the
    /// spelling Claude Code hashed from CLAUDE_CONFIG_DIR.
    public static func name(home: String, homeDirectory: String) -> String {
        if home == homeDirectory + "/.claude" { return base }
        let bytes = Data(home.precomposedStringWithCanonicalMapping.utf8)
        let hex = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return base + "-" + hex.prefix(8)
    }
}
