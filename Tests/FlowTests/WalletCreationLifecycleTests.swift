// WalletCreationLifecycleTests.swift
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
// MARK: - WalletCreationFlowTests: Connection lifecycle
// ============================================================================

@Suite("WalletCreationFlow: Connection lifecycle")
struct WalletCreationFlowConnectionTests {

    @Test("Build-only creation while connected keeps that connection, its balances and badge")
    @MainActor
    func buildOnlyCreationPreservesConnection() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(deployed: false)
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops, tokenService: tokenSvc)
        WalletCreationFixtures.connectPreviousWallet(ops: ops, state: deps.state)

        let result = try await deps.flow.createWallet(username: "New User", autoSubmit: false)

        WalletCreationFixtures.expectPreviousWallet(deps.state)
        #expect(result.outcome == .pending)
        #expect(result.contractAddress == WalletCreationFixtures.defaultContractId)
        #expect(result.xlmBalance == nil)
        #expect(result.demoTokenBalance == nil)
        #expect(result.transactionHash == nil)
        #expect(deps.balances.reads.isEmpty)
        #expect(tokenSvc.callCount == 0)
    }

    @Test("A failed creation keeps the previous connection and rethrows the original error")
    @MainActor
    func failedCreationPreservesConnection() async throws {
        let failure = ReferenceError("creation failed")
        let ops = MockWalletOperations()
        ops.error = failure
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)
        WalletCreationFixtures.connectPreviousWallet(ops: ops, state: deps.state)

        let thrown = await #expect(throws: ReferenceError.self) {
            _ = try await deps.flow.createWallet(username: "User", autoSubmit: true)
        }

        #expect(thrown === failure)
        WalletCreationFixtures.expectPreviousWallet(deps.state)
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [
            "Wallet creation failed: creation failed"
        ])
    }

    @Test("A creation whose funding failed shows the new wallet with its balance and returns the confirmed outcome")
    @MainActor
    func creationWithFailedFundingIsConfirmed() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(
            fundResult: OZFundWalletResult(success: false, error: WalletCreationFixtures.fundingError)
        )
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops, tokenService: tokenSvc)
        WalletCreationFixtures.connectPreviousWallet(ops: ops, state: deps.state)

        let result = try await deps.flow.createWallet(username: "New User", autoSubmit: true)

        let message = WalletCreationFixtures.fundingFailedMessage
        #expect(result == WalletCreationResult(
            contractAddress: WalletCreationFixtures.defaultContractId,
            credentialId: WalletCreationFixtures.defaultCredentialId,
            isDeployed: false,
            xlmBalance: "0.0",
            demoTokenBalance: nil,
            transactionHash: nil,
            laterStepError: message
        ))
        #expect(result.outcome == .confirmedWithLaterFailure(message: message))
        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
        #expect(deps.state.credentialId == WalletCreationFixtures.defaultCredentialId)
        #expect(deps.state.xlmBalance == "100.0")
        #expect(deps.state.demoTokenBalance == nil)
        #expect(deps.state.pendingRequestCount == 0)
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [message])
        #expect(!deps.log.entries.contains { $0.message.hasPrefix("Wallet created and deployed") })
        #expect(deps.balances.reads.map(\.contract) == [DemoConfig.nativeTokenContract])
        #expect(deps.balances.reads.map(\.account) == [WalletCreationFixtures.defaultContractId])
        #expect(tokenSvc.callCount == 0)
    }

    @Test("After a failed funding, a failed balance read is logged and keeps the outcome; a cancelled one propagates")
    @MainActor
    func balanceReadFailureAfterFailedFunding() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(
            fundResult: OZFundWalletResult(success: false, error: WalletCreationFixtures.fundingError)
        )
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)
        deps.balances.errors[DemoConfig.nativeTokenContract] = ReferenceError("rpc unavailable")

        let result = try await deps.flow.createWallet(username: "User", autoSubmit: true)

        let message = WalletCreationFixtures.fundingFailedMessage
        #expect(result.outcome == .confirmedWithLaterFailure(message: message))
        #expect(deps.state.xlmBalance == nil)
        // The log lists the newest entry first.
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [
            "Failed to refresh balance: rpc unavailable",
            message
        ])

        deps.balances.errors[DemoConfig.nativeTokenContract] = CancellationError()
        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.createWallet(username: "User", autoSubmit: true)
        }
    }

    @Test("A new contract without a credential does not count as a confirmed creation")
    @MainActor
    func connectionWithoutCredentialIsNotConfirmation() async throws {
        let failure = ReferenceError("creation failed")
        let ops = MockWalletOperations()
        ops.error = failure
        ops.connectionAfterCall = KitConnection(contractId: WalletCreationFixtures.defaultContractId, credentialId: nil)
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let thrown = await #expect(throws: ReferenceError.self) {
            _ = try await deps.flow.createWallet(username: "User", autoSubmit: true)
        }

        #expect(thrown === failure)
        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
        #expect(deps.state.credentialId == nil)
        #expect(!deps.log.entries.contains { $0.message.hasPrefix("Deployment confirmed.") })
        #expect(deps.balances.reads.isEmpty)
    }

    @Test("Cancellation after the kit connected rethrows it with the reconciled state and no result")
    @MainActor
    func cancellationAfterConnectionPropagates() async throws {
        let ops = MockWalletOperations()
        ops.error = CancellationError()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.createWallet(username: "User", autoSubmit: true)
        }

        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
        #expect(deps.state.credentialId == WalletCreationFixtures.defaultCredentialId)
        #expect(!deps.log.entries.contains { $0.message.hasPrefix("Deployment confirmed.") })
        #expect(!deps.log.entries.contains { $0.level == .error })
    }

    @Test("Cancellation during the balance refresh stops the creation before the mint")
    @MainActor
    func cancellationDuringRefreshPropagates() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let balances = FakeBalanceFetcher()
        balances.errors[DemoConfig.nativeTokenContract] = CancellationError()
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let deps = WalletCreationFixtures.makeFlowWithDeps(
            walletOps: ops,
            tokenService: tokenSvc,
            balances: balances
        )

        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.createWallet(username: "User", autoSubmit: true)
        }

        #expect(tokenSvc.callCount == 0)
        #expect(!deps.log.entries.contains { $0.level == .error })
    }

    @Test("Cancellation during the DEMO mint propagates")
    @MainActor
    func cancellationDuringMintPropagates() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let tokenSvc = MockDemoTokenService()
        tokenSvc.error = CancellationError()
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops, tokenService: tokenSvc)

        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.createWallet(username: "User", autoSubmit: true)
        }

        #expect(tokenSvc.callCount == 1)
        #expect(!deps.log.entries.contains { $0.message.hasPrefix("DEMO mint failed") })
    }
}
