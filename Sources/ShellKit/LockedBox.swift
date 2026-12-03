import Foundation

// MARK: - LockedBox
//
// Review threads on #22 (Fr0zenSide, 2026-11-30), asked three times in the
// same words: *"is it normal we don't use actor here for swift concurrency, I
// see `@unchecked Sendable` and `NSLock()`"*.
//
// The rule he is invoking is his own, and it is precise: the smell is
// `@unchecked Sendable` **AND a lock in the same type** — a type that opts out
// of the compiler's checking and then hand-rolls the discipline the compiler
// would have given it. It is not a zero-line ban on `@unchecked`.
//
// ShellKit had FOUR copies of that pattern. Three of them were doing the same
// trivial thing — hold one value, read it, mutate it, compare-and-set it — and
// each wrote its own lock, its own `@unchecked` and its own (absent)
// justification:
//
//   * `ResumeGuard`   (TimedShellExecutor) — one Bool, resume-once CAS
//   * `TimeoutFlag`   (TimedShellExecutor) — one Bool, and NO LOCK AT ALL
//   * `BoundedSink`   (InteractiveProcess) — bytes + a capacity
//   * `InteractiveProcess` itself — `tornDown` and `launched`
//
// So this is the ONE place ShellKit holds mutable state behind a lock, and the
// reason lives in the type instead of in four copies of the pattern.
//
// ## Why a lock here and not an actor
//
// Every one of those four is mutated from a **synchronous, non-async callback
// that cannot await**:
//
//   * `Process.terminationHandler` — invoked by Foundation on its own kqueue
//     thread;
//   * `PipePump`'s `onChunk` / `onEnd` — invoked on the pump's dedicated reader
//     thread (or a `readabilityHandler`), one chunk at a time.
//
// Reaching an actor from there means `Task { await … }` per callback, and that
// is not a neutral change: tasks enqueued from one thread have **no ordering
// guarantee** on the actor, so a byte accumulator fed that way can interleave
// chunks and corrupt the output it exists to collect. For a resume-once latch
// it is worse — two tasks can both observe `!resumed` before either runs, which
// is the exact double-resume the latch exists to prevent.
//
// That is the escape the operator named: *"or Mutex from Synchronization where
// the pump's non-async callback genuinely blocks an actor"*. Which brings us to:
//
// ## What the lock is made of (spec 610d808a W4, 2026-12-03)
//
// The first version of this box was an `NSLock` plus `@unchecked Sendable`,
// because `Synchronization.Mutex` needs macOS 15 and this package declares 14.
// That reasoning missed a primitive: `os.OSAllocatedUnfairLock` is macOS 13+,
// BELOW the floor, and is `Sendable` in the SDK. Spec 610d808a measured it from
// the SDK interface files and made the pair — the unfair lock on Apple, `Mutex`
// everywhere else — the fleet's one lock, as CoreKit's `LockedState`.
//
// ShellKit cannot import that type: its library target does not depend on
// CoreKit, and BR-LS-04 forbids adding the dependency for a lock box. So this
// box is rebuilt on the SAME two primitives, through `Platform/PlatformLock.swift`
// (the one subtree where a platform condition may appear), and the result is
// the point of the change:
//
//   * `LockedBox` is `Sendable` with NO `@unchecked`. The compiler checks the
//     claim instead of this comment arguing for it — the soundness argument
//     that used to live here ("`value` is private, every method takes the
//     lock…") is now a property of the construction, not of the discipline.
//   * `Value` must be `Sendable`, and every closure that runs under the lock
//     is `@Sendable`. Both were unchecked before; both are checked now.
//
// No floor moved (BR-LS-03). Linux (glibc and musl) and Windows take `Mutex`.

/// One mutable value behind one lock, for state that a synchronous callback
/// must touch and therefore cannot hand to an actor.
final class LockedBox<Value: Sendable>: Sendable {
    private let lock: PlatformLock<Value>

    init(_ value: Value) {
        lock = makePlatformLock(value)
    }

    /// The current value. A snapshot — by the time the caller reads it another
    /// thread may have moved on, which is why a decision that depends on the
    /// value uses ``withLock(_:)`` instead.
    var current: Value {
        lock.withLock { $0 }
    }

    func set(_ newValue: Value) {
        lock.withLock { $0 = newValue }
    }

    /// Read-modify-write under one acquisition — the shape a compare-and-set
    /// needs, and the reason `current` + `set` is not enough.
    ///
    /// `body` runs with the lock HELD, so it must not block or re-enter the
    /// box — on Apple platforms this is an unfair spinlock. Resuming a
    /// continuation inside it is fine and deliberate: a resume does not block,
    /// and doing it under the lock is what makes "resume exactly once" atomic
    /// with the flag that records it.
    @discardableResult
    func withLock<Result: Sendable>(_ body: @Sendable (inout Value) -> Result) -> Result {
        lock.withLock { body(&$0) }
    }
}

// MARK: - One-shot latch

extension LockedBox where Value == Bool {
    /// Run `body` the FIRST time only, under the lock, and report whether this
    /// call was the one that won.
    ///
    /// This is the shape `ResumeGuard.tryResume` had: `Process`'s
    /// `terminationHandler` can fire in the same narrow window in which
    /// `proc.run()` throws synchronously, and on Linux a polling task races
    /// both. Exactly one of the three may resume the continuation; the other
    /// two must do nothing. Keeping `body` inside the acquisition is what makes
    /// the resume atomic with the flag that records it.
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
