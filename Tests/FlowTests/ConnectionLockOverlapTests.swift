// ConnectionLockOverlapTests.swift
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
// MARK: - OverlapDeps
// ============================================================================

/// Fakes for creation and connection flows on one `DemoState`, so no call
/// reaches the network. Every flow these deps run is a separate instance.
///
/// The creation deploys ``WalletCreationFixtures/defaultContractId``; every
/// connect entry connects ``WalletConnectionFixtures/connection(contractId:credentialId:)``.
@MainActor
struct OverlapDeps {

    let state: DemoState
    let log: ActivityLogState
    let mainFlow: MainScreenFlow
    let walletOps: MockWalletOperations
    let connectionOps: MockConnectionOperations
    let tokenService: MockDemoTokenService
    let balances: FakeBalanceFetcher

    static func make() -> Self {
        let state = DemoState()
        let log = ActivityLogState()
        let balances = FakeBalanceFetcher()
        let walletOps = makeWalletOperations(
            contractId: WalletCreationFixtures.defaultContractId,
            credentialId: WalletCreationFixtures.defaultCredentialId
        )
        let connectionOps = MockConnectionOperations()
        connectionOps.connectWalletResult = WalletConnectionFixtures.makeConnectedResult()
        connectionOps.connectionAfterConnect = WalletConnectionFixtures.connection()
        connectionOps.authResult = WalletConnectionFixtures.makeAuthResult()
        let tokenService = MockDemoTokenService()
        tokenService.result = WalletCreationFixtures.mintedToken()
        let mainFlow = MainScreenFlow(
            demoState: state,
            activityLog: log,
            demoTokenService: tokenService,
            kitCalls: connectionOps.kitCalls,
            fetchBalance: balances.fetch
        )
        return Self(
            state: state,
            log: log,
            mainFlow: mainFlow,
            walletOps: walletOps,
            connectionOps: connectionOps,
            tokenService: tokenService,
            balances: balances
        )
    }

    /// A fake wallet SDK whose creation deploys `contractId` and connects it with `credentialId`.
    static func makeWalletOperations(contractId: String, credentialId: String) -> MockWalletOperations {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(contractId: contractId, credentialId: credentialId)
        ops.connectionAfterCall = KitConnection(contractId: contractId, credentialId: credentialId)
        return ops
    }

    /// Creates a wallet through a new creation flow instance on the shared
    /// state, with the fake SDK `ops` (default ``walletOps``).
    func createWallet(through ops: MockWalletOperations? = nil) async throws -> WalletCreationResult {
        let sdk = ops ?? walletOps
        let flow = WalletCreationFlow(
            demoState: state,
            activityLog: log,
            walletOperations: sdk,
            demoTokenService: tokenService,
            mainScreenFlow: mainFlow
        ) { sdk.connection }
        return try await flow.createWallet(username: "alice", autoSubmit: true)
    }

    /// Runs `entry` through a new connection flow instance on the shared state.
    func connect(_ entry: ConnectEntry) async throws -> ConnectionResult? {
        let flow = WalletConnectionFlow(
            demoState: state,
            activityLog: log,
            operations: connectionOps,
            mainScreenFlow: mainFlow
        ) { connectionOps.connection }
        return try await entry.run(flow)
    }
}

// ============================================================================
// MARK: - Overlap points
// ============================================================================

/// The public entries that connect a wallet.
enum ConnectEntry: String, CaseIterable, Sendable {
    case autoConnect, connectViaIndexer, connectWithAddress, finalizeAmbiguous

    @MainActor
    func run(_ flow: WalletConnectionFlow) async throws -> ConnectionResult? {
        switch self {
        case .autoConnect:
            return try await flow.autoConnect()
        case .connectViaIndexer:
            return try await flow.connectViaIndexer()
        case .connectWithAddress:
            return try await flow.connectWithAddress(contractAddress: WalletConnectionFixtures.contractId)
        case .finalizeAmbiguous:
            return try await flow.finalizeAmbiguous(
                credentialId: WalletConnectionFixtures.credentialId,
                contractAddress: WalletConnectionFixtures.contractId
            )
        }
    }
}

/// Where a creation holding the lock is suspended.
enum CreationHold: String, CaseIterable, Sendable {
    /// Inside the SDK call, which `DemoState` reconciles.
    case sdkCall
    /// Inside the DEMO token provisioning.
    case provisioning

    @MainActor
    func suspend(_ deps: OverlapDeps, with suspension: TestSuspension) {
        switch self {
        case .sdkCall: deps.walletOps.suspension = suspension
        case .provisioning: deps.tokenService.suspension = suspension
        }
    }
}

/// Where a connect holding the lock is suspended.
enum ConnectHold: String, CaseIterable, Sendable {
    /// Inside the SDK call, which `DemoState` reconciles.
    case sdkCall
    /// Inside the balance refresh after the connection.
    case balanceRefresh

