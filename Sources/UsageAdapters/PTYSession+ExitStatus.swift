import Darwin
import Foundation
import UsageCore

extension PTYSession: TerminalExitStatus {
    /// Reaps the program itself; `stop` afterwards still ends anything it left
    /// running in its process group and closes the terminal. Gives up with nil
    /// when the task is cancelled.
    public func exitStatus(within seconds: Double) async -> Int32? {
        let pid = processIdentifier
        let cancelled = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    // Uptime, so a wall clock set back during the wait does not stretch it.
                    let budget = UInt64(min(max(seconds, 0), 3600) * 1_000_000_000)
                    let deadline = DispatchTime.now().uptimeNanoseconds + budget
                    var status: Int32 = 0
                    while true {
                        let result = waitpid(pid, &status, WNOHANG)
                        if result == pid { break }
                        if result < 0 || cancelled.isSet || DispatchTime.now().uptimeNanoseconds >= deadline {
                            return continuation.resume(returning: nil)
                        }
                        usleep(20_000)
                    }
                    // WIFEXITED / WEXITSTATUS, which Swift does not import.
                    let exitedNormally = status & 0x7f == 0
                    continuation.resume(returning: exitedNormally ? (status >> 8) & 0xff : nil)
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
