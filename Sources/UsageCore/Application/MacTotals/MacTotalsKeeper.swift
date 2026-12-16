import Foundation

/// What Mac Totals knows: whether iCloud Drive could be used, and each Other
/// Mac's Mac Ledger as last read in this run. nil in the snapshot while the
/// user has Mac Totals off.
public struct MacTotalsState: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// On, and no pass has ended yet.
        case checking
        case ready
        /// iCloud Drive is off on this Mac: its folder is not there.
        case iCloudDriveOff
        /// macOS refused access to iCloud Drive.
        case accessDenied
        /// The hardware UUID could not be read, so this Mac has no Mac Ledger id.
        case noMacID
        case failed(String)
    }

    public var status: Status
    /// By name, then id; those never read in this run last.
    public var others: [OtherMac]
    /// This Mac's own Mac Ledger could not be written in the last pass.
    public var writeFailed: Bool
    /// This Mac as its Mac Ledger names it; set by a pass that reached the folder.
    public var thisMac: MacTotalsMac?

    public init(status: Status, others: [OtherMac] = [], writeFailed: Bool = false, thisMac: MacTotalsMac? = nil) {
        self.status = status
        self.others = others
        self.writeFailed = writeFailed
        self.thisMac = thisMac
    }
}

/// A Mac whose Mac Ledger this Mac reads.
public struct OtherMac: Equatable, Sendable, Identifiable {
    public enum Problem: Equatable, Sendable {
        /// iCloud keeps the file in the cloud only; a download was asked for.
        case notDownloaded
        case unreadable
        /// Written by a newer version of the app.
        case newerFormat
    }

    public var id: String
    /// The last good read in this run; nil before one.
    public var ledger: MacLedger?
    /// Why the latest read did not give `ledger`.
    public var problem: Problem?
    /// When this run first found its file kept in the cloud only, for as long
    /// as it stays so; nil once read. With `.notDownloaded` and nil (a state
    /// drawn by hand), the wait counts as just begun.
    public var notDownloadedSince: Date?

    public init(id: String, ledger: MacLedger? = nil, problem: Problem? = nil, notDownloadedSince: Date? = nil) {
        self.id = id
        self.ledger = ledger
        self.problem = problem
        self.notDownloadedSince = notDownloadedSince
    }
}

/// What a pass writes: this Mac's Accounts and their tokens. Without a ledger
/// (the first read of the logs still running) nothing is written.
struct MacTotalsInput: Sendable {
    var ledger: TokenLedger?
    var accounts: [AccountSnapshot]
}

/// Writes this Mac's Mac Ledger and reads every Other Mac's (ADR 0005). One
/// pass at a time, on a queue of its own: a file call can wait on macOS's
/// permission prompt or on iCloud, and must hold up neither the engine nor a
/// cooperative thread. Its state is touched only on that queue.
final class MacTotalsKeeper: @unchecked Sendable {
    static let folderName = "AI Usage Bar"
    /// This Mac's file is written again this often when nothing in it changed,
    /// so an Other Mac can tell it is still running.
    static let heartbeat: TimeInterval = 60 * 60
    /// A Mac Ledger last written longer ago holds no day any period counts.
    static let longestAge: TimeInterval = Double(TokenLedger.keptDays) * 24 * 60 * 60
    static let largestFile = 4 * 1024 * 1024
    /// While an Other Mac's file is on its way, the next pass comes this many
    /// seconds later rather than at the next round: iCloud often brings it in
    /// a minute or two, and a round can be 5 minutes off.
    static let syncRecheck: TimeInterval = 10

    private let queue = DispatchQueue(label: "io.github.ukkiee.ai-usage-bar.mac-totals")
    private var lastWritten: MacLedger?
    private var others: [String: OtherMac] = [:]

    static func folder(_ drive: any CloudDrive) -> String { drive.root + "/" + folderName }

