import Foundation

/// Runs work on a thread with a large stack, while the caller waits.
///
/// DuckDB walks through a statement by recursion and refuses one that is deeper than `max_expression_depth`, but only when the
/// stack lasts that long. The threads of Swift concurrency have 512 KB, and there the process ended first. The threads that
/// DuckDB starts itself have 512 KB too; nothing here changes those.
enum LargeStack {
    /// Only what is used takes memory, and it is given back when the work is done.
    static let size = 512 << 20

    static func run<Output>(stackSize: Int = size, _ work: () throws -> Output) throws -> Output {
        var result: Result<Output, Error>?
        onNewThread(stackSize) { result = Result { try work() } }
        return try result!.get()
    }

    private final class Job {
        let work: () -> Void
        init(_ work: @escaping () -> Void) { self.work = work }
    }

    private static func onNewThread(_ stackSize: Int, _ work: () -> Void) {
        withoutActuallyEscaping(work) { work in
            var attributes = pthread_attr_t()
            pthread_attr_init(&attributes)
            defer { pthread_attr_destroy(&attributes) }
            pthread_attr_setstacksize(&attributes, stackSize)
            pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0)

            var thread: pthread_t?
            withExtendedLifetime(Job(work)) { job in
                let error = pthread_create(&thread, &attributes, { job in
                    pthread_setname_np("DuckDB")
                    autoreleasepool { Unmanaged<Job>.fromOpaque(job).takeUnretainedValue().work() }
                    return nil
                }, Unmanaged.passUnretained(job).toOpaque())
                if error == 0, let thread {
                    pthread_join(thread, nil)
                } else {
                    // The system has no thread left. The stack at hand is enough for all but deep statements.
                    work()
                }
            }
        }
    }
}
