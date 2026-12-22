// WalletConnectionTestSupport.swift
// SmartAccountDemoTests
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
#if canImport(UIKit)
@testable import SmartAccountDemoLib
#else
@testable import SmartAccountDemoMacLib
#endif
import stellarsdk
import Testing

// ============================================================================
// MARK: - Test fixtures
// ============================================================================

enum WalletConnectionFixtures {

    static let contractId = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
    static let contractId2 = "CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK"
    static let credentialId = "dGVzdC1jcmVkZW50aWFsLWlk"
    static let credentialId2 = "c2Vjb25kLWNyZWRlbnRpYWw"
    static let earlierWallet = EarlierWallet(credentialId: credentialId, contractId: contractId)
    static let earlierWallet2 = EarlierWallet(credentialId: credentialId2, contractId: contractId2)

    static func makeConnectedResult(
        credentialId: String = Self.credentialId,
        contractId: String = Self.contractId,
        restoredFromSession: Bool = false
    ) -> ConnectionResult {
        .connected(
            credentialId: credentialId,
            contractId: contractId,
            restoredFromSession: restoredFromSession
        )
    }

    /// A kit connection to `contractId` with `credentialId`.
    static func connection(
        contractId: String = Self.contractId,
        credentialId: String? = Self.credentialId
    ) -> KitConnection {
        KitConnection(contractId: contractId, credentialId: credentialId)
    }

    static func makeAmbiguousResult(
        credentialId: String = Self.credentialId,
        candidates: [String] = [Self.contractId, Self.contractId2]
    ) -> ConnectionResult {
        .ambiguous(credentialId: credentialId, candidates: candidates)
    }

    static func makeDeployPendingResult(
        contractId: String = Self.contractId,
        fundingFailure: (any Error)? = nil
    ) -> PendingDeployResult {
        PendingDeployResult(contractId: contractId, transactionHash: "abc123txhash", fundingFailure: fundingFailure)
    }

    static func makePendingCredential(
        credentialId: String = Self.credentialId,
        contractId: String? = Self.contractId,
        nickname: String? = nil
    ) -> PendingCredentialInfo {
        PendingCredentialInfo(credentialId: credentialId, contractId: contractId, nickname: nickname)
    }

    /// Connects the fake kit and `state` to ``connection(contractId:credentialId:)``
    /// with balances and a pending-request badge.
    @MainActor
    static func connectWithBalances(ops: MockConnectionOperations, state: DemoState) {
        ops.connection = connection()
        state.applyConnection(connection())
        state.setXlmBalance("12.0")
        state.setDemoTokenBalance("34.0")
        state.setPendingRequestCount(5)
    }

    /// Expects `state` to show no connection and no wallet values.
    @MainActor
    static func expectDisconnected(_ state: DemoState) {
        #expect(!state.isConnected)
        #expect(state.contractId == nil)
        #expect(state.credentialId == nil)
        #expect(state.xlmBalance == nil)
        #expect(state.demoTokenBalance == nil)
        #expect(state.pendingRequestCount == 0)
    }

    /// Builds a `WalletConnectionFlow` and its `MainScreenFlow` on one
    /// `DemoState`, both reading and changing the mock's fake kit connection.
    ///
    /// Balances come from a `FakeBalanceFetcher` and the DEMO token from
    /// `tokenService`, so no call reaches the network. Without a
    /// `walletStore` the state has none.
    @MainActor
    static func makeFlow(
        ops: MockConnectionOperations,
        tokenService: MockDemoTokenService? = nil,
        balances: FakeBalanceFetcher? = nil,
        walletStore: InMemoryEarlierWalletStore? = nil
    ) -> WalletConnectionFlowDeps {
        let state = DemoState()
        if let walletStore {
            state.setEarlierWalletStore(walletStore)
        }
        let log = ActivityLogState()
        let fetcher = balances ?? FakeBalanceFetcher()
        let mainFlow = MainScreenFlow(
            demoState: state,
            activityLog: log,
            demoTokenService: tokenService,
            kitCalls: ops.kitCalls,
            fetchBalance: fetcher.fetch
        )
        let flow = WalletConnectionFlow(
            demoState: state,
            activityLog: log,
            operations: ops,
            mainScreenFlow: mainFlow
        ) { ops.connection }
        return WalletConnectionFlowDeps(flow: flow, mainFlow: mainFlow, state: state, log: log, balances: fetcher)
    }
}

