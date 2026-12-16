import Foundation

/// The key every update's signature must verify against. The app is signed
/// ad hoc, so its code signature cannot say who built a download; this key
/// can (ADR 0009). scripts/release-sign.swift reads the base64 line below, so
/// keep it one line in this form.
public enum UpdateTrust {
    public static let publicKeyBase64 = "zkAKn4aEnu5Hkc67RJw8mByDqBn2f90jysawkQeXdV4="

    /// The raw 32 bytes.
    public static var publicKey: Data {
        guard let raw = Data(base64Encoded: publicKeyBase64), raw.count == 32 else { preconditionFailure("fixed key") }
        return raw
    }
}

/// Which of the two files of an update.
public enum UpdateFileRole: String, Equatable, Sendable, CaseIterable {
    case diskImage
    case signature

    /// Generous for the disk image: it is a fraction of this today. A
    /// signature file is one base64 line.
    public var byteLimit: Int {
        switch self {
        case .diskImage: 64 * 1024 * 1024
        case .signature: 1024
        }
    }

    /// For the whole download, redirects included.
    public var timeout: Duration {
        switch self {
        case .diskImage: .seconds(600)
        case .signature: .seconds(30)
        }
    }
}

/// One asset of a release as the reply lists it. Every field is optional so a
/// release with an odd asset still reads; `UpdatePackage.select` decides.
/// Also how the app keeps the two chosen assets between launches.
public struct ReleaseAsset: Codable, Equatable, Sendable {
    public var name: String?
    public var size: Int?
    /// "sha256:<hex>", as GitHub lists it.
    public var digest: String?
    public var url: String?

    public init(name: String?, size: Int?, digest: String?, url: String?) {
        self.name = name
        self.size = size
        self.digest = digest
        self.url = url
    }

    enum CodingKeys: String, CodingKey {
        case name, size, digest
        case url = "browser_download_url"
    }
}

/// A file of an update that passed `UpdatePackage.select`.
public struct UpdateFile: Equatable, Sendable {
    public let role: UpdateFileRole
    public let name: String
    public let url: URL
    public let size: Int
    public let sha256: Data
}

public enum UpdatePackageRefusal: Error, Equatable, Sendable {
    case missing(UpdateFileRole)
    case duplicate(UpdateFileRole)
    case noDigest(UpdateFileRole)
    case noSize(UpdateFileRole)
    case tooLarge(UpdateFileRole)
    case addressNotAllowed(UpdateFileRole)
}

/// The disk image and its signature, when a release offers both in the form
/// the app installs from. Without one the notice opens the release page.
public struct UpdatePackage: Equatable, Sendable {
    public let diskImage: UpdateFile
    public let signature: UpdateFile
    /// The two assets as read, for keeping; read back through `select` again.
    public let assets: [ReleaseAsset]

    /// GitHub serves release assets from github.com and redirects to its own
    /// storage hosts. Checked on every hop, so a download never leaves them.
    public static let downloadHosts: Set<String> = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]

    /// The name .github/workflows/release.yml gives the disk image of `tag`.
    public static func diskImageName(tag: String) -> String { "AI-Usage-Bar-\(tag).dmg" }
    public static func signatureName(tag: String) -> String { diskImageName(tag: tag) + ".sig" }

    public static func select(_ assets: [ReleaseAsset], tag: String) -> Result<UpdatePackage, UpdatePackageRefusal> {
        let names: [(UpdateFileRole, String)] = [(.diskImage, diskImageName(tag: tag)), (.signature, signatureName(tag: tag))]
        var files: [UpdateFile] = []
        var kept: [ReleaseAsset] = []
        for (role, name) in names {
            let matching = assets.filter { $0.name == name }
            guard let asset = matching.first else { return .failure(.missing(role)) }
            guard matching.count == 1 else { return .failure(.duplicate(role)) }
            guard let sha256 = asset.digest.flatMap(sha256(digest:)) else { return .failure(.noDigest(role)) }
            guard let size = asset.size, size > 0 else { return .failure(.noSize(role)) }
            guard size <= role.byteLimit else { return .failure(.tooLarge(role)) }
            guard let url = asset.url.flatMap({ downloadURL($0, tag: tag, name: name) }) else { return .failure(.addressNotAllowed(role)) }
            files.append(UpdateFile(role: role, name: name, url: url, size: size, sha256: sha256))
            kept.append(asset)
        }
        return .success(UpdatePackage(diskImage: files[0], signature: files[1], assets: kept))
    }

    /// This repository's releases/download path for `tag` on github.com over
    /// https, ending in the asset's own name; nothing else is ever fetched first.
    public static func downloadURL(_ text: String, tag: String, name: String) -> URL? {
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https", parts.host?.lowercased() == ReleaseSource.pageHost,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        // The path is decoded here, so "%2e%2e" is caught as "..".
        let segments = parts.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count == 7, segments[0].isEmpty, segments[1].lowercased() == ReleaseSource.owner,
              segments[2].lowercased() == ReleaseSource.repository, segments[3] == "releases", segments[4] == "download",
              segments[5] == tag, segments[6] == name
        else { return nil }
        return parts.url
    }

    public static func followsRedirect(to url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased() else { return false }
        return parts.scheme?.lowercased() == "https" && downloadHosts.contains(host)
            && parts.user == nil && parts.password == nil && (parts.port == nil || parts.port == 443)
    }

    /// "sha256:" and 64 hex digits, either case.
    static func sha256(digest: String) -> Data? {
        let prefix = "sha256:"
        guard digest.hasPrefix(prefix) else { return nil }
        let hex = Array(digest.dropFirst(prefix.count).utf8)
        guard hex.count == 64 else { return nil }
        var bytes = Data(capacity: 32)
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let high = hexValue(hex[index]), let low = hexValue(hex[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x61...0x66: byte - 0x61 + 10
        case 0x41...0x46: byte - 0x41 + 10
        default: nil
        }
    }
}

