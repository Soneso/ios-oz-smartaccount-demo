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
// MARK: - Restore at app start
// ============================================================================

@Suite("WalletConnectionFlow: Restore at app start")
struct WalletConnectionRestoreTests {

    @Test("A saved session is restored without a prompt and shown with its balances")
    @MainActor
    func restoreConnects() async {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult(restoredFromSession: true)
        ops.connectionAfterConnect = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await deps.flow.restoreSavedSession().value

        #expect(ops.lastConnectOptions == WalletConnectOptions())
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.credentialId == WalletConnectionFixtures.credentialId)
        #expect(deps.state.xlmBalance == "100.0")
        #expect(deps.log.entries.contains { $0.level == .success && $0.message == "Restored from saved session." })
        #expect(!deps.state.isRestoringSession)
    }

    @Test("Without a saved session the app stays disconnected and logs nothing")
    @MainActor
    func restoreWithoutSession() async {
        let ops = MockConnectionOperations()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await deps.flow.restoreSavedSession().value

        #expect(ops.lastConnectOptions?.prompt == false)
        WalletConnectionFixtures.expectDisconnected(deps.state)
        #expect(deps.log.entries.isEmpty)
    }

    @Test("A failed restore logs one line with the reason and stays disconnected")
    @MainActor
    func restoreErrorLogged() async {
        let ops = MockConnectionOperations()
        ops.connectWalletError = MockNetworkConnectionError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await deps.flow.restoreSavedSession().value

        WalletConnectionFixtures.expectDisconnected(deps.state)
        #expect(deps.log.entries.map(\.message) == [
            "Session restore failed: Network unreachable: connection timed out."
        ])
        #expect(deps.log.entries.first?.level == .error)
        #expect(!deps.state.isRestoringSession)
    }

    @Test("Create Wallet and Connect Wallet are disabled from the start of the restore until it ends")
    @MainActor
    func restoringFlag() async {
        let ops = MockConnectionOperations()
        let suspension = TestSuspension()
        ops.connectSuspension = suspension
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let restore = deps.flow.restoreSavedSession()
        #expect(deps.state.isRestoringSession)
        await suspension.waitUntilReached()
        #expect(deps.state.isRestoringSession)
        suspension.release()
        await restore.value

        #expect(!deps.state.isRestoringSession)
    }
}

// ============================================================================
// MARK: - Connect with Passkey
// ============================================================================

@Suite("WalletConnectionFlow: Connect with Passkey")
struct WalletConnectionPasskeyTests {

    @Test("Connect with Passkey with session: DemoState mirrors the kit, balances refreshed, no picker")
    @MainActor
    func passkeyConnectSessionRestored() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult(restoredFromSession: true)
        ops.connectionAfterConnect = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.connectWithPasskey()

        #expect(result == WalletConnectionFixtures.makeConnectedResult(restoredFromSession: true))
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.credentialId == WalletConnectionFixtures.credentialId)
        #expect(deps.state.xlmBalance == "100.0")
        #expect(deps.balances.reads.map(\.account) == [WalletConnectionFixtures.contractId])
        #expect(ops.connectWalletCallCount == 1)
        #expect(ops.lastConnectOptions?.prompt == true)
        #expect(deps.log.entries.contains { $0.level == .success && $0.message == "Restored from saved session." })
        let row = WalletStatusCredentialRow(credentialId: deps.state.credentialId)
        #expect(row.label == "Credential ID:")
        #expect(row.value == WalletConnectionFixtures.credentialId)
        #expect(row.note == nil)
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
            _ = try await deps.flow.connectWithPasskey()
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

        let result = try await deps.flow.connectWithPasskey()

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

        let result = try await deps.flow.connectWithPasskey()

        #expect(result == nil)
        WalletConnectionFixtures.expectDisconnected(deps.state)
    }

    @Test("Connect with Passkey: a nil result returns nil, no state change")
    @MainActor
    func passkeyConnectReturnsNil() async throws {
        let ops = MockConnectionOperations()
        ops.connectWalletResult = nil
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let result = try await deps.flow.connectWithPasskey()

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
            _ = try await deps.flow.connectWithPasskey()
        }

        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(!deps.log.entries.contains { $0.level == .error })
    }
}

// ============================================================================
// MARK: - Open Wallet by Address
// ============================================================================

@Suite("WalletConnectionFlow: Open Wallet by Address")
struct WalletConnectionOpenByAddressTests {

    @Test("Opens the contract without a credential, refreshes balances, and logs one line naming it")
    @MainActor
    func opensWithoutCredential() async throws {
        let ops = MockConnectionOperations()
        ops.connectionAfterConnect = WalletConnectionFixtures.connection(credentialId: nil)
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        ops.events = MainScreenFlow.kitEventListener(activityLog: deps.log, cleanups: deps.state.credentialCleanups)

        let opened = try await deps.flow.openWalletByAddress(contractAddress: WalletConnectionFixtures.contractId)

        #expect(opened == WalletConnectionFixtures.contractId)
        #expect(ops.lastConnectToContractId == WalletConnectionFixtures.contractId)
        #expect(ops.connectWalletCallCount == 0)
        #expect(deps.state.isConnected)
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.credentialId == nil)
        #expect(deps.state.xlmBalance == "100.0")
        let row = WalletStatusCredentialRow(credentialId: deps.state.credentialId)
        #expect(row.label == "Passkey:")
        #expect(row.value == "none, opened by address")
        #expect(row.note == "Opened by its address and not verified. Check the address. " +
            "Every action asks for its signers.")
        let address = truncateAddress(WalletConnectionFixtures.contractId)
        #expect(await eventually { deps.log.entries.contains { $0.message.contains(address) } })
        #expect(deps.log.entries.filter { $0.message.contains(address) }.map(\.message) == [
            "Connected headlessly to \(address)"
        ])
    }

    @Test("A refused contract propagates the error and keeps the previous connection")
    @MainActor
    func refusalPropagates() async {
        let refusal = SmartAccountWalletException.CodeNotAccepted(message: "refused build")
        let ops = MockConnectionOperations()
        ops.connectToContractError = refusal
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        let thrown = await #expect(throws: SmartAccountWalletException.CodeNotAccepted.self) {
            _ = try await deps.flow.openWalletByAddress(contractAddress: WalletConnectionFixtures.contractId2)
        }

        #expect(thrown === refusal)
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.credentialId == WalletConnectionFixtures.credentialId)
        #expect(deps.balances.reads.isEmpty)
    }
}

// ============================================================================
// MARK: - Network error
// ============================================================================

@Suite("WalletConnectionFlow: Network Error")
struct WalletConnectionNetworkErrorTests {

    // Network error during connectWallet — throws
    @Test("connectWallet network error — throws, no state change")
    @MainActor
    func connectWalletNetworkError() async {
        let ops = MockConnectionOperations()
        ops.connectWalletError = MockNetworkConnectionError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await #expect(throws: (any Error).self) {
            _ = try await deps.flow.connectWithPasskey()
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
    @Test("finalizeAmbiguous — connects the supplied credentialId and contract without a prompt")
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
        #expect(ops.lastConnectOptions?.prompt == false, "finalizeAmbiguous must not re-prompt WebAuthn")
        #expect(ops.connectWalletCallCount == 1)
        #expect(ops.lastConnectOptions?.credentialId == WalletConnectionFixtures.credentialId)
        #expect(ops.lastConnectOptions?.contractId == WalletConnectionFixtures.contractId)
    }
}
