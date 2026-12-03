//
//  PlatformLock.swift
//  ShellKit
//
//  Spec 610d808a W4. The platform primitive under ``LockedBox`` — the ONE place
//  in ShellKit that knows what a lock is made of. It lives in `Platform/`
//  because that is the one subtree where a platform condition may appear
//  (spec c8fa126c BR-L-04, enforced by `ShellKitPortabilityRatchetTests`), and
//  `canImport(os)` is exactly the Apple-capability condition that ratchet
//  confines here.
//
//  This mirrors CoreKit's `Platform/PlatformLock.swift` line for line, and the
//  duplication is deliberate rather than drift: spec 610d808a BR-LS-04 forbids
//  ShellKit's LIBRARY target from depending on CoreKit for a lock box, so it
//  cannot import CoreKit's `LockedState`. Both packages therefore take the same
//  two SDK primitives and wrap them the same way.
//
//  WHY NOT `Synchronization.Mutex` EVERYWHERE, from the SDK interface files:
//
//      Synchronization.Mutex       macOS 15.0, iOS 18.0
//      os.OSAllocatedUnfairLock    macOS 13.0, iOS 16.0
//
//  `Package.swift` declares macOS 14, and spec 610d808a BR-LS-03 forbids moving
//  it. The unfair lock is BELOW the floor; `Mutex` is above it. Linux (glibc and
//  musl) and Windows take the `Mutex` arm, where Swift 6 ships it with no OS
//  gate at all.
//
//  The honest caveat: `OSAllocatedUnfairLock` is itself `@unchecked Sendable`
//  inside the SDK. The escape hatch does not vanish — it moves into one frozen,
//  Apple-audited struct, and ShellKit's own hand-rolled ones become checked.
//
//  WHY THE GATE NAMES EVERY LIBC rather than reading `canImport(os)` / `#else`
//  as CoreKit's does: `ShellKitPortabilityRatchetTests` rule 4 requires every
//  Platform/ shim to name Darwin, Glibc AND Musl, so that no arm is silently
//  empty on the Linux the fleet ships. A platform outside that list gets a
//  compile error naming this file, not a guess.
//
//  WHY `import os` IS ALLOWED HERE AND NOWHERE ELSE: measured 2026-12-03,
//  `OSAllocatedUnfairLock` is NOT re-exported by Foundation (replacing the
//  import with `import Foundation` fails with "cannot find type
//  'OSAllocatedUnfairLock' in scope"), and it is the only primitive that gives a
//  checked `Sendable` lock at the macOS 14 floor. The portability ratchet's
//  Apple-framework rule exempts `os` inside Platform/ only.
//

#if canImport(Darwin)
    import os

    /// The platform's lock-guarded storage: Apple's `OSAllocatedUnfairLock`.
    typealias PlatformLock<State: Sendable> = OSAllocatedUnfairLock<State>

    /// Separate from the typealias because the two primitives spell their
    /// initialiser differently, and that spelling is what this file contains.
    func makePlatformLock<State: Sendable>(_ initialState: State) -> PlatformLock<State> {
        OSAllocatedUnfairLock(initialState: initialState)
    }
#elseif canImport(Glibc) || canImport(Musl) || os(Windows)
    import Synchronization

    /// The platform's lock-guarded storage: Swift 6's `Mutex`.
    typealias PlatformLock<State: Sendable> = Mutex<State>

    func makePlatformLock<State: Sendable>(_ initialState: State) -> PlatformLock<State> {
        Mutex(initialState)
    }
#else
    #error("ShellKit has no lock primitive for this platform: add an arm to Platform/PlatformLock.swift")
#endif