public enum UpdateVerifyFailure: Error, Equatable, Sendable {
    /// Not the size the release listed.
    case size(UpdateFileRole)
    /// Not the SHA-256 the release listed: damaged on the way. The same reply
    /// lists the digest and the address, so it says nothing about who made it.
    case digest(UpdateFileRole)
    /// The signature file is not one base64 line of 64 bytes.
    case signatureUnreadable
    /// Signed with another key, or the disk image is not the signed one.
    case signatureInvalid
}

public enum UpdateVerify {
    /// Size, then SHA-256 of each file, then the Ed25519 signature over the
    /// disk image's bytes. Only the signature says the disk image came from
    /// the key's holder.
    public static func check(diskImage: Data, signatureFile: Data, package: UpdatePackage, crypto: any ReleaseCrypto,
                             publicKey: Data = UpdateTrust.publicKey) -> Result<Void, UpdateVerifyFailure> {
        for (file, bytes) in [(package.diskImage, diskImage), (package.signature, signatureFile)] {
            guard bytes.count == file.size else { return .failure(.size(file.role)) }
            guard crypto.sha256(bytes) == file.sha256 else { return .failure(.digest(file.role)) }
        }
        guard let signature = signature(in: signatureFile) else { return .failure(.signatureUnreadable) }
        return crypto.isValidSignature(signature, of: diskImage, publicKey: publicKey) ? .success(()) : .failure(.signatureInvalid)
    }

    /// One base64 line of 64 bytes, a final newline allowed. scripts/release-sign.swift
    /// writes this form and reads it back the same way.
    public static func signature(in file: Data) -> Data? {
        guard let text = String(data: file, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains(where: \.isWhitespace), let signature = Data(base64Encoded: text), signature.count == 64
        else { return nil }
        return signature
    }
}

public enum UpdatePlaceRefusal: Error, Equatable, Sendable {
    /// Not running from an .app bundle (`swift run`).
    case notAnApp
    /// macOS runs a quarantined app from a random read-only copy until it is moved.
    case translocated
    case folderNotWritable
    case appNotWritable
}

public enum UpdatePlace {
    /// Asked right before installing: the folder and bundle must take a rename by this user.
    public static func check(bundlePath: String, isWritable: (String) -> Bool) -> Result<Void, UpdatePlaceRefusal> {
        let path = (bundlePath as NSString).standardizingPath
        guard path.hasPrefix("/"), (path as NSString).lastPathComponent.hasSuffix(".app") else { return .failure(.notAnApp) }
        guard !path.contains("/AppTranslocation/") else { return .failure(.translocated) }
        guard isWritable((path as NSString).deletingLastPathComponent) else { return .failure(.folderNotWritable) }
        guard isWritable(path) else { return .failure(.appNotWritable) }
        return .success(())
    }
}

public enum UpdateBundleRefusal: Error, Equatable, Sendable {
    /// No app by the expected name in the disk image.
    case missing
    case unreadable
    case bundleID(String?)
    /// Not the version the release is tagged with.
    case version(String?)
    /// Not newer than the app that runs.
    case notNewer(ReleaseVersion)
}

public enum UpdateBundle {
    /// The bundle's name and id as scripts/bundle.sh makes them (a test holds the three together).
    public static let name = "AI Usage Bar.app"
    public static let bundleID = "io.github.ukkiee.ai-usage-bar"

    public static func check(infoPlist: Data, expected: ReleaseVersion, current: ReleaseVersion) -> Result<Void, UpdateBundleRefusal> {
        guard let info = (try? PropertyListSerialization.propertyList(from: infoPlist, format: nil)) as? [String: Any] else {
            return .failure(.unreadable)
        }
        let id = info["CFBundleIdentifier"] as? String
        guard id == bundleID else { return .failure(.bundleID(id)) }
        let text = info["CFBundleShortVersionString"] as? String
        guard let version = text.flatMap(ReleaseVersion.init(bundleVersion:)), version == expected else { return .failure(.version(text)) }
        guard version > current else { return .failure(.notNewer(version)) }
        return .success(())
    }
}
