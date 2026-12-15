import Foundation

/// Where the engine's price table comes from: the copy built into the app and
/// the address of fresh ones.
public struct PriceTableSource: Sendable {
    public static let liteLLM = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!

    /// The copy downloaded when the app was built, used until the first download of its own.
    public var bundled: Data?
    public var url: URL

    public init(bundled: Data?, url: URL = PriceTableSource.liteLLM) {
        self.bundled = bundled
        self.url = url
    }
}

/// Which price table is in use and how the latest download went.
public struct PriceTableStatus: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// No table at all: every model is unpriced.
        case none
        /// The copy built into the app.
        case bundled
        /// A copy this app downloaded, kept in the app state folder.
        case downloaded
    }

    public var origin: Origin
    /// When the table in use was downloaded; nil for the built-in copy.
    public var downloadedAt: Date?
    /// Why the latest download failed; nil once one succeeds.
    public var failure: PriceTableFailure?
    public var failedAt: Date?

    public init(origin: Origin = .none, downloadedAt: Date? = nil, failure: PriceTableFailure? = nil, failedAt: Date? = nil) {
        self.origin = origin
        self.downloadedAt = downloadedAt
        self.failure = failure
        self.failedAt = failedAt
    }
}

public enum PriceTableFailure: Equatable, Sendable {
    /// No answer: offline, refused or timed out.
    case unreachable
    case badStatus(Int)
    /// The answer is not a JSON object.
    case notJSON
    /// A JSON object with a price for none of the models in the ledger (with an
    /// empty ledger: for no model at all).
    case noModelInUse
}

/// Keeps the price table: the copy in the app state folder, else the built-in
/// one, replaced by a download once the copy is more than 24 hours old. A
/// download that fails or is no usable table leaves the copy as it was.
actor PriceTableKeeper {
    static let maxAge: TimeInterval = 24 * 60 * 60
    /// A failed download is not tried again on every five-minute refresh: a
    /// server answering garbage would otherwise cost 5 MB each time.
    static let retryAfterFailure: TimeInterval = 60 * 60
    /// The whole table is about 5 MB.
    static let timeout: Double = 30

    let source: PriceTableSource
    private(set) var table: PriceTable?
    private(set) var status = PriceTableStatus()
    private var loaded = false

    init(source: PriceTableSource) {
        self.source = source
    }

    /// Downloads when the copy is due. Only the engine's refresh calls this, and
    /// refreshes never overlap, so no two downloads run at once.
    func update(modelsInUse: Set<String>, environment: Environment) async -> (PriceTable?, PriceTableStatus) {
        let store = PriceTableStore(environment: environment)
        if !loaded {
            loaded = true
            load(store)
        }
        if isDue(at: environment.clock.now()) {
            await download(modelsInUse: modelsInUse, environment: environment, store: store)
        }
        return (table, status)
    }

    private func load(_ store: PriceTableStore) {
        if let kept = store.load() {
            table = kept.table
            status = PriceTableStatus(origin: .downloaded, downloadedAt: kept.downloadedAt)
        } else if let bundled = source.bundled.flatMap({ PriceTable(json: $0) }) {
            table = bundled
            status = PriceTableStatus(origin: .bundled)
        }
    }

    /// A moment later than now (the clock set back, or a stamp edited by hand)
    /// counts as long past: waiting for the clock to catch up to it could hold
    /// the table for any length of time.
    private func isDue(at now: Date) -> Bool {
        if let failedAt = status.failedAt {
            let since = now.timeIntervalSince(failedAt)
            if since >= 0, since < Self.retryAfterFailure { return false }
        }
        guard let downloadedAt = status.downloadedAt else { return true }
        let age = now.timeIntervalSince(downloadedAt)
        return age < 0 || age > Self.maxAge
    }

    private func download(modelsInUse: Set<String>, environment: Environment, store: PriceTableStore) async {
        let failure: PriceTableFailure
        do {
            let response = try await environment.http.send(HTTPRequest(url: source.url, timeout: Self.timeout))
            if response.status != 200 {
                failure = .badStatus(response.status)
            } else if let fresh = PriceTable(json: response.body) {
                let usable = modelsInUse.isEmpty ? !fresh.models.isEmpty : modelsInUse.contains { fresh.price(for: $0) != nil }
                if usable {
                    let now = environment.clock.now()
                    table = fresh
                    status = PriceTableStatus(origin: .downloaded, downloadedAt: now)
                    store.save(response.body, downloadedAt: now)
                    return
                }
                failure = .noModelInUse
            } else {
                failure = .notJSON
            }
        } catch {
            failure = .unreachable
        }
        environment.log.log("prices: download failed (\(failure)), keeping the table in use")
        status.failure = failure
        status.failedAt = environment.clock.now()
    }
}

/// The downloaded table as it arrived, and when, in the app state folder.
struct PriceTableStore {
    let environment: Environment

    var tablePath: String { environment.stateDirectory + "/prices.json" }
    var datePath: String { environment.stateDirectory + "/prices-downloaded.json" }

    private struct Stamp: Codable {
        var downloadedAt: Date
    }

    /// The kept copy, or nil when there is none or it is not a usable table.
    /// A copy whose date is missing reads as of unknown age, so it is replaced soon.
    func load() -> (table: PriceTable, downloadedAt: Date?)? {
        guard let data = try? environment.files.contents(atPath: tablePath),
              let table = PriceTable(json: data), !table.models.isEmpty else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let stamp = (try? environment.files.contents(atPath: datePath)).flatMap { try? decoder.decode(Stamp.self, from: $0) }
        return (table, stamp?.downloadedAt)
    }

    func save(_ data: Data, downloadedAt: Date) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        do {
            try environment.files.createDirectory(atPath: environment.stateDirectory)
            try environment.files.writeAtomically(data, toPath: tablePath)
            try environment.files.writeAtomically(encoder.encode(Stamp(downloadedAt: downloadedAt)), toPath: datePath)
        } catch {
            environment.log.log("prices: could not save \(tablePath): \(error)")
        }
    }
}