    func pass(_ input: MacTotalsInput, environment: Environment) async -> MacTotalsState {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: self.runPass(input, environment: environment)) }
        }
    }

    /// Deletes this Mac's own Mac Ledger, so the Other Macs drop it at their
    /// next read, and forgets what was read.
    func turnOff(environment: Environment) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.lastWritten = nil
                self.others = [:]
                if let mac = MacTotalsMac.this(environment) {
                    let drive = environment.cloudDrive
                    do {
                        try drive.removeFile(atPath: Self.folder(drive) + "/" + mac.id + ".json")
                    } catch {
                        environment.log.log("mac totals: could not delete this Mac's file: \(error)")
                    }
                }
                done.resume()
            }
        }
    }

    private func runPass(_ input: MacTotalsInput, environment: Environment) -> MacTotalsState {
        let drive = environment.cloudDrive
        guard let mac = MacTotalsMac.this(environment) else { return MacTotalsState(status: .noMacID) }
        let now = environment.clock.now()
        do throws(CloudDriveError) {
            guard let root = try drive.item(atPath: drive.root), root.isFolder else { return MacTotalsState(status: .iCloudDriveOff) }
            let folder = Self.folder(drive)
            try drive.createFolder(atPath: folder)
            let writeFailed = try write(input, mac: mac, now: now, folder: folder, environment: environment)
            try readOthers(in: folder, except: mac.id, now: now, environment: environment)
            // Macs never read in this run have no name yet and go last.
            let sorted = others.values.sorted { ($0.ledger == nil ? 1 : 0, $0.ledger?.macName ?? "", $0.id) < ($1.ledger == nil ? 1 : 0, $1.ledger?.macName ?? "", $1.id) }
            return MacTotalsState(status: .ready, others: sorted, writeFailed: writeFailed, thisMac: mac)
        } catch .denied {
            return MacTotalsState(status: .accessDenied)
        } catch .absent {
            return MacTotalsState(status: .iCloudDriveOff)
        } catch {
            environment.log.log("mac totals: iCloud Drive failed: \(error)")
            return MacTotalsState(status: .failed(String(describing: error)))
        }
    }

    /// Whether the write failed; a denial is thrown, since nothing else will work either.
    private func write(_ input: MacTotalsInput, mac: MacTotalsMac, now: Date, folder: String, environment: Environment) throws(CloudDriveError) -> Bool {
        guard let ledger = input.ledger else { return false }
        let mine = MacLedger(mac: mac, writtenAt: now, timeZone: environment.timeZone, ledger: ledger, accounts: input.accounts)
        if let last = lastWritten, last.sameContents(as: mine),
           now >= last.writtenAt, now.timeIntervalSince(last.writtenAt) < Self.heartbeat {
            return false
        }
        do {
            let data = try MacLedgerCoding.encode(mine)
            try environment.cloudDrive.writeAtomically(data, toPath: folder + "/" + mac.id + ".json")
            lastWritten = mine
            return false
        } catch CloudDriveError.denied {
            throw .denied
        } catch {
            environment.log.log("mac totals: could not write this Mac's file: \(error)")
            return true
        }
    }

    /// Reads every Other Mac's file. One that cannot be read keeps the values of
    /// its last good read in this run; one gone from the folder is dropped.
    private func readOthers(in folder: String, except own: String, now: Date, environment: Environment) throws(CloudDriveError) {
        let drive = environment.cloudDrive
        var seen: [String: OtherMac] = [:]
        for name in try drive.fileNames(inFolder: folder) where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            // Anything else in the folder, an iCloud conflict copy ("<id> 2.json") included, is not a Mac Ledger.
            guard MacLedgerCoding.isMacID(id), id != own else { continue }
            let path = folder + "/" + name
            var other = others[id] ?? OtherMac(id: id)
            guard let item = try drive.item(atPath: path), !item.isFolder else { continue }
            if item.isDataless {
                guard now.timeIntervalSince(item.modifiedAt) <= Self.longestAge else { continue }
                requestDownload(path, drive: drive, environment: environment)
                other.problem = .notDownloaded
                other.notDownloadedSince = other.notDownloadedSince ?? now
            } else {
                do {
                    let data = try drive.contents(atPath: path, maxBytes: Self.largestFile)
                    other.notDownloadedSince = nil
                    switch MacLedgerCoding.decode(data) {
                    case .ledger(let ledger):
                        // A file whose name is not its own id is not that Mac's.
                        guard ledger.macID == id else { continue }
                        other.ledger = ledger
                        other.problem = nil
                    case .newerFormat:
                        other.problem = .newerFormat
                    case .unreadable(let reason):
                        environment.log.log("mac totals: \(name) is not a Mac Ledger this app can read (\(reason))")
                        other.problem = .unreadable
                    }
                } catch .notDownloaded {
                    requestDownload(path, drive: drive, environment: environment)
                    other.problem = .notDownloaded
                    other.notDownloadedSince = other.notDownloadedSince ?? now
                } catch .denied {
                    throw .denied
                } catch .absent {
                    continue
                } catch {
                    environment.log.log("mac totals: could not read \(name): \(error)")
                    other.problem = .unreadable
                }
            }
            if let ledger = other.ledger, now.timeIntervalSince(ledger.writtenAt) > Self.longestAge { continue }
            seen[id] = other
        }
        others = seen
    }

    /// A refused request is only logged: the file is asked for again at the next pass.
    private func requestDownload(_ path: String, drive: any CloudDrive, environment: Environment) {
        do {
            try drive.requestDownload(atPath: path)
        } catch {
            environment.log.log("mac totals: could not ask iCloud to download \((path as NSString).lastPathComponent): \(error)")
        }
    }
}
