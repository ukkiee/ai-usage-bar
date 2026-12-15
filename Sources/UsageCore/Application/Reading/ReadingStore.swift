import Foundation

/// The last trusted Usage Reading of every Account, kept in the app state folder so
/// the menu bar has a value right after a restart: `readings.json`, an Account to a
/// line (`KeyedRecords`), `{ "<account id>": <UsageReading> }`.
///
/// Each Account's Reading is read on its own, so a broken or hand-edited one, down
/// to a syntax error in a single value or a value that is not an object, costs
/// that Account its stored Reading and no other. A stored Reset is checked against
/// the moment its Reading was captured, not against now: an outage long enough to
/// push it more than a day into the past is exactly what decay is for.
struct ReadingStore {
    let environment: Environment

    var path: String { environment.stateDirectory + "/readings.json" }

    /// Anything that is not a stored-readings file (another shape, broken bytes)
    /// reads as no readings rather than failing: the next refresh writes it anew.
    /// `{ "version": 1, "accounts": { ... } }` is read for its `accounts`, an Account
    /// to a line the same way; an Account id is a path and never one of those names.
    /// A file that is there but cannot be read also starts without readings, and
    /// `save` leaves it as it is.
    func load() -> [String: UsageReading] {
        do {
            return try stored(logging: true)
        } catch {
            environment.log.log("readings: could not read \(path) (\(error)), starting without one")
            return [:]
        }
    }

    /// The sound Readings in the file. Throws when it is there, or may be, but
    /// cannot be read.
    private func stored(logging: Bool) throws -> [String: UsageReading] {
        var entries = try KeyedRecords.read(path, files: environment.files)
        if let accounts = entries["accounts"] as? [String: Any] { entries = accounts }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let now = environment.clock.now()
        var readings: [String: UsageReading] = [:]
        for (id, value) in entries where id.hasPrefix("/") {
            // Only an object may be re-encoded: JSONSerialization raises an
            // Objective-C exception, which `try?` does not catch, on `null` or a number.
            if let object = value as? [String: Any],
               let data = try? JSONSerialization.data(withJSONObject: object),
               let reading = try? decoder.decode(UsageReading.self, from: data),
               ReadingRules.isSoundStored(reading, now: now) {
                readings[id] = reading
            } else if logging {
                environment.log.log("readings: the stored reading of \(id) is broken, that account starts without one")
            }
        }
        return readings
    }

    /// Writes `readings` over what the file holds now, keeping the Readings of
    /// Accounts `readings` lacks: the file may not have been readable when the
    /// app started, and those are the user's last values. A file that is there
    /// but cannot be read is not written over; the new Readings stay in the
    /// engine's memory and are joined to the file at the first save that reads it.
    func save(_ readings: [String: UsageReading]) {
        let onDisk: [String: UsageReading]
        do {
            onDisk = try stored(logging: false)
        } catch {
            environment.log.log("readings: could not read \(path) (\(error)); not writing over it, the new readings stay in memory")
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        do {
            var entries: [String: Any] = [:]
            for (id, reading) in onDisk.merging(readings, uniquingKeysWith: { _, new in new }) {
                entries[id] = try JSONSerialization.jsonObject(with: encoder.encode(reading))
            }
            try KeyedRecords.write(entries, to: path, files: environment.files)
        } catch {
            environment.log.log("readings: could not save \(path): \(error)")
        }
    }
}

/// A value that decodes as nil instead of failing the whole file around it, so
/// one broken entry of a keyed list is dropped alone.
struct DecodedIfValid<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}
