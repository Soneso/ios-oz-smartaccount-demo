// WalletConnectionFlowTests.swift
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
// MARK: - Path A: Auto Connect
// ============================================================================

@Suite("WalletConnectionFlow: Path A — Auto Connect")
struct WalletConnectionAutoConnectTests {

    @Test("Auto-connect with session: DemoState mirrors the kit, balances refreshed, no picker")
    @MainActor
    func autoConnectSessionRestored() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult(restoredFromSession: true)
        ops.connectionAfterConnect = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.autoConnect()

        #expect(result == WalletConnectionFixtures.makeConnectedResult(restoredFromSession: true))
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.credentialId == WalletConnectionFixtures.credentialId)
        #expect(deps.state.xlmBalance == "100.0")
        #expect(deps.balances.reads.map(\.account) == [WalletConnectionFixtures.contractId])
        #expect(ops.connectWalletCallCount == 1)
        #expect(ops.lastConnectOptions?.prompt == true)
        #expect(deps.log.entries.contains { $0.level == .success && $0.message == "Restored from saved session." })
    }

    @Test("A refused account build clears the connection and propagates the SDK error")
    @MainActor
    func codeRefusalClearsConnection() async throws {
        let refusal = SmartAccountWalletException.CodeNotAccepted(message: "refused build")
        let ops = MockConnectionOperations()
        ops.connectWalletError = refusal
        ops.connectionAfterConnect = .disconnected
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        let thrown = await #expect(throws: SmartAccountWalletException.CodeNotAccepted.self) {
            _ = try await deps.flow.autoConnect()
        }

        #expect(thrown === refusal)
        WalletConnectionFixtures.expectDisconnected(deps.state)
        #expect(deps.balances.reads.isEmpty)
    }

    @Test("An ambiguous result after the kit dropped its restored session clears the connection")
    @MainActor
    func ambiguousAfterDroppedRestoreClearsConnection() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = WalletConnectionFixtures.makeAmbiguousResult()
        ops.connectionAfterConnect = .disconnected
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        let result = try await deps.flow.autoConnect()

        #expect(result == WalletConnectionFixtures.makeAmbiguousResult())
        WalletConnectionFixtures.expectDisconnected(deps.state)
    }

    @Test("A nil result after the kit dropped its restored session clears the connection")
    @MainActor
    func nilAfterDroppedRestoreClearsConnection() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = nil
        ops.connectionAfterConnect = .disconnected
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        let result = try await deps.flow.autoConnect()

        #expect(result == nil)
        WalletConnectionFixtures.expectDisconnected(deps.state)
    }

    // Test: nil returned from connectWallet — no state change
    @Test("Auto-connect — nil result returns nil, no state change")
    @MainActor
    func autoConnectReturnsNil() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = nil
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.autoConnect()

        #expect(result == nil)
        #expect(deps.state.isConnected == false)
        let hasInfo = deps.log.entries.contains { $0.level == .info }
        #expect(hasInfo)
    }

    @Test("Cancellation during the balance refresh after connecting propagates")
    @MainActor
    func cancellationDuringRefreshPropagates() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult()
        ops.connectionAfterConnect = WalletConnectionFixtures.connection()
        let balances = FakeBalanceFetcher()
        balances.errors[DemoConfig.nativeTokenContract] = CancellationError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, balances: balances)

        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.autoConnect()
        }

        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(!deps.log.entries.contains { $0.level == .error })
    }
}

// ============================================================================
// MARK: - Path B: Connect via Indexer
// ============================================================================

@Suite("WalletConnectionFlow: Path B — Connect via Indexer")
struct WalletConnectionIndexerTests {

    // Test 3: Indexer single result — Connected, pop expected
    @Test("Indexer single result — DemoState connected, no picker")
    @MainActor
    func indexerSingleResult() async throws {
        let ops = MockConnectionOperations()
        ops.authResult = WalletConnectionFixtures.makeAuthResult()
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult()
        ops.connectionAfterConnect = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.connectViaIndexer()

        #expect(result == WalletConnectionFixtures.makeConnectedResult())
        #expect(deps.state.isConnected == true)
        #expect(ops.authCallCount == 1)
        #expect(ops.connectWalletCallCount == 1)
        #expect(ops.lastConnectOptions?.credentialId == WalletConnectionFixtures.credentialId)
    }

    // Test 4: Indexer ambiguous — picker candidates match
    @Test("Indexer ambiguous — picker state contains both candidates")
    @MainActor
    func indexerAmbiguousResult() async throws {
        let ops = MockConnectionOperations()
        ops.authResult = WalletConnectionFixtures.makeAuthResult()
        ops.connectWalletResult = WalletConnectionFixtures.makeAmbiguousResult()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.connectViaIndexer()

        guard case .ambiguous(let credId, let candidates) = result else {
            Issue.record("Expected .ambiguous result")
            return
        }
        #expect(credId == WalletConnectionFixtures.credentialId)
        #expect(candidates.count == 2)
        #expect(candidates.contains(WalletConnectionFixtures.contractId))
        #expect(candidates.contains(WalletConnectionFixtures.contractId2))
        #expect(deps.state.isConnected == false)
    }

