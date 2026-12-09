import Foundation

// MARK: - AsyncSemaphore

public actor AsyncSemaphore {
    private let limit: Int
    private var count: Int
    private var waiters: [CheckedContinuation<Void, Never>]

    public init(limit: Int) {
        precondition(limit > 0, "AsyncSemaphore limit must be > 0")
        self.limit = limit
        self.count = limit
        self.waiters = []
    }

    /// Acquire a permit. Suspends if none are available.
    public func wait() async {
        // swiftlint:disable:next empty_count
        if count > 0 {
            count -= 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    /// Release a permit. Resumes the oldest waiter if any.
    public func signal() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            count += 1
        }
    }
}
