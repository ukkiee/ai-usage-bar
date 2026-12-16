import CryptoKit
import Darwin
import Foundation
import UsageCore

extension UpdatePorts {
    /// The real machine. Only the app builds this.
    public static func live() -> UpdatePorts {
        UpdatePorts(feed: GitHubReleaseFeed(), downloader: GitHubUpdateDownloader(), files: LocalUpdateFiles(),
                    crypto: CryptoKitReleaseCrypto(), launcher: SpawnDetachedLauncher())
    }
}

/// A session that keeps nothing: no cookies, credentials, cache or disk.
/// Proxies follow the system settings.
private func keepNothingSession(requestTimeout: TimeInterval, resourceTimeout: TimeInterval, delegate: any URLSessionTaskDelegate) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = requestTimeout
    configuration.timeoutIntervalForResource = resourceTimeout
    return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
}

/// The release check's request through a session that keeps nothing.
public struct GitHubReleaseFeed: ReleaseFeed {
    public init() {}

    public func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> {
        let seconds = Double(request.timeout.components.seconds)
        let session = keepNothingSession(requestTimeout: seconds, resourceTimeout: seconds, delegate: RedirectGuard(allows: UpdateCheck.followsRedirect))
        defer { session.invalidateAndCancel() }

        var sent = URLRequest(url: request.url)
        sent.httpMethod = "GET"
        sent.httpShouldHandleCookies = false
        for header in request.headers { sent.setValue(header.value, forHTTPHeaderField: header.name) }
        do {
            let (bytes, response) = try await session.bytes(for: sent)
            guard let http = response as? HTTPURLResponse else { return .failure(.transport("not an HTTP response")) }
            if http.expectedContentLength > Int64(request.byteLimit) { return .failure(.tooLarge) }
            var body = Data()
            for try await byte in bytes {
                guard body.count < request.byteLimit else { return .failure(.tooLarge) }
                body.append(byte)
            }
            var headers: [String: String] = [:]
            for case (let name as String, let value as String) in http.allHeaderFields { headers[name] = value }
            return .success(ReleaseReply(status: http.statusCode, body: body, headers: headers))
        } catch {
            return .failure(.transport(error.localizedDescription))
        }
    }
}

/// Declines a redirect the rule does not allow; URLSession then hands back the 3xx itself.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let allows: @Sendable (URL?) -> Bool

    init(allows: @escaping @Sendable (URL?) -> Bool) {
        self.allows = allows
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        allows(request.url) ? request : nil
    }
}

/// An update file through a session that keeps nothing, as the release check's.
public struct GitHubUpdateDownloader: UpdateDownloader {
    /// Silence on an open connection longer than this ends the download.
    static let idleTimeout: TimeInterval = 30
    private static let chunk = 64 * 1024

    public init() {}

    public func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure> {
        let session = keepNothingSession(requestTimeout: Self.idleTimeout, resourceTimeout: Double(file.role.timeout.components.seconds),
                                         delegate: RedirectGuard(allows: UpdatePackage.followsRedirect))
        defer { session.invalidateAndCancel() }

        var sent = URLRequest(url: file.url)
        sent.httpMethod = "GET"
        sent.httpShouldHandleCookies = false
        let limit = file.role.byteLimit
        do {
            let (bytes, response) = try await session.bytes(for: sent)
            guard let http = response as? HTTPURLResponse else { return .failure(.transport("not an HTTP response")) }
            guard http.statusCode == 200 else { return .failure(.status(http.statusCode)) }
            if http.expectedContentLength > Int64(limit) { return .failure(.tooLarge) }
            // O_EXCL: the destination is a new name in a folder this app just made.
            let descriptor = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { return .failure(.file("\(destination): \(String(cString: strerror(errno)))")) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var buffer = Data()
            buffer.reserveCapacity(Self.chunk)
            var total = 0
            for try await byte in bytes {
                total += 1
                guard total <= limit else { return .failure(.tooLarge) }
                buffer.append(byte)
                if buffer.count >= Self.chunk {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try handle.write(contentsOf: buffer)
            try handle.close()
            return .success(())
        } catch let error as URLError {
            return .failure(.transport(error.localizedDescription))
        } catch {
            return .failure(.file(error.localizedDescription))
        }
    }
}

public struct LocalUpdateFiles: UpdateFiles {
    public init() {}

    public var temporaryDirectory: String { NSTemporaryDirectory() }

    public func makeUniqueFolder(in parent: String, prefix: String) throws(UpdateFilesFailure) -> String {
        var template = Array(((parent as NSString).appendingPathComponent(prefix + "XXXXXX")).utf8CString)
        // mkdtemp makes the folder 0700. The pointer it returns points into
        // template's buffer, which is only valid inside the closure, so the
        // path is read there.
        let made: String? = template.withUnsafeMutableBufferPointer { buffer in
            guard let path = mkdtemp(buffer.baseAddress!) else { return nil }
            return String(cString: path)
        }
        guard let made else { throw UpdateFilesFailure(path: parent, reason: String(cString: strerror(errno))) }
        return made
    }

    public func makeFolder(_ path: String) throws(UpdateFilesFailure) {
        guard mkdir(path, 0o700) == 0 else { throw UpdateFilesFailure(path: path, reason: String(cString: strerror(errno))) }
    }

    public func read(_ path: String, limit: Int) throws(UpdateFilesFailure) -> Data {
        var info = stat()
        guard stat(path, &info) == 0 else { throw UpdateFilesFailure(path: path, reason: String(cString: strerror(errno))) }
        guard Int(info.st_size) <= limit else { throw UpdateFilesFailure(path: path, reason: "larger than \(limit) bytes") }
        do { return try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) } catch {
            throw UpdateFilesFailure(path: path, reason: error.localizedDescription)
        }
    }

    public func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    public func isWritable(_ path: String) -> Bool { access(path, W_OK) == 0 }

    public func remove(_ path: String) { try? FileManager.default.removeItem(atPath: path) }
}

public struct CryptoKitReleaseCrypto: ReleaseCrypto {
    public init() {}

    public func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    public func isValidSignature(_ signature: Data, of data: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}

/// posix_spawn in a new session (so the app's end does not take the child
/// along), with no inherited descriptors but /dev/null for 0, 1 and 2. An
/// inherited `instance.lock` would keep its flock after the app quits, and the
/// relaunched copy would take itself for a second one and end.
public struct SpawnDetachedLauncher: DetachedLauncher {
    public init() {}

    public func launch(_ executable: String, _ arguments: [String]) -> Result<Int32, DetachedLaunchFailure> {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return .failure(DetachedLaunchFailure(reason: "posix_spawnattr_init")) }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            return .failure(DetachedLaunchFailure(reason: "posix_spawnattr_setflags"))
        }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return .failure(DetachedLaunchFailure(reason: "posix_spawn_file_actions_init")) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (descriptor, mode) in [(Int32(0), O_RDONLY), (1, O_WRONLY), (2, O_WRONLY)] {
            guard posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", mode, 0) == 0 else {
                return .failure(DetachedLaunchFailure(reason: "posix_spawn_file_actions_addopen"))
            }
        }
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { for pointer in argv { free(pointer) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, environ)
        guard result == 0 else { return .failure(DetachedLaunchFailure(reason: "\(executable): \(String(cString: strerror(result)))")) }
        return .success(pid)
    }
}
