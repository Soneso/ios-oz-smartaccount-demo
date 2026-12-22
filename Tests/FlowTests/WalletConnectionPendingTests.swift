// WalletConnectionPendingTests.swift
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
// MARK: - Path D: Pending Deployments
// ============================================================================

@Suite("WalletConnectionFlow: Path D: Pending Deployments")
struct WalletConnectionPendingTests {

    @Test("Retry deploy success: connected, XLM read, DEMO provisioned, progress reported")
    @MainActor
    func retryDeploySuccess() async throws {
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult()
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let balances = FakeBalanceFetcher()
        balances.balances[WalletCreationFixtures.tokenContractId] = 100_000_000_000
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, tokenService: tokenSvc, balances: balances)
        var progress: [String] = []

        let deployment = try await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.credentialId
        ) { progress.append($0) }

        #expect(deployment == DeploymentResult(
            success: true,
            deploymentConfirmed: true,
            xlmBalance: "100.0",
            demoTokenBalance: "10000.0",
            transactionHash: "abc123txhash",
            error: nil
        ))
        #expect(progress == ["Deploying contract...", "Deploying demo token..."])
        #expect(deps.balances.reads.map(\.contract) == [
            DemoConfig.nativeTokenContract,
            WalletCreationFixtures.tokenContractId
        ])
        #expect(deps.state.xlmBalance == "100.0")
        #expect(deps.state.demoTokenBalance == "10000.0")
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.credentialId == WalletConnectionFixtures.credentialId)
        #expect(ops.deployCallCount == 1)
        #expect(ops.lastDeployCredentialId == WalletConnectionFixtures.credentialId)
        #expect(tokenSvc.lastRecipientContractId == WalletConnectionFixtures.contractId)
    }

    @Test("Retry deploy failure without a new connection: typed failed result, logged once")
    @MainActor
    func retryDeployFails() async throws {
        let ops = MockConnectionOperations()
        ops.deployError = MockNetworkConnectionError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let deployment = try await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.credentialId
        )

        #expect(deployment == DeploymentResult(
            success: false,
            deploymentConfirmed: false,
            xlmBalance: "0.0",
            demoTokenBalance: nil,
            transactionHash: nil,
            error: "Network unreachable: connection timed out."
        ))
        #expect(deps.state.isConnected == false)
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [
            "Deploy failed: Network unreachable: connection timed out."
        ])
    }

    @Test("A failed retry while the same wallet stays connected does not claim a confirmation")
    @MainActor
    func retryFailureWithPreservedConnectionIsNotConfirmed() async throws {
        let ops = MockConnectionOperations()
        ops.deployError = ReferenceError("deployment failed")
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        let deployment = try await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.credentialId
        )

        #expect(!deployment.success)
        #expect(!deployment.deploymentConfirmed)
        #expect(deployment.error == "deployment failed")
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.xlmBalance == "12.0")
    }

    @Test("A failed retry connected to another credential does not claim a confirmation")
    @MainActor
    func retryFailureWithOtherCredentialIsNotConfirmed() async throws {
        let ops = MockConnectionOperations()
        ops.deployError = ReferenceError("deployment failed")
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection(
            contractId: WalletConnectionFixtures.contractId2,
            credentialId: WalletConnectionFixtures.credentialId2
        )
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let deployment = try await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.credentialId
        )

        #expect(!deployment.success)
        #expect(!deployment.deploymentConfirmed)
        #expect(deployment.error == "deployment failed")
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId2)
        #expect(deps.balances.reads.isEmpty)
    }

    @Test("A retry that fails after the new wallet connected reads its balance; a cancelled read propagates")
    @MainActor
    func retryFailureAfterConnectionReadsBalance() async throws {
        let ops = MockConnectionOperations()
        ops.deployError = ReferenceError("deployment failed")
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let tokenSvc = MockDemoTokenService()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, tokenService: tokenSvc)

        let deployment = try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)

        let message = "Deployment confirmed. A later step failed: deployment failed"
        #expect(!deployment.success)
        #expect(deployment.deploymentConfirmed)
        #expect(deployment.error == message)
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [message])
        #expect(deps.state.xlmBalance == "100.0")
        #expect(deps.balances.reads.map(\.account) == [WalletConnectionFixtures.contractId])
        #expect(tokenSvc.callCount == 0)

        ops.connection = .disconnected
        deps.balances.errors[DemoConfig.nativeTokenContract] = CancellationError()
        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)
        }
    }

    @Test("A retry whose funding failed shows the new wallet with its balance and reports the confirmed deployment")
    @MainActor
    func retryWithFailedFundingIsConfirmed() async throws {
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult(
            contractId: WalletConnectionFixtures.contractId2,
            fundingFailure: WalletCreationFixtures.fundingError
        )
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection(
            contractId: WalletConnectionFixtures.contractId2,
            credentialId: WalletConnectionFixtures.credentialId2
        )
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, tokenService: tokenSvc)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        let deployment = try await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.credentialId2
        )

        let message = WalletCreationFixtures.fundingFailedMessage
        #expect(deployment == DeploymentResult(
            success: false,
            deploymentConfirmed: true,
            xlmBalance: "0.0",
            demoTokenBalance: nil,
            transactionHash: nil,
            error: message
        ))
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [message])
        #expect(!deps.log.entries.contains { $0.message.hasPrefix("Contract deployed successfully") })
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId2)
        #expect(deps.state.credentialId == WalletConnectionFixtures.credentialId2)
        #expect(deps.state.xlmBalance == "100.0")
        #expect(deps.state.pendingRequestCount == 0)
        #expect(deps.balances.reads.map(\.contract) == [DemoConfig.nativeTokenContract])
        #expect(deps.balances.reads.map(\.account) == [WalletConnectionFixtures.contractId2])
        #expect(tokenSvc.callCount == 0)
    }

    @Test("After a failed funding, a failed balance read is logged and keeps the outcome; a cancelled one propagates")
    @MainActor
    func balanceReadFailureAfterFailedFunding() async throws {
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult(
            fundingFailure: WalletCreationFixtures.fundingError
        )
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        deps.balances.errors[DemoConfig.nativeTokenContract] = ReferenceError("rpc unavailable")

        let deployment = try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)

        let message = WalletCreationFixtures.fundingFailedMessage
        #expect(deployment.deploymentConfirmed)
        #expect(deployment.error == message)
        #expect(deps.state.xlmBalance == nil)
        // The log lists the newest entry first.
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [
            "Failed to refresh balance: rpc unavailable",
            message
        ])

        deps.balances.errors[DemoConfig.nativeTokenContract] = CancellationError()
        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)
        }
    }

    @Test("A failed initial XLM read after the deployment reports the confirmed deployment, without a mint")
    @MainActor
    func initialBalanceFailureIsConfirmedDeployment() async throws {
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult()
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let balances = FakeBalanceFetcher()
        balances.errors[DemoConfig.nativeTokenContract] = ReferenceError("rpc unavailable")
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, tokenService: tokenSvc, balances: balances)

        let deployment = try await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.credentialId
        )

        let message = "Deployment confirmed. A later step failed: rpc unavailable"
        #expect(!deployment.success)
        #expect(deployment.deploymentConfirmed)
        #expect(deployment.error == message)
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [message])
        #expect(balances.reads.map(\.account) == [WalletConnectionFixtures.contractId])
        #expect(tokenSvc.callCount == 0)
        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
    }

    @Test("A DEMO mint failure after the deployment is logged and leaves the retry successful")
    @MainActor
    func mintFailureKeepsRetrySuccessful() async throws {
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult()
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let tokenSvc = MockDemoTokenService()
        tokenSvc.error = DemoTokenServiceError.mintFailed(reason: "simulated failure")
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, tokenService: tokenSvc)

        let deployment = try await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.credentialId
        )

        #expect(deployment.success)
        #expect(deployment.demoTokenBalance == nil)
        #expect(deps.log.entries.contains { $0.level == .error && $0.message.hasPrefix("DEMO mint failed") })
    }

    @Test("Cancellation after the deployment connected rethrows it with the reconciled state and no result")
    @MainActor
    func cancellationAfterConnectionPropagates() async throws {
        let ops = MockConnectionOperations()
        ops.deployError = CancellationError()
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)
        }

        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(!deps.log.entries.contains { $0.level == .error })
    }

    @Test("Cancellation during the initial XLM read propagates without a mint")
    @MainActor
    func cancellationDuringBalanceReadPropagates() async throws {
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult()
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let balances = FakeBalanceFetcher()
        balances.errors[DemoConfig.nativeTokenContract] = CancellationError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, tokenService: tokenSvc, balances: balances)

        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)
        }

        #expect(tokenSvc.callCount == 0)
        #expect(!deps.log.entries.contains { $0.message.hasPrefix("Deployment confirmed.") })
    }

    @Test("Cancellation during the DEMO mint propagates")
    @MainActor
    func cancellationDuringMintPropagates() async throws {
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult()
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        let tokenSvc = MockDemoTokenService()
        tokenSvc.error = CancellationError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops, tokenService: tokenSvc)

        await #expect(throws: CancellationError.self) {
            _ = try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)
        }

        #expect(tokenSvc.callCount == 1)
        #expect(!deps.log.entries.contains { $0.message.hasPrefix("DEMO mint failed") })
    }

    // Test 11: Delete success: returns true
    @Test("Delete pending credential: returns true, no state mutation")
    @MainActor
    func deletePendingSuccess() async {
        let ops = MockConnectionOperations()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let success = await deps.flow.deletePendingCredential(
            credentialId: WalletConnectionFixtures.credentialId
        )

        #expect(success == true)
        #expect(ops.deleteCallCount == 1)
        #expect(ops.lastDeleteCredentialId == WalletConnectionFixtures.credentialId)
    }

    // Delete failure: returns false
    @Test("Delete pending credential: SDK throws, returns false")
    @MainActor
    func deletePendingFailure() async {
        let ops = MockConnectionOperations()
        ops.deleteError = MockNetworkConnectionError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let success = await deps.flow.deletePendingCredential(
            credentialId: WalletConnectionFixtures.credentialId
        )

        #expect(success == false)
        let hasError = deps.log.entries.contains { $0.level == .error }
        #expect(hasError)
    }

    // Load pending credentials
    @Test("loadPendingCredentials: returns all pending from operations")
    @MainActor
    func loadPendingCredentials() async throws {
        let ops = MockConnectionOperations()
        ops.pendingCredentials = [
            WalletConnectionFixtures.makePendingCredential(credentialId: WalletConnectionFixtures.credentialId),
            WalletConnectionFixtures.makePendingCredential(credentialId: WalletConnectionFixtures.credentialId2)
        ]
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let pending = try await deps.flow.loadPendingCredentials()

        #expect(pending.count == 2)
        #expect(pending[0].credentialId == WalletConnectionFixtures.credentialId)
    }
}

