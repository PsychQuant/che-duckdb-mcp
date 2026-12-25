import Foundation

/// Runs the jobs of an actor on a thread of its own with a large stack.
///
/// DuckDB walks through a statement by recursion and refuses one that is deeper than `max_expression_depth`, but only when the
/// stack lasts that long. The threads of Swift concurrency have 512 KB, and there the process ended first.
final class DatabaseThread: SerialExecutor {
    /// Only what is used takes memory.
    static let stackSize = 512 << 20

    /// Apart from the executor, so that the thread does not keep it alive.
    private final class Jobs: @unchecked Sendable {
        private let condition = NSCondition()
        private var waiting: [UnownedJob] = []
        private var isClosed = false

        func add(_ job: UnownedJob) {
            condition.withLock { waiting.append(job) }
            condition.signal()
        }

        func close() {
            condition.withLock { isClosed = true }
            condition.signal()
        }

        /// The next job; nil when there will be none.
        func next() -> UnownedJob? {
            condition.withLock {
                while waiting.isEmpty && !isClosed { condition.wait() }
                return waiting.isEmpty ? nil : waiting.removeFirst()
            }
        }
    }

    private let jobs = Jobs()

    init() {
        let jobs = jobs
        // The jobs name the executor only to say where they run.
        let executor = UnownedSerialExecutor(ordinary: self)
        let thread = Thread { while let job = jobs.next() { autoreleasepool { job.runSynchronously(on: executor) } } }
        thread.name = "DuckDB"
        thread.stackSize = Self.stackSize
        thread.start()
    }

    deinit { jobs.close() }

    func enqueue(_ job: UnownedJob) { jobs.add(job) }
}