    // Test 5: Indexer no results — nil returned
    @Test("Indexer no results — nil, inline error expected, no state change")
    @MainActor
    func indexerNoResults() async throws {
        let ops = MockConnectionOperations()
        ops.authResult = WalletConnectionFixtures.makeAuthResult()
        ops.connectWalletResult = nil
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.connectViaIndexer()

        #expect(result == nil)
        #expect(deps.state.isConnected == false)
        let hasError = deps.log.entries.contains { $0.level == .error }
        #expect(hasError)
    }
}

// ============================================================================
// MARK: - Path C: Connect with Address
// ============================================================================

@Suite("WalletConnectionFlow: Path C — Connect with Address")
struct WalletConnectionAddressTests {

    // Test 6: Valid C-address — Connected
    @Test("Valid C-address: DemoState mirrors the connected kit")
    @MainActor
    func validAddressConnects() async throws {
        let ops = MockConnectionOperations()
        ops.authResult = WalletConnectionFixtures.makeAuthResult()
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult()
        ops.connectionAfterConnect = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.connectWithAddress(
            contractAddress: WalletConnectionFixtures.contractId
        )

        #expect(result == WalletConnectionFixtures.makeConnectedResult())
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(ops.authCallCount == 1)
        #expect(ops.connectWalletCallCount == 1)
        #expect(ops.lastConnectOptions?.contractId == WalletConnectionFixtures.contractId)
    }

    // Test 7 (validation) is enforced at the UI layer by the button's disabled state.
    // Here we test that the address is passed through to the SDK correctly.
    @Test("Address passed to connectWallet with both credentialId and contractId")
    @MainActor
    func addressAndCredentialPassedToSdk() async throws {
        let ops = MockConnectionOperations()
        ops.authResult = WalletConnectionFixtures.makeAuthResult(
            credentialId: WalletConnectionFixtures.credentialId2
        )
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        _ = try await deps.flow.connectWithAddress(
            contractAddress: WalletConnectionFixtures.contractId2
        )

        #expect(ops.lastConnectOptions?.credentialId == WalletConnectionFixtures.credentialId2)
        #expect(ops.lastConnectOptions?.contractId == WalletConnectionFixtures.contractId2)
    }

    // Test 8: Connect fails — nil returned
    @Test("Connect with address fails — nil returned, no state change")
    @MainActor
    func addressConnectFails() async throws {
        let ops = MockConnectionOperations()
        ops.authResult = WalletConnectionFixtures.makeAuthResult()
        ops.connectWalletResult = nil
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.connectWithAddress(
            contractAddress: WalletConnectionFixtures.contractId
        )

        #expect(result == nil)
        #expect(deps.state.isConnected == false)
    }
}

// ============================================================================
// MARK: - Cancellation
// ============================================================================

@Suite("WalletConnectionFlow: Cancellation")
struct WalletConnectionCancellationTests {

    // Test 12: Cancellation during indexer auth — throws user-cancelled error
    @Test("Indexer — authenticate passkey throws cancelled, propagates")
    @MainActor
    func indexerAuthCancelled() async {
        let ops = MockConnectionOperations()
        ops.authError = MockCancelledPasskeyError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await #expect(throws: (any Error).self) {
            _ = try await deps.flow.connectViaIndexer()
        }
        #expect(deps.state.isConnected == false)
    }

    // Test 12b: Cancellation during address auth — throws user-cancelled error
    @Test("Address — authenticate passkey throws cancelled, propagates")
    @MainActor
    func addressAuthCancelled() async {
        let ops = MockConnectionOperations()
        ops.authError = MockCancelledPasskeyError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await #expect(throws: (any Error).self) {
            _ = try await deps.flow.connectWithAddress(
                contractAddress: WalletConnectionFixtures.contractId
            )
        }
        #expect(deps.state.isConnected == false)
    }
}

// ============================================================================
// MARK: - Network error
// ============================================================================

@Suite("WalletConnectionFlow: Network Error")
struct WalletConnectionNetworkErrorTests {

    // Test 13: Network error during connectWallet — throws
    @Test("connectWallet network error — throws, no state change")
    @MainActor
    func connectWalletNetworkError() async {
        let ops = MockConnectionOperations()
        ops.connectWalletError = MockNetworkConnectionError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await #expect(throws: (any Error).self) {
            _ = try await deps.flow.autoConnect()
        }
        #expect(deps.state.isConnected == false)
    }
}

// ============================================================================
// MARK: - Finalize ambiguous
// ============================================================================

@Suite("WalletConnectionFlow: Finalize Ambiguous")
struct WalletConnectionFinalizeTests {

    // Finalize with chosen contract — Connected, no second WebAuthn prompt
    @Test("finalizeAmbiguous — uses supplied credentialId, no authenticate call")
    @MainActor
    func finalizeAmbiguousNoReauth() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult()
        ops.connectionAfterConnect = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.finalizeAmbiguous(
            credentialId: WalletConnectionFixtures.credentialId,
            contractAddress: WalletConnectionFixtures.contractId
        )

        #expect(result != nil)
        #expect(ops.authCallCount == 0, "finalizeAmbiguous must not re-prompt WebAuthn")
        #expect(ops.connectWalletCallCount == 1)
        #expect(ops.lastConnectOptions?.credentialId == WalletConnectionFixtures.credentialId)
        #expect(ops.lastConnectOptions?.contractId == WalletConnectionFixtures.contractId)
    }
}
