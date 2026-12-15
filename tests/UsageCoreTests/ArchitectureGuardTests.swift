import Foundation
import Testing

/// UsageCore reaches the machine only through the protocols in Ports/, and the
/// compiler cannot hold it to that: Foundation alone lets FileManager, Process
/// and the Darwin calls compile there. This reads UsageCore's sources and
/// fails on any such call outside `allowed`.
@Suite struct ArchitectureGuardTests {
    static let forbiddenImports = ["Darwin", "os", "IOKit", "SystemConfiguration", "Security"]

    /// Matched where the character before is not part of a name, so `fstat(`
    /// is not also counted as `stat(`, nor `files.rename(` as a call of its own.
    static let forbiddenCalls = [
        "FileManager.default", "URLSession", "Process()", "ProcessInfo.processInfo",
        "Bundle.main", "NSWorkspace", "SCDynamicStore", "Darwin.",
        "forkpty(", "flock(", "waitpid(", "kill(", "killpg(", "atexit(", "usleep(",
        "openat(", "stat(", "lstat(", "fstat(", "fstatat(", "fcntl(",
        "opendir(", "fdopendir(", "readdir(", "closedir(", "realpath(",
    ]

    struct Use: Hashable, CustomStringConvertible {
        /// Relative to Sources/UsageCore.
        var file: String
        var token: String
        var description: String { "\(file): \(token)" }
    }

    static let allowed: Set<Use> = []

    static var coreFolder: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/UsageCore")
            .standardized
    }

    static func uses(in line: String) -> [String] {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") { return [] }
        var found: [String] = []
        let words = code.split(separator: " ").map(String.init)
        if let at = words.firstIndex(of: "import"), at + 1 < words.count {
            let module = words[at + 1].split(separator: ".").first.map(String.init) ?? ""
            if forbiddenImports.contains(module) { found.append("import " + module) }
        }
        for token in forbiddenCalls {
            var rest = code[...]
            while let range = rest.range(of: token) {
                let before = range.lowerBound == code.startIndex ? nil : code[code.index(before: range.lowerBound)]
                if before.map({ !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") }) ?? true {
                    found.append(token)
                    break
                }
                rest = rest[range.upperBound...]
            }
        }
        return found
    }

    static func coreUses() throws -> (uses: Set<Use>, lines: [String], files: Int) {
        let folder = coreFolder
        let walker = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        var uses: Set<Use> = []
        var lines: [String] = []
        var files = 0
        for case let url as URL in walker where url.pathExtension == "swift" {
            files += 1
            let path = String(url.standardized.path.dropFirst(folder.path.count + 1))
            let text = try String(contentsOf: url, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                for token in Self.uses(in: String(line)) {
                    let use = Use(file: path, token: token)
                    uses.insert(use)
                    if !allowed.contains(use) { lines.append("\(path):\(number + 1): \(token)") }
                }
            }
        }
        return (uses, lines, files)
    }

    @Test func usageCoreCallsNoOSDirectly() throws {
        let found = try Self.coreUses()
        // A wrong folder would find nothing and pass.
        #expect(found.files > 50)
        #expect(found.lines.isEmpty, "OS calls in UsageCore, which belong in UsageAdapters:\n\(found.lines.joined(separator: "\n"))")
    }

    @Test func everyAllowedUseIsStillThere() throws {
        let gone = Self.allowed.subtracting(try Self.coreUses().uses)
        #expect(gone.isEmpty, "allowed but no longer used, so take them off the list: \(gone.sorted { $0.description < $1.description })")
    }

    @Test func theScanSeesCallsAndSkipsComments() {
        #expect(Self.uses(in: "    let fd = openat(parent, name, O_RDONLY)") == ["openat("])
        #expect(Self.uses(in: "guard fstat(fd, &info) == 0 else { return }") == ["fstat("])
        #expect(Self.uses(in: "import IOKit.ps") == ["import IOKit"])
        #expect(Self.uses(in: "@preconcurrency import Darwin") == ["import Darwin"])
        #expect(Self.uses(in: "    /// Uses lstat(2) on the path itself.").isEmpty)
        #expect(Self.uses(in: "    try files.rename(atPath: a, toPath: b)").isEmpty)
        #expect(Self.uses(in: "import Foundation").isEmpty)
    }
}
