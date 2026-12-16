// DemoStateTests.swift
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
// MARK: - DemoStateTests
// ============================================================================

/// Verifies how `DemoState` mirrors the kit connection and which wallet values
/// it keeps or clears when the connection changes.
@Suite("DemoState: connection mirror")
@MainActor
struct DemoStateTests {

    private static let contractX = "CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC"
    private static let contractY = "CAW2Z46INPO5VIJEILMYSSEOLBVJIIII5GOE3TN5EUURSRM2FJCF7AJ6"
    private static let credentialX = "Y3JlZGVudGlhbC14"
    private static let credentialY = "Y3JlZGVudGlhbC15"

    /// A state connected to X with balances and a pending-request count.
    private func connectedWithBalances() -> DemoState {
        let state = DemoState()
        state.applyConnection(contractId: Self.contractX, credentialId: Self.credentialX)
        state.setXlmBalance("12.0")
        state.setDemoTokenBalance("34.0")
        state.setPendingRequestCount(5)
        return state
    }

    private func expectWalletValuesCleared(_ state: DemoState) {
        #expect(state.xlmBalance == nil)
        #expect(state.demoTokenBalance == nil)
        #expect(state.pendingRequestCount == 0)
    }

    private func expectDisconnected(_ state: DemoState) {
        #expect(!state.isConnected)
        #expect(state.contractId == nil)
        #expect(state.credentialId == nil)
        expectWalletValuesCleared(state)
    }

    // -------------------------------------------------------------------------
    // MARK: - applyConnection
    // -------------------------------------------------------------------------

    @Test("A new state holds Create Wallet and Connect Wallet until the start settled")
    func newStateHoldsEntries() {
        #expect(DemoState().isRestoringSession)
    }

    @Test("Applying a connection stores the contract and the credential")
    func applyStoresBothIds() {
        let state = DemoState()
        state.applyConnection(contractId: Self.contractX, credentialId: Self.credentialX)
        #expect(state.isConnected)
        #expect(state.contractId == Self.contractX)
        #expect(state.credentialId == Self.credentialX)
    }

    @Test("A headless connection is connected without a credential")
    func headlessConnectionHasNoCredential() {
        let state = DemoState()
        state.applyConnection(contractId: Self.contractX, credentialId: nil)
        #expect(state.isConnected)
        #expect(state.contractId == Self.contractX)
        #expect(state.credentialId == nil)
    }

    @Test("A missing contract disconnects and drops a credential")
    func missingContractDisconnects() {
        let state = connectedWithBalances()
        state.applyConnection(contractId: nil, credentialId: Self.credentialY)
        expectDisconnected(state)
    }

    @Test("Disconnecting clears the wallet values")
    func disconnectClearsWalletValues() {
        let state = connectedWithBalances()
        state.applyConnection(.disconnected)
        expectDisconnected(state)
    }

    @Test("Changing the contract clears the wallet values")
    func changingContractClearsWalletValues() {
        let state = connectedWithBalances()
        state.applyConnection(contractId: Self.contractY, credentialId: Self.credentialY)
        #expect(state.contractId == Self.contractY)
        #expect(state.credentialId == Self.credentialY)
        expectWalletValuesCleared(state)
    }

    @Test("The same contract keeps the wallet values when the credential changes")
    func sameContractKeepsWalletValues() {
        let state = connectedWithBalances()
        state.applyConnection(contractId: Self.contractX, credentialId: Self.credentialY)
        #expect(state.contractId == Self.contractX)
        #expect(state.credentialId == Self.credentialY)
        #expect(state.xlmBalance == "12.0")
        #expect(state.demoTokenBalance == "34.0")
        #expect(state.pendingRequestCount == 5)
    }

    @Test("The DEMO token contract and confirmed approval hashes outlive a disconnect")
    func disconnectKeepsTokenContractAndApprovalHashes() {
        let state = connectedWithBalances()
        state.setDemoTokenContractId(Self.contractY)
        state.recordConfirmedApprovalHash(requestId: "request-1", hash: "abc123")
        state.applyConnection(.disconnected)
        #expect(state.demoTokenContractId == Self.contractY)
        #expect(state.confirmedApprovalHash(requestId: "request-1") == "abc123")
    }

    // -------------------------------------------------------------------------
    // MARK: - reconcilingConnection
    // -------------------------------------------------------------------------

    @Test("Reconciliation mirrors the connection after the call returns")
    func reconcilesAfterReturn() async throws {
        let state = connectedWithBalances()
        var connection = KitConnection(contractId: Self.contractX, credentialId: Self.credentialX)
        let value = try await state.reconcilingConnection(read: { connection }, {
            connection = KitConnection(contractId: Self.contractY, credentialId: Self.credentialY)
            return 42
        })
        #expect(value == 42)
        #expect(state.contractId == Self.contractY)
        #expect(state.credentialId == Self.credentialY)
        expectWalletValuesCleared(state)
    }

    @Test("Reconciliation mirrors the connection after the call throws and rethrows the same error")
    func reconcilesAfterThrow() async {
        let state = connectedWithBalances()
        var connection = KitConnection(contractId: Self.contractX, credentialId: Self.credentialX)
        let error = ReferenceError("connect failed")
        let thrown = await #expect(throws: ReferenceError.self) {
            try await state.reconcilingConnection(read: { connection }, {
                connection = .disconnected
                throw error
            })
        }
        #expect(thrown === error)
        expectDisconnected(state)
    }

    // -------------------------------------------------------------------------
    // MARK: - syncConnection
    // -------------------------------------------------------------------------

    @Test("Synchronizing without a kit disconnects")
    func syncWithoutKitDisconnects() {
        let state = connectedWithBalances()
        state.syncConnection()
        expectDisconnected(state)
    }

    @Test("Synchronizing with a kit that never connected disconnects")
    func syncWithUnconnectedKitDisconnects() async throws {
        let config = try MainScreenFlow.makeKitConfig(
            webAuthnProvider: nil,
            storage: OZInMemoryStorageAdapter(),
            walletAdapter: nil,
            ed25519Adapter: nil
        )
        let kit = OZSmartAccountKit.create(config: config)
        let state = connectedWithBalances()
        state.setKit(kit)
        state.syncConnection()
        expectDisconnected(state)
        await kit.close()
    }
}