// ============================================================================
// MARK: - Serialization
// ============================================================================

@Suite("WalletConnectionFlow: Serialization")
struct WalletConnectionSerializationTests {

    @Test("A disconnect started during a retry waits until the retry is classified")
    @MainActor
    func disconnectWaitsForRetryClassification() async throws {
        let suspension = TestSuspension()
        let ops = MockConnectionOperations()
        ops.deployResult = WalletConnectionFixtures.makeDeployPendingResult(
            fundingFailure: WalletCreationFixtures.fundingError
        )
        ops.connectionAfterDeploy = WalletConnectionFixtures.connection()
        ops.deploySuspension = suspension
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)

        let retry = Task { @MainActor in
            try await deps.flow.retryPendingDeploy(credentialId: WalletConnectionFixtures.credentialId)
        }
        await suspension.waitUntilReached()
        let disconnect = Task { @MainActor in
            try await deps.mainFlow.disconnect()
        }
        await LockSynchronization.waitForQueuedWaiters(1, on: deps.state.connectionFlowLock)
        #expect(ops.disconnectCallCount == 0)

        suspension.release()
        let deployment = try await retry.value
        try await disconnect.value

        let message = WalletCreationFixtures.fundingFailedMessage
        #expect(!deployment.success)
        #expect(deployment.deploymentConfirmed)
        #expect(deployment.error == message)
        #expect(ops.disconnectCallCount == 1)
        #expect(!deps.state.isConnected)
        // The log lists the newest entry first.
        let messages = deps.log.entries.map(\.message)
        let confirmedIndex = try #require(messages.firstIndex(of: message))
        let disconnectedIndex = try #require(messages.firstIndex(of: "Wallet disconnected."))
        #expect(disconnectedIndex < confirmedIndex)
    }
}
