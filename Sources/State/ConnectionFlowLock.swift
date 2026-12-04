// ConnectionFlowLock.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation

// ============================================================================
// MARK: - ConnectionFlowLock
// ============================================================================

/// Serializes the flows that change the kit connection.
///
/// Main-actor isolation serializes the synchronous state mutations, but two
/// flows still interleave at every `await`. A flow holds this lock from its
/// pre-call connection snapshot through the SDK call, the reconciliation of
/// `DemoState`, the failure classification and the provisioning, so no other
/// connection change runs between those steps and the snapshot stays valid.
///
/// Waiters resume in arrival order without blocking the main thread. A waiter
/// whose task is cancelled leaves with `CancellationError` and never runs its
/// body, also when the cancellation arrives while the lock is handed to it.
/// The lock is not reentrant: a flow acquires it once, at its outermost
/// operation.
@MainActor
public final class ConnectionFlowLock {

    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, Error>
    }

    private var isHeld = false
    private var waiters: [Waiter] = []
    private var nextWaiterId: UInt64 = 0

    /// Creates an unlocked lock.
    public init() {}

    /// The number of tasks waiting for the lock.
    var queuedWaiterCount: Int { waiters.count }

    /// Runs `body` while holding the lock and releases it when `body` returns or throws.
    ///
    /// - Throws: `CancellationError` when the task is cancelled before `body`
    ///   starts, and any error `body` throws.
    public func withLock<T>(_ body: () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        // A cancellation that arrives while `release()` hands the lock to this
        // waiter finds it no longer queued, so it is checked here.
        try Task.checkCancellation()
        return try await body()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        guard isHeld else {
            isHeld = true
            return
        }
        let id = nextWaiterId
        nextWaiterId += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(id) }
        }
    }

    /// Hands the lock to the next waiter, which then holds it, or unlocks it.
    private func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    /// Removes a cancelled waiter; a waiter that already holds the lock is not queued any more.
    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
