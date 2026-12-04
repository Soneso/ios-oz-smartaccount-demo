// ConnectionFlowLockTests.swift
// SmartAccountDemoTests
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
#if canImport(UIKit)
@testable import SmartAccountDemoLib
#else
@testable import SmartAccountDemoMacLib
#endif
import Testing

// ============================================================================
// MARK: - ConnectionFlowLockTests
// ============================================================================

/// Verifies that `ConnectionFlowLock` runs its bodies one at a time, in
/// arrival order, and that a cancelled waiter never runs its body.
@Suite("ConnectionFlowLock")
@MainActor
struct ConnectionFlowLockTests {

    /// Records which lock bodies ran, in order.
    @MainActor
    private final class Recorder {
        var entries: [String] = []
    }

    /// Holds a task that a lock body cancels.
    @MainActor
    private final class TaskBox {
        var task: Task<Void, Error>?
    }

    @Test("Waiters run after the holder, in arrival order")
    func waitersRunInArrivalOrder() async throws {
        let lock = ConnectionFlowLock()
        let suspension = TestSuspension()
        let order = Recorder()

        let holder = Task { @MainActor in
            try await lock.withLock {
                order.entries.append("holder")
                await suspension.suspend()
            }
        }
        await suspension.waitUntilReached()
        let first = Task { @MainActor in try await lock.withLock { order.entries.append("first") } }
        await LockSynchronization.waitForQueuedWaiters(1, on: lock)
        let second = Task { @MainActor in try await lock.withLock { order.entries.append("second") } }
        await LockSynchronization.waitForQueuedWaiters(2, on: lock)
        #expect(order.entries == ["holder"])

        suspension.release()
        try await holder.value
        try await first.value
        try await second.value
        #expect(order.entries == ["holder", "first", "second"])
    }

    @Test("A body that throws releases the lock")
    func throwingBodyReleases() async throws {
        let lock = ConnectionFlowLock()
        let error = ReferenceError("body failed")
        let thrown = await #expect(throws: ReferenceError.self) {
            try await lock.withLock { throw error }
        }
        #expect(thrown === error)
        let value = try await lock.withLock { 7 }
        #expect(value == 7)
    }

    @Test("A cancelled waiter throws CancellationError without running, and the next waiter still runs")
    func cancelledWaiterLeavesQueue() async throws {
        let lock = ConnectionFlowLock()
        let suspension = TestSuspension()
        let ran = Recorder()

        let holder = Task { @MainActor in
            try await lock.withLock { await suspension.suspend() }
        }
        await suspension.waitUntilReached()
        let cancelled = Task { @MainActor in try await lock.withLock { ran.entries.append("cancelled") } }
        await LockSynchronization.waitForQueuedWaiters(1, on: lock)
        let next = Task { @MainActor in try await lock.withLock { ran.entries.append("next") } }
        await LockSynchronization.waitForQueuedWaiters(2, on: lock)

        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            try await cancelled.value
        }
        #expect(lock.queuedWaiterCount == 1)
        suspension.release()
        try await holder.value
        try await next.value
        #expect(ran.entries == ["next"])
    }

    @Test("A waiter cancelled while the lock is handed to it does not run, and the next waiter still runs")
    func waiterCancelledDuringHandoffDoesNotRun() async throws {
        let lock = ConnectionFlowLock()
        let suspension = TestSuspension()
        let ran = Recorder()
        let target = TaskBox()

        // The holder cancels the first waiter and returns in the same main-actor
        // turn, so `release()` hands the lock to that waiter before its
        // cancellation handler can remove it from the queue.
        let holder = Task { @MainActor in
            try await lock.withLock {
                await suspension.suspend()
                target.task?.cancel()
            }
        }
        await suspension.waitUntilReached()
        let cancelled = Task { @MainActor in try await lock.withLock { ran.entries.append("cancelled") } }
        target.task = cancelled
        await LockSynchronization.waitForQueuedWaiters(1, on: lock)
        let next = Task { @MainActor in try await lock.withLock { ran.entries.append("next") } }
        await LockSynchronization.waitForQueuedWaiters(2, on: lock)

        suspension.release()
        try await holder.value
        await #expect(throws: CancellationError.self) {
            try await cancelled.value
        }
        try await next.value
        #expect(ran.entries == ["next"])
        let value = try await lock.withLock { 7 }
        #expect(value == 7)
    }
}
