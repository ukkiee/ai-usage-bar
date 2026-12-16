import Foundation

/// A version as dotted numbers: "3", "3.1", "3.1.3". Missing parts count as
/// zero, so 3.1 and 3.1.0 are the same version and 3.10 comes after 3.9.
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public static let maxParts = 3
    /// Longer parts would not fit an Int on every platform.
    private static let maxDigits = 9

    public let numbers: [Int]

    /// A release tag: the dotted numbers, optionally after a lowercase "v".
    /// Anything else (a suffix such as "-beta", a fourth part) is nil.
    public init?(tag: String) {
        self.init(numbers: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag)
    }

    /// CFBundleShortVersionString: the dotted numbers alone.
    public init?(bundleVersion: String) {
        self.init(numbers: bundleVersion)
    }

    private init?(numbers text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...Self.maxParts).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            // ASCII digits only: Int("+3") and other scripts' digits would pass otherwise.
            guard (1...Self.maxDigits).contains(part.utf8.count), part.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        self.numbers = numbers
    }

    public var description: String { numbers.map(String.init).joined(separator: ".") }

    private func padded(to count: Int) -> [Int] { numbers + Array(repeating: 0, count: count - numbers.count) }

    public static func == (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        let count = max(a.numbers.count, b.numbers.count)
        return a.padded(to: count) == b.padded(to: count)
    }

    public func hash(into hasher: inout Hasher) {
        var trimmed = numbers
        while trimmed.last == 0, trimmed.count > 1 { trimmed.removeLast() }
        hasher.combine(trimmed)
    }

    public static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        let count = max(a.numbers.count, b.numbers.count)
        return a.padded(to: count).lexicographicallyPrecedes(b.padded(to: count))
    }
}
