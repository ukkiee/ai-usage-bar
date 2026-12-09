import Testing

/// For a test that keeps a thread of Swift's cooperative pool for long: its
/// fakes block one (a held `Gate`, a semaphore waited on, a wait that sleeps),
/// or it computes for seconds. The pool has one thread per core, so on a small
/// machine (3 cores on the CI runner) a few of these tests at once take every
/// thread: a held one never gets back to the step that lets its own hold go,
/// and tests that only needed a thread wait out their limits and fail. Tests
/// with this trait run one at a time; waiting for the turn suspends, so it
/// holds no thread. A test's `.timeLimit` counts that wait too: keep these
/// tests short, as each one ahead in line adds to the time of the next.
struct HoldsAThread: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    /// Set inside a test that has the turn, so a trait given twice (on a test
    /// and its suite) does not wait for itself.
    @TaskLocal private static var hasTurn = false

    /// Each test case takes the turn, never a whole suite: a suite holding it
    /// would leave its own tests waiting for good.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        if Self.hasTurn { return try await function() }
        await Turn.shared.take()
        do {
            try await Self.$hasTurn.withValue(true) { try await function() }
        } catch {
            await Turn.shared.give()
            throw error
        }
        await Turn.shared.give()
    }

    /// Fails the running test when it is about to block a thread without the
    /// trait. Called where a fake blocks; a block reached outside the test's
    /// tasks (a detached task, another thread) is not seen.
    static func check(sourceLocation: SourceLocation = #_sourceLocation) {
        guard let test = Test.current, !test.traits.contains(where: { $0 is HoldsAThread }) else { return }
        Issue.record("\(test.name) blocks a thread without .holdsAThread", sourceLocation: sourceLocation)
    }

    private actor Turn {
        static let shared = Turn()
        private var taken = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func take() async {
            guard taken else {
                taken = true
                return
            }
            await withCheckedContinuation { waiting.append($0) }
        }

        /// Hands the turn to the longest waiter, or frees it.
        func give() {
            if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
        }
    }
}

extension Trait where Self == HoldsAThread {
    static var holdsAThread: Self { Self() }
}
