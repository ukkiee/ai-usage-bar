import Foundation
import UsageCore
import IOKit.ps
import SystemConfiguration

/// The real iCloud Drive folder, reached with plain file calls: CloudKit and the
/// ubiquity APIs need a provisioning profile the ad-hoc signed app does not have.
public struct LocalCloudDrive: CloudDrive {
    public let root: String

    public init(homeDirectory: String) {
        root = homeDirectory + "/Library/Mobile Documents/com~apple~CloudDocs"
    }

    /// lstat only: it reads no data, so a file kept in the cloud is not downloaded.
    public func item(atPath path: String) throws(CloudDriveError) -> CloudItem? {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return nil }
            throw Self.error(code)
        }
        return CloudItem(
            isFolder: info.st_mode & S_IFMT == S_IFDIR,
            isDataless: info.st_flags & Self.datalessFlag != 0,
            modifiedAt: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        )
    }

    public func fileNames(inFolder path: String) throws(CloudDriveError) -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            throw Self.error(error)
        }
    }

    /// Reads with materializing dataless files turned off for this thread, so a
    /// file that slipped past the dataless check fails with EDEADLK at once
    /// instead of waiting for iCloud. The thread's own policy is put back after.
    public func contents(atPath path: String, maxBytes: Int) throws(CloudDriveError) -> Data {
        let old = getiopolicy_np(Self.materializeType, IOPOL_SCOPE_THREAD)
        _ = setiopolicy_np(Self.materializeType, IOPOL_SCOPE_THREAD, Self.materializeOff)
        defer { if old >= 0 { _ = setiopolicy_np(Self.materializeType, IOPOL_SCOPE_THREAD, old) } }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Self.error(errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Self.error(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .failed("not a file") }
        if info.st_flags & Self.datalessFlag != 0 { throw .notDownloaded }
        guard info.st_size <= maxBytes else { throw .tooLarge }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw Self.error(errno)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
            if data.count > maxBytes { throw .tooLarge }
        }
        return data
    }

    public func writeAtomically(_ data: Data, toPath path: String) throws(CloudDriveError) {
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw Self.error(error)
        }
    }

    public func removeFile(atPath path: String) throws(CloudDriveError) {
        guard unlink(path) == 0 || errno == ENOENT else { throw Self.error(errno) }
    }

    public func createFolder(atPath path: String) throws(CloudDriveError) {
        guard mkdir(path, 0o755) == 0 || errno == EEXIST else { throw Self.error(errno) }
    }

    /// Not measured for an ad-hoc signed app: the call may be refused outside
    /// an app's own ubiquity container.
    public func requestDownload(atPath path: String) throws(CloudDriveError) {
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: path))
        } catch {
            throw Self.error(error)
        }
    }

    static let datalessFlag = UInt32(SF_DATALESS)
    static let materializeType = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
    static let materializeOff = IOPOL_MATERIALIZE_DATALESS_FILES_OFF

    static func error(_ code: Int32) -> CloudDriveError {
        switch code {
        case ENOENT, ENOTDIR: .absent
        case EPERM, EACCES: .denied
        case EDEADLK: .notDownloaded
        default: .failed(String(cString: strerror(code)))
        }
    }

    static func error(_ error: any Error) -> CloudDriveError {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain { return Self.error(Int32(nsError.code)) }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            return Self.error(Int32(underlying.code))
        }
        switch nsError.code {
        case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return .absent
        case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .denied
        default: return .failed(nsError.localizedDescription)
        }
    }
}

public struct LocalMac: ThisMac {
    public init() {}

    public func hardwareUUID() -> String? {
        var bytes = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&bytes, &wait) == 0, bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    public func computerName() -> String? {
        guard let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty else { return nil }
        return name
    }

    /// A Mac with an internal battery is a laptop. The model id cannot tell:
    /// recent ones read "Mac17,8", not "MacBookPro…".
    public func kind() -> MacKind? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let hasBattery = sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
        return hasBattery ? .laptop : .desktop
    }

    public func appVersion() -> String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }
}
