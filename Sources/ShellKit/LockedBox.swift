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
// ## Why `NSLock` and not `Mutex`
//
// `Synchronization.Mutex` requires macOS 15. `Package.swift` declares
// `platforms: [.macOS(.v14)]`, and ShellKit also builds for Linux and Windows.
// Raising a platform floor to get a nicer lock is not a trade this package can
// make silently, so the portable primitive stays and the contract is written
// down. If the floor moves to macOS 15, this type is the single edit that
// follows: swap `NSLock` for `Mutex<Value>` and delete the conformance.
//
// `OSAllocatedUnfairLock` was considered and rejected for the same reason in
// reverse: it is macOS 13+, but Apple-only, and this package compiles on three
// platforms.
//
// ## Why `@unchecked` is sound HERE
//
// Not "it is safe" — *why* it is safe:
//   * `value` is `private` and reachable through no other path than the three
//     methods below;
//   * every one of those takes `lock` for the whole access, so there is no
//     read-modify-write that another thread can interleave with;
//   * `lock` is a `let`, so the lock a caller takes is always the same lock;
//   * `Value` is the caller's to make `Sendable`; the box adds no sharing of
//     its own.
//
// That is the complete argument. A future edit that adds a fourth method
// touching `value` outside `lock` breaks it, which is why there are only three.

/// One mutable value behind one lock, for state that a synchronous callback
/// must touch and therefore cannot hand to an actor.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    /// The current value. A snapshot — by the time the caller reads it another
    /// thread may have moved on, which is why a decision that depends on the
    /// value uses ``withLock(_:)`` instead.
    var current: Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }

    /// Read-modify-write under one acquisition — the shape a compare-and-set
    /// needs, and the reason `current` + `set` is not enough.
    ///
    /// `body` runs with the lock HELD, so it must not block or re-enter the
    /// box. Resuming a continuation inside it is fine and deliberate: a resume
    /// does not block, and doing it under the lock is what makes
    /// "resume exactly once" atomic with the flag that records it.
    @discardableResult
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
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
    func claimOnce(_ body: () -> Void) -> Bool {
        withLock { claimed in
            guard !claimed else { return false }
            claimed = true
            body()
            return true
        }
    }
}
