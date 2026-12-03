import CoreKit

extension LockedState where State == Bool {
    /// Runs `body` under the lock the first time only; `true` when this call claimed it.
    @discardableResult
    func claimOnce(_ body: @Sendable () -> Void) -> Bool {
        withLock { claimed in
            guard !claimed else { return false }
            claimed = true
            body()
            return true
        }
    }
}
