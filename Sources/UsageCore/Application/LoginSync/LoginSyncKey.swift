import CryptoKit
import Foundation

/// The key that seals a Codex login on its way through iCloud Drive (Login Sync,
/// ADR 0006). One Mac makes it and the others paste it; it never goes to iCloud,
/// so a reader of iCloud Drive alone cannot open a sealed login.
public struct LoginSyncKey: Equatable, Sendable {
    static let prefix = "AUB1-"
    static let byteCount = 32

    let bytes: Data

    init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    public static func generate() -> LoginSyncKey {
        LoginSyncKey(bytes: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })!
    }

    /// The form shown to the user and pasted on another Mac.
    public var text: String {
        Self.prefix + bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Spaces and line breaks anywhere are ignored: a pasted key may carry them.
    public init?(text: String) {
        let compact = text.filter { !$0.isWhitespace }
        guard compact.hasPrefix(Self.prefix) else { return nil }
        var body = String(compact.dropFirst(Self.prefix.count))
        guard body.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        body = body.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: body) else { return nil }
        self.init(bytes: data)
    }

    var symmetric: SymmetricKey { SymmetricKey(data: bytes) }

    /// Tells two Macs' keys apart without giving either away: 16 hex digits of an HMAC.
    var check: String {
        let code = HMAC<SHA256>.authenticationCode(for: Data("ai-usage-bar codex login sync key check 1".utf8), using: symmetric)
        return String(code.map { String(format: "%02x", $0) }.joined().prefix(16))
    }
}

/// `codex-login-sync.key` in the app's state folder, owner-only like the
/// `auth.json` whose tokens it seals.
public struct LoginSyncKeyStore: Sendable {
    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    var path: String { environment.stateDirectory + "/codex-login-sync.key" }

    public enum Loaded: Equatable, Sendable {
        case missing
        case key(LoginSyncKey)
        /// There, but not a key this app wrote, or not readable.
        case unreadable
    }

    public func load() -> Loaded {
        guard environment.files.mayExist(atPath: path) else { return .missing }
        guard let data = try? environment.files.contents(atPath: path) else { return .unreadable }
        guard let key = LoginSyncKey(text: String(decoding: data, as: UTF8.self)) else { return .unreadable }
        return .key(key)
    }

    public func save(_ key: LoginSyncKey) throws {
        try environment.files.createDirectory(atPath: environment.stateDirectory)
        try environment.files.writeOwnerOnly(Data((key.text + "\n").utf8), toPath: path)
    }

    /// Whether a key file may be there, told without reading it: a key the
    /// user did not consent to use is never read.
    public var mayExist: Bool { environment.files.mayExist(atPath: path) }

    public func remove() throws {
        try environment.files.removeFile(atPath: path)
    }
}