// ============================================================================
// MARK: - WalletConnectionFlowDeps
// ============================================================================

struct WalletConnectionFlowDeps {
    let flow: WalletConnectionFlow
    let mainFlow: MainScreenFlow
    let state: DemoState
    let log: ActivityLogState
    let balances: FakeBalanceFetcher
}

// ============================================================================
// MARK: - MockConnectionOperations
// ============================================================================

/// Configurable mock for `ConnectionOperationsType` that also plays the kit.
///
/// Control return values via the `connect*`, `deploy*`, etc. properties.
/// `connection` is the fake kit's connection, set independently of the return
/// values: a call changes it only through its `connectionAfter*` property.
/// Records calls so tests can assert on parameters.
final class MockConnectionOperations: ConnectionOperationsType, @unchecked Sendable {

    // Fake kit connection
    var connection: KitConnection = .disconnected
    var connectionAfterConnect: KitConnection?
    var connectionAfterDeploy: KitConnection?
    var connectionAfterDisconnect: KitConnection = .disconnected

    // Connect wallet
    var connectWalletResult: ConnectionResult?
    var connectWalletError: Error?
    /// Suspends the next connect call after it changed the connection, until
    /// released; a call cancelled meanwhile then throws `CancellationError`.
    var connectSuspension: TestSuspension?
    private(set) var connectWalletCallCount: Int = 0
    private(set) var lastConnectOptions: WalletConnectOptions?

    // Stored session
    var sessionWallet: EarlierWallet?
    var sessionError: Error?
    /// Suspends the next session read until released.
    var sessionSuspension: TestSuspension?

    // Connect to contract; shares `connectionAfterConnect` and `connectSuspension`
    var connectToContractError: Error?
    private(set) var connectToContractCallCount: Int = 0
    private(set) var lastConnectToContractId: String?
    /// Receives the event the kit emits after a headless connect.
    var events: OZSmartAccountEventListener?

    // Deploy pending
    var deployResult: PendingDeployResult?
    var deployError: Error?
    private(set) var deployCallCount: Int = 0
    private(set) var lastDeployCredentialId: String?
    /// Suspends the deployment after it changed the connection, until released.
    var deploySuspension: TestSuspension?

    // Disconnect
    var disconnectError: Error?
    private(set) var disconnectCallCount: Int = 0

    // Pending credentials
    var pendingCredentials: [PendingCredentialInfo] = []
    var pendingCredentialsError: Error?

    // Delete credential
    var deleteError: Error?
    private(set) var deleteCallCount: Int = 0
    private(set) var lastDeleteCredentialId: String?

    func connectWallet(options: WalletConnectOptions) async throws -> ConnectionResult? {
        connectWalletCallCount += 1
        lastConnectOptions = options
        if let connectionAfterConnect { connection = connectionAfterConnect }
        if let connectSuspension {
            self.connectSuspension = nil
            await connectSuspension.suspend()
            try Task.checkCancellation()
        }
        if let error = connectWalletError { throw error }
        return connectWalletResult
    }

    func getSessionWallet() async throws -> EarlierWallet? {
        if let sessionSuspension {
            self.sessionSuspension = nil
            await sessionSuspension.suspend()
        }
        if let error = sessionError { throw error }
        return sessionWallet
    }

    /// Connect calls of either kind.
    var connectCallCount: Int { connectWalletCallCount + connectToContractCallCount }

    func connectToContract(contractId: String) async throws -> String {
        connectToContractCallCount += 1
        lastConnectToContractId = contractId
        if let error = connectToContractError { throw error }
        if let connectionAfterConnect { connection = connectionAfterConnect }
        try events?(.walletConnectedHeadless(contractId: contractId))
        if let connectSuspension {
            self.connectSuspension = nil
            await connectSuspension.suspend()
            try Task.checkCancellation()
        }
        return contractId
    }

