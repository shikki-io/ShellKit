//
//  SignalForwarding.swift
//  ShellKit
//

import CoreKit
@preconcurrency import Dispatch
import Foundation

private let relayReaders = LockedState<[any DispatchSourceRead]>([])

/// Starts the one read source that drains the signal relay's pipe. Safe to call again: it starts only once.
private func startRelayReader() {
    relayReaders.withLock { readers in
        let descriptor = SignalRelay.shared.readDescriptor
        guard readers.isEmpty, descriptor >= 0 else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global())
        source.setEventHandler { SignalRelay.shared.drain() }
        source.resume()
        readers.append(source)
    }
}

/// Forwards the signals this process receives to a child that owns the terminal, and reports which it could.
///
/// A signal that cannot be caught, such as SIGKILL, is not claimed. Call ``install()`` after the spawn and ``remove()``
/// on every path out of the run.
final class SignalForwarder: Sendable {
    private struct State: Sendable {
        var subscription: SignalSubscription?
        var installed = false
        var removed = false
    }

    private let state = LockedState(State())
    private let requested: [Int32]
    private let pid: LockedState<Int32?>

    init(signals: [Int32], pid: LockedState<Int32?>) {
        requested = signals
        self.pid = pid
    }

    /// The signals this forwarder actually took over. Empty until ``install()``.
    var forwardedSignals: [Int32] {
        state.withLock { $0.subscription?.signals ?? [] }
    }

    /// Takes over the requested signals; idempotent, and a no-op once ``remove()`` has run.
    func install() {
        guard state.withLock({ state -> Bool in
            guard !state.installed, !state.removed else { return false }
            state.installed = true
            return true
        }) else { return }

        startRelayReader()
        let pid = pid
        let subscription = SignalRelay.shared.subscribe(requested) { number in
            guard let target = pid.withLock({ $0 }) else { return }
            posixKill(target, number)
        }
        let removedMeanwhile = state.withLock { state -> Bool in
            if state.removed { return true }
            state.subscription = subscription
            return false
        }
        if removedMeanwhile { SignalRelay.shared.unsubscribe(subscription) }
    }

    /// Gives the signals back, restoring their previous dispositions; idempotent.
    func remove() {
        let subscription = state.withLock { state -> SignalSubscription? in
            guard !state.removed else { return nil }
            state.removed = true
            return state.subscription
        }
        if let subscription { SignalRelay.shared.unsubscribe(subscription) }
    }
}
