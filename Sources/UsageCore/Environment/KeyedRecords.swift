import Foundation

/// A small JSON object the app keeps in its state folder, keyed by home, Account
/// or fingerprint, written an entry to a line:
///
///     {
///     "<key>":{...},
///     "<key>":{...}
///     }
///
/// A file that is not JSON as a whole (a hand edit, a write cut short) is read a
/// line at a time, so a broken entry costs its own line and no other. Lines a
/// hand edit joined are lost together. Files written before this format (one
/// pretty-printed object, an entry over many lines) are read by their entries'
/// braces instead, so there too a broken entry costs only itself. Every entry's
/// value is an object: one that is not (`null`, a number) is dropped.
enum KeyedRecords {
    /// The entries; none when there is no file. Throws when the file is there,
    /// or may be (a folder on the way that may not be searched), but cannot be
    /// read: what it holds is unknown, and writing over it would drop every
    /// entry in it.
    static func read(_ path: String, files: any FileSystem) throws -> [String: Any] {
        let data: Data
        do {
            data = try files.contents(atPath: path)
        } catch {
            if files.presence(atPath: path) == .absent { return [:] }
            throw error
        }
        return parse(data)
    }

    static func parse(_ data: Data) -> [String: Any] {
        if let whole = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return whole.filter { $0.value is [String: Any] }
        }
        var entries = MultiLineRecovery.members(of: Array(data))
        // Split on the byte, not on Swift's newlines: "\r\n" is one Character, and
        // JSON leaves U+2028 unescaped inside strings.
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let entry = entry(String(decoding: line, as: UTF8.self)) else { continue }
            entries[entry.key] = entry.value
        }
        return entries
    }

    /// The one entry on a line: `"<key>":{...}` with the comma after it, or the
    /// file's opening or closing brace on the same line.
    private static func entry(_ line: String) -> (key: String, value: [String: Any])? {
        var text = Substring(line.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.hasSuffix(",") { text = text.dropLast() }
        var candidates = [text]
        if text.hasPrefix("{") { candidates.append(text.dropFirst()) }
        if text.hasSuffix("}") { candidates += candidates.map { $0.dropLast() } }
        for candidate in candidates where candidate.hasPrefix("\"") {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(("{" + candidate + "}").utf8))) as? [String: Any],
                  object.count == 1, let (key, value) = object.first, let fields = value as? [String: Any] else { continue }
            return (key, fields)
        }
        return nil
    }

    /// Replaces the file with `entries`, one to a line, creating the state folder.
    static func write(_ entries: [String: Any], to path: String, files: any FileSystem) throws {
        try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent)
        var lines: [String] = []
        for key in entries.keys.sorted() {
            let name = try JSONSerialization.data(withJSONObject: key, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            let value = try JSONSerialization.data(withJSONObject: entries[key]!, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
            lines.append(String(decoding: name, as: UTF8.self) + ":" + String(decoding: value, as: UTF8.self))
        }
        let text = lines.isEmpty ? "{}\n" : "{\n" + lines.joined(separator: ",\n") + "\n}\n"
        try files.writeAtomically(Data(text.utf8), toPath: path)
    }
}

/// Finds the entries of a broken JSON object by its braces: each top-level
/// `"<key>": { ... }` whose braces close is tried on its own. One that does
/// not parse is searched the same way for whole entries of its own, which is
/// how an older file's `"accounts": { ... }` keeps its sound Accounts around
/// a broken one. A stray quote or an unclosed brace still costs what follows it.
private enum MultiLineRecovery {
    static func members(of bytes: [UInt8]) -> [String: Any] {
        guard let open = bytes.firstIndex(of: UInt8(ascii: "{")) else { return [:] }
        return members(of: bytes, inside: open + 1, until: bytes.count)
    }

    /// The object members between `start` and `end`, at the first level only.
    private static func members(of bytes: [UInt8], inside start: Int, until end: Int) -> [String: Any] {
        var found: [String: Any] = [:]
        var index = start
        var pendingKey: (start: Int, end: Int)?
        var afterColon = false
        while index < end {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "\""):
                let close = stringEnd(bytes, from: index, until: end)
                pendingKey = afterColon ? nil : (index, close)
                afterColon = false
                index = close
            case UInt8(ascii: ":"):
                afterColon = pendingKey != nil
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                let close = closing(bytes, from: index, until: end)
                if byte == UInt8(ascii: "{"), afterColon, let key = pendingKey, close < end,
                   let name = (try? JSONSerialization.jsonObject(with: Data(bytes[key.start..<key.end]), options: .fragmentsAllowed)) as? String {
                    let text = Data(bytes[index...close])
                    if let object = (try? JSONSerialization.jsonObject(with: text)) as? [String: Any] {
                        found[name] = object
                    } else {
                        let inner = members(of: bytes, inside: index + 1, until: close)
                        if !inner.isEmpty { found[name] = inner }
                    }
                }
                pendingKey = nil
                afterColon = false
                index = close
            case UInt8(ascii: ","):
                pendingKey = nil
                afterColon = false
            default:
                break
            }
            index += 1
        }
        return found
    }

    /// The index just past the string starting at `start` (its closing quote + 1).
    private static func stringEnd(_ bytes: [UInt8], from start: Int, until end: Int) -> Int {
        var index = start + 1
        while index < end {
            if bytes[index] == UInt8(ascii: "\\") { index += 2; continue }
            if bytes[index] == UInt8(ascii: "\"") { return index + 1 }
            index += 1
        }
        return end
    }

    /// The index of the bracket closing the one at `start`, or `end` when none does.
    private static func closing(_ bytes: [UInt8], from start: Int, until end: Int) -> Int {
        var depth = 0
        var index = start
        while index < end {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                index = stringEnd(bytes, from: index, until: end)
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 { return index }
            default:
                break
            }
            index += 1
        }
        return end
    }
}