    func deployPendingCredential(
        credentialId: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> PendingDeployResult {
        deployCallCount += 1
        lastDeployCredentialId = credentialId
        if let connectionAfterDeploy { connection = connectionAfterDeploy }
        await deploySuspension?.suspend()
        if let error = deployError { throw error }
        guard let result = deployResult else {
            preconditionFailure("MockConnectionOperations: deployResult not configured")
        }
        return result
    }

    func getPendingCredentials() async throws -> [PendingCredentialInfo] {
        if let error = pendingCredentialsError { throw error }
        return pendingCredentials
    }

    func deleteCredential(credentialId: String) async throws {
        deleteCallCount += 1
        lastDeleteCredentialId = credentialId
        if let error = deleteError { throw error }
    }

    /// Ends the fake kit session: the connection becomes `connectionAfterDisconnect`.
    func disconnect() async throws {
        disconnectCallCount += 1
        connection = connectionAfterDisconnect
        if let error = disconnectError { throw error }
    }

    /// The fake kit's calls for `MainScreenFlow`.
    @MainActor
    var kitCalls: KitConnectionCalls {
        KitConnectionCalls(
            readConnection: { self.connection },
            deployPending: { credentialId in try await self.deployAndFund(credentialId: credentialId) },
            disconnect: { try await self.disconnect() }
        )
    }
}

// ============================================================================
// MARK: - InMemoryEarlierWalletStore
// ============================================================================

final class InMemoryEarlierWalletStore: EarlierWalletStoreType {

    private var wallet: EarlierWallet?

    init(_ wallet: EarlierWallet? = nil) {
        self.wallet = wallet
    }

    func load() -> EarlierWallet? { wallet }
    func save(_ wallet: EarlierWallet) { self.wallet = wallet }
    func remove() { wallet = nil }
}

// ============================================================================
// MARK: - FakeBalanceFetcher
// ============================================================================

/// Token balance reads served from memory, keyed by token contract.
@MainActor
final class FakeBalanceFetcher {

    /// 100 XLM in stroops.
    static let defaultXlmBaseUnits: Int128 = 1_000_000_000

    /// Base-unit balance returned per token contract; absent contracts read 0.
    var balances: [String: Int128] = [DemoConfig.nativeTokenContract: defaultXlmBaseUnits]

    /// Error thrown per token contract instead of its balance.
    var errors: [String: Error] = [:]

    /// Suspends the next read until released; a read cancelled meanwhile then
    /// throws `CancellationError`. Later reads do not suspend.
    var suspension: TestSuspension?

    private(set) var reads: [(contract: String, account: String)] = []

    /// The fetcher to inject into `MainScreenFlow`.
    var fetch: TokenBalanceFetcher {
        { contract, account in try await self.read(contract: contract, account: account) }
    }

    private func read(contract: String, account: String) async throws -> Int128 {
        reads.append((contract, account))
        if let suspension {
            self.suspension = nil
            await suspension.suspend()
            try Task.checkCancellation()
        }
        if let error = errors[contract] { throw error }
        return balances[contract] ?? 0
    }
}

// ============================================================================
// MARK: - TestSuspension
// ============================================================================

/// Suspends a fake SDK call until the test releases it.
struct TestSuspension: Sendable {

    private let reached = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()

    /// Called by the fake: reports arrival, then waits for ``release()``.
    func suspend() async {
        reached.continuation.yield()
        var iterator = released.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    /// Waits until the fake call reached ``suspend()``.
    func waitUntilReached() async {
        var iterator = reached.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    /// Lets the suspended call continue.
    func release() {
        released.continuation.yield()
    }
}

// ============================================================================
// MARK: - LockSynchronization
// ============================================================================

/// Lets a test wait until tasks are queued on a `ConnectionFlowLock`.
@MainActor
enum LockSynchronization {

    /// Upper bound of main-actor turns before the wait records a failure.
    private static let maxTurns = 10_000

    /// Yields until `count` tasks wait for `lock`, then expects exactly `count`.
    static func waitForQueuedWaiters(_ count: Int, on lock: ConnectionFlowLock) async {
        var turns = 0
        while lock.queuedWaiterCount < count, turns < maxTurns {
            await Task.yield()
            turns += 1
        }
        #expect(lock.queuedWaiterCount == count)
    }
}

// ============================================================================
// MARK: - Test error stubs
// ============================================================================

struct MockCancelledPasskeyError: Error, LocalizedError {
    var errorDescription: String? { "The operation was cancelled by the user." }
}

struct MockNetworkConnectionError: Error, LocalizedError {
    var errorDescription: String? { "Network unreachable: connection timed out." }
}
