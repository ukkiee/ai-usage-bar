import Foundation

/// A program started on a pseudo-terminal, as a person would run it in a
/// terminal window. Claude Code draws its interface only on a terminal.
public struct TerminalRequest: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    /// The whole environment; nothing is inherited.
    public var environment: [String: String]
    public var currentDirectory: String
    public var rows: UInt16
    public var columns: UInt16

    public init(executable: String, arguments: [String], environment: [String: String], currentDirectory: String, rows: UInt16 = 40, columns: UInt16 = 120) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.rows = rows
        self.columns = columns
    }
}

public enum TerminalRead: Sendable, Equatable {
    case output(Data)
    /// Nothing arrived in the time waited.
    case quiet
    /// The program closed the terminal: it exited.
    case exited
}

public protocol TerminalSession: Sendable {
    /// Waits up to `seconds` for output.
    func read(waiting seconds: Double) async -> TerminalRead
    func write(_ data: Data) async
    /// Ends the program and everything it started: SIGTERM to its process group,
    /// SIGKILL after `grace` seconds, then reaps it. Output keeps being drained
    /// meanwhile, since a program blocked writing to a full terminal never exits.
    /// True only when the program was reaped and its group was seen empty;
    /// false when something of the group may still run.
    @discardableResult
    func stop(grace: Double) async -> Bool
    /// After a `stop` that returned false: whether nothing of the group is
    /// left now.
    func groupHasEnded() async -> Bool
}

extension TerminalSession {
    /// Not known, so taken as still running.
    public func groupHasEnded() async -> Bool { false }
}

public protocol TerminalLauncher: Sendable {
    func start(_ request: TerminalRequest) throws -> any TerminalSession
}

/// For environments that never start anything on a terminal.
public struct NoTerminals: TerminalLauncher {
    public init() {}
    public func start(_ request: TerminalRequest) throws -> any TerminalSession {
        throw ProcessError.couldNotStart("no terminal in this environment")
    }
}

/// A terminal session that can say how its program exited. Kept apart from
/// `TerminalSession`: only the CLI login needs the exit code.
public protocol TerminalExitStatus: Sendable {
    /// The exit code once the program has exited (within `seconds` after its
    /// terminal closed), or nil when it did not or a signal ended it.
    func exitStatus(within seconds: Double) async -> Int32?
}

/// A session whose program must not outlive the app: the live launcher ends
/// what is left of its process group when the app exits.
package protocol EndsWithApp: Sendable {
    func endWithApp()
}
