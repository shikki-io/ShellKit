//
//  PosixSignalRelay.swift
//  ShellKit
//

import CoreKit
import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// One subscription to ``SignalRelay``: the signals it actually took, and the id that gives them back.
struct SignalSubscription: Sendable {
    let id: UInt64
    let signals: [Int32]
}

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)

    private struct RelayPipe: Sendable {
        let readEnd: Int32
        let writeEnd: Int32

        init() {
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else {
                readEnd = -1
                writeEnd = -1
                return
            }
            for end in ends {
                _ = fcntl(end, F_SETFD, FD_CLOEXEC)
                _ = fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK)
            }
            readEnd = ends[0]
            writeEnd = ends[1]
        }
    }

    private let relayPipe = RelayPipe()

    private let relayHandler: CSignalHandler = { number in
        let saved = errno
        var byte = UInt8(truncatingIfNeeded: number)
        _ = write(relayPipe.writeEnd, &byte, 1)
        errno = saved
    }

    /// Passes the signals this process receives to whoever subscribed, through one pipe that only this type writes.
    ///
    /// A plain handler owns each signal while anyone is subscribed, and the previous disposition returns when the
    /// last subscriber leaves. Nothing depends on libdispatch's own signal handler, which on Linux is never
    /// uninstalled and is not reinstalled once a restore has overwritten it.
    final class SignalRelay: Sendable {
        static let shared = SignalRelay()

        private struct Previous: Sendable {
            let handler: CSignalHandler?
        }

        private struct Subscriber: Sendable {
            let signals: Set<Int32>
            let deliver: @Sendable (Int32) -> Void
        }

        private struct State: Sendable {
            var nextID: UInt64 = 0
            var subscribers: [UInt64: Subscriber] = [:]
            var counts: [Int32: Int] = [:]
            var previous: [Int32: Previous] = [:]
        }

        private let state = LockedState(State())

        /// The end a read source drains.
        var readDescriptor: Int32 { relayPipe.readEnd }

        func subscribe(_ signals: [Int32], deliver: @escaping @Sendable (Int32) -> Void) -> SignalSubscription {
            _ = relayPipe
            return signalDispositionLock.withLock { _ in
                let taken = Array(Set(signals.filter(isIgnorableSignal))).sorted()
                let id = state.withLock { state -> UInt64 in
                    state.nextID += 1
                    for number in taken {
                        if state.counts[number, default: 0] == 0 {
                            state.previous[number] = Previous(handler: signal(number, relayHandler))
                        }
                        state.counts[number, default: 0] += 1
                    }
                    state.subscribers[state.nextID] = Subscriber(signals: Set(taken), deliver: deliver)
                    return state.nextID
                }
                return SignalSubscription(id: id, signals: taken)
            }
        }

        func unsubscribe(_ subscription: SignalSubscription) {
            signalDispositionLock.withLock { _ in
                state.withLock { state in
                    guard state.subscribers.removeValue(forKey: subscription.id) != nil else { return }
                    for number in subscription.signals {
                        let remaining = (state.counts[number] ?? 1) - 1
                        if remaining > 0 {
                            state.counts[number] = remaining
                            continue
                        }
                        state.counts.removeValue(forKey: number)
                        let previous = state.previous.removeValue(forKey: number)?.handler
                        _ = signal(number, previous ?? SIG_DFL)
                    }
                }
            }
        }

        /// Reads every signal number waiting in the pipe and hands each to its subscribers.
        func drain() {
            var buffer = [UInt8](repeating: 0, count: 64)
            while true {
                let count = read(relayPipe.readEnd, &buffer, buffer.count)
                if count <= 0 { return }
                for byte in buffer.prefix(count) { relay(Int32(byte)) }
            }
        }

        private func relay(_ number: Int32) {
            let targets = state.withLock { state in
                state.subscribers.values.filter { $0.signals.contains(number) }.map(\.deliver)
            }
            for deliver in targets { deliver(number) }
        }
    }

#else

    final class SignalRelay: Sendable {
        static let shared = SignalRelay()

        var readDescriptor: Int32 { -1 }

        func subscribe(_ signals: [Int32], deliver: @escaping @Sendable (Int32) -> Void) -> SignalSubscription {
            SignalSubscription(id: 0, signals: [])
        }

        func unsubscribe(_ subscription: SignalSubscription) {}

        func drain() {}
    }

#endif
