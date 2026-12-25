import Foundation

/// Runs work on a thread with a large stack, while the caller waits.
///
/// DuckDB walks through a statement by recursion and refuses one that is deeper than `max_expression_depth`, but only when the
/// stack lasts that long. The threads of Swift concurrency have 512 KB, and there the process ended first.
enum LargeStack {
    /// Only what is used takes memory, and it is given back when the work is done.
    static let size = 512 << 20

    private final class Job<Output>: @unchecked Sendable {
        private var work: (() throws -> Output)?
        private(set) var result: Result<Output, Error>?

        init(_ work: @escaping () throws -> Output) { self.work = work }

        /// Lets go of the work at its end, before the caller goes on.
        func run() {
            result = work.map { work in Result { try work() } }
            work = nil
        }
    }

    static func run<Output>(_ work: () throws -> Output) throws -> Output {
        try withoutActuallyEscaping(work) { work in
            let job = Job(work)
            let isDone = DispatchSemaphore(value: 0)
            let thread = Thread {
                autoreleasepool { job.run() }
                isDone.signal()
            }
            thread.name = "DuckDB"
            thread.stackSize = size
            thread.qualityOfService = .userInitiated
            thread.start()
            isDone.wait()
            return try job.result!.get()
        }
    }
}