    @MainActor
    func suspend(_ deps: OverlapDeps, with suspension: TestSuspension) {
        switch self {
        case .sdkCall: deps.connectionOps.connectSuspension = suspension
        case .balanceRefresh: deps.balances.suspension = suspension
        }
    }
}

// ============================================================================
// MARK: - ConnectionLockOverlapTests
// ============================================================================

/// Verifies that creation and connection flows, as separate instances on one
/// `DemoState`, share its connection flow lock: a competing SDK call waits
/// until the holder reconciled and provisioned, and a cancelled holder
/// releases the lock.
@Suite("Connection flow lock: overlapping flows", .timeLimit(.minutes(1)))
@MainActor
struct ConnectionLockOverlapTests {

    @Test(
        "A connect started during a creation waits until the creation ends",
        arguments: ConnectEntry.allCases, CreationHold.allCases
    )
    func connectWaitsForCreation(entry: ConnectEntry, hold: CreationHold) async throws {
        let deps = OverlapDeps.make()
        let suspension = TestSuspension()
        hold.suspend(deps, with: suspension)

        let creation = Task { try await deps.createWallet() }
        await suspension.waitUntilReached()
        let connect = Task { try await deps.connect(entry) }
        await LockSynchronization.waitForQueuedWaiters(1, on: deps.state.connectionFlowLock)
        #expect(deps.connectionOps.connectWalletCallCount == 0)

        suspension.release()
        let created = try await creation.value
        _ = try await connect.value

        #expect(created.isDeployed)
        #expect(deps.tokenService.callCount == 1)
        #expect(deps.connectionOps.connectWalletCallCount == 1)
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
    }

    @Test(
        "A creation started during a connect waits until the connect ends",
        arguments: ConnectEntry.allCases, ConnectHold.allCases
    )
    func creationWaitsForConnect(entry: ConnectEntry, hold: ConnectHold) async throws {
        let deps = OverlapDeps.make()
        let suspension = TestSuspension()
        hold.suspend(deps, with: suspension)

        let connect = Task { try await deps.connect(entry) }
        await suspension.waitUntilReached()
        let creation = Task { try await deps.createWallet() }
        await LockSynchronization.waitForQueuedWaiters(1, on: deps.state.connectionFlowLock)
        #expect(deps.walletOps.callCount == 0)

        suspension.release()
        _ = try await connect.value
        let created = try await creation.value

        #expect(created.isDeployed)
        #expect(deps.walletOps.callCount == 1)
        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
    }

    @Test(
        "A second creation flow instance waits until the first creation ends",
        arguments: CreationHold.allCases
    )
    func creationInstancesShareTheLock(hold: CreationHold) async throws {
        let deps = OverlapDeps.make()
        let secondOps = OverlapDeps.makeWalletOperations(
            contractId: WalletConnectionFixtures.contractId2,
            credentialId: WalletConnectionFixtures.credentialId2
        )
        let suspension = TestSuspension()
        hold.suspend(deps, with: suspension)

        let first = Task { try await deps.createWallet() }
        await suspension.waitUntilReached()
        let next = Task { try await deps.createWallet(through: secondOps) }
        await LockSynchronization.waitForQueuedWaiters(1, on: deps.state.connectionFlowLock)
        #expect(secondOps.callCount == 0)

        suspension.release()
        _ = try await first.value
        let created = try await next.value

        #expect(created.contractAddress == WalletConnectionFixtures.contractId2)
        #expect(secondOps.callCount == 1)
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId2)
    }

    @Test("Cancelling a creation that holds the lock lets the waiting connect run")
    func cancelledCreationReleasesTheLock() async throws {
        let deps = OverlapDeps.make()
        let suspension = TestSuspension()
        CreationHold.sdkCall.suspend(deps, with: suspension)

        let creation = Task { try await deps.createWallet() }
        await suspension.waitUntilReached()
        let connect = Task { try await deps.connect(.autoConnect) }
        await LockSynchronization.waitForQueuedWaiters(1, on: deps.state.connectionFlowLock)

        creation.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await creation.value
        }
        _ = try await connect.value

        #expect(deps.tokenService.callCount == 0)
        #expect(deps.connectionOps.connectWalletCallCount == 1)
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
    }

    @Test("Cancelling a connect that holds the lock lets the waiting creation run")
    func cancelledConnectReleasesTheLock() async throws {
        let deps = OverlapDeps.make()
        let suspension = TestSuspension()
        ConnectHold.sdkCall.suspend(deps, with: suspension)

        let connect = Task { try await deps.connect(.autoConnect) }
        await suspension.waitUntilReached()
        let creation = Task { try await deps.createWallet() }
        await LockSynchronization.waitForQueuedWaiters(1, on: deps.state.connectionFlowLock)

        connect.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await connect.value
        }
        let created = try await creation.value

        #expect(created.isDeployed)
        #expect(deps.walletOps.callCount == 1)
        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
    }
}
