import Foundation

/// How long the live process runner and Keychain reader may take. The adapters
/// run with these numbers and core waits are sized from them, so the two
/// cannot drift apart.
package enum ProcessStopBounds {
    /// Seconds a stopped process group gets to end before it is killed.
    package static let killGrace: Double = 2
    /// Seconds a killed group gets to be gone before the runner stops waiting.
    package static let killWait: Double = 1
    /// The longest a stop takes, so the longest a timed-out run takes past its limit.
    package static let longestStop = killGrace + killWait
}

package enum KeychainReadBounds {
    /// Seconds a read waits for `security`, which a prompt nobody answers can hold.
    package static let readTimeout: Double = 15
    /// The longest a read can take: its time limit, then the runner's stop.
    package static let longestRead = readTimeout + ProcessStopBounds.longestStop
}
