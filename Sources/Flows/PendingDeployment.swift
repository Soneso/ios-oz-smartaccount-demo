// PendingDeployment.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation

// ============================================================================
// MARK: - Seams
// ============================================================================

/// Reads the balance of `account` on the token contract `contract`, in base units.
public typealias TokenBalanceFetcher = @MainActor (_ contract: String, _ account: String) async throws -> Int128

/// Deploys and funds the pending smart account of a credential.
public typealias PendingDeployCall = @MainActor (_ credentialId: String) async throws -> PendingDeployResult

/// The SDK calls through which `MainScreenFlow` changes the kit connection,
/// and the read that mirrors the connection afterwards.
public struct KitConnectionCalls {

    /// Reads the kit's connection.
    public let readConnection: ConnectionReader

    /// Deploys and funds a pending credential's smart account.
    public let deployPending: PendingDeployCall

    /// Ends the kit session.
    public let disconnect: @MainActor () async throws -> Void

    /// Creates the call set.
    public init(
        readConnection: @escaping ConnectionReader,
        deployPending: @escaping PendingDeployCall,
        disconnect: @escaping @MainActor () async throws -> Void
    ) {
        self.readConnection = readConnection
        self.deployPending = deployPending
        self.disconnect = disconnect
    }
}

// ============================================================================
// MARK: - DeploymentResult
// ============================================================================

/// Outcome of deploying a pending wallet, shared by Deploy Now on the creation
/// result and Retry Deploy under Pending Deployments.
///
/// Three outcomes reach the screen:
/// - Deployed: `success` and `deploymentConfirmed` are `true`.
/// - Confirmed with a later failure: `success` is `false`,
///   `deploymentConfirmed` is `true`, and `error` holds the message that
///   starts with "Deployment confirmed. A later step failed:".
/// - Not deployed: both flags are `false` and `error` holds the failure.
public struct DeploymentResult: Sendable, Equatable {

    /// True when the deployment and the initial XLM balance read succeeded.
    public let success: Bool

    /// True when the network confirmed the deployment and the kit connected to
    /// the deployed wallet.
    public let deploymentConfirmed: Bool

    /// The initial XLM balance; "0.0" when the deployment did not succeed.
    public let xlmBalance: String

    /// The DEMO balance after provisioning, or `nil` when provisioning was
    /// skipped or failed.
    public let demoTokenBalance: String?

    /// The readable DEMO mint failure when the deployment succeeded but the
    /// mint failed; `nil` otherwise.
    public let demoMintError: String?

    /// The deploy transaction hash, present only on success.
    public let transactionHash: String?

    /// The message to display, `nil` on success.
    public let error: String?

    /// Creates a result.
    public init(
        success: Bool,
        deploymentConfirmed: Bool,
        xlmBalance: String,
        demoTokenBalance: String?,
        demoMintError: String? = nil,
        transactionHash: String?,
        error: String?
    ) {
        self.success = success
        self.deploymentConfirmed = deploymentConfirmed
        self.xlmBalance = xlmBalance
        self.demoTokenBalance = demoTokenBalance
        self.demoMintError = demoMintError
        self.transactionHash = transactionHash
        self.error = error
    }
}

// ============================================================================
// MARK: - Confirmed partial failure
// ============================================================================

/// Builds the message for a deployment the network confirmed before a later
/// step failed, and logs it at error level.
///
/// Callers build it once per failure, so the activity log holds one entry and
/// the screen shows the same text.
@MainActor
func deploymentConfirmedMessage(for error: Error, log: ActivityLogState) -> String {
    let message = "Deployment confirmed. A later step failed: \(ActivityLogState.redact(actionableMessage(for: error)))"
    log.error(message)
    return message
}

// ============================================================================
// MARK: - Shared pending deployment
// ============================================================================

extension MainScreenFlow {

    /// Deploys the pending smart account of `credentialId`, reads its XLM
    /// balance and provisions the DEMO token.
    ///
    /// The flow holds the connection flow lock from the pre-call connection
    /// snapshot until provisioning ends. `DemoState` mirrors the kit connection
    /// after the SDK call, whether the call returns or throws.
    ///
    /// A failure of the deployment or of the initial XLM read counts as a
    /// confirmed deployment when the kit is connected to `credentialId` with a
    /// contract other than the one connected before the call. A funding
    /// failure that the deployment returns is a confirmed deployment. When the
    /// SDK call throws or the funding fails after a confirmed deployment, the
    /// balances are refreshed, and a failed read is logged. Provisioning stops at
    /// a failure; a DEMO mint failure is logged and leaves the deployment
    /// successful.
    ///
    /// - Parameters:
    ///   - credentialId: The base64URL credential ID of the pending credential.
    ///   - readConnection: Reads the kit connection.
    ///   - deploy: The SDK deployment call.
    ///   - onProgress: Receives "Deploying contract..." and, when a DEMO token
    ///     service is configured, "Deploying demo token...".
    /// - Returns: The deployment outcome.
    /// - Throws: `CancellationError` when the task is cancelled.
    func runPendingDeployment(
        credentialId: String,
        readConnection: ConnectionReader,
        deploy: () async throws -> PendingDeployResult,
        onProgress: (String) -> Void
    ) async throws -> DeploymentResult {
        try await demoState.connectionFlowLock.withLock {
            let previousContract = readConnection().contractId
            activityLog.info(
                "Deploying pending contract for credential \(ActivityLogState.redactCredentialId(credentialId))..."
            )
            onProgress("Deploying contract...")

            let deployment: PendingDeployResult
            do {
                deployment = try await demoState.reconcilingConnection(read: readConnection, deploy)
            } catch let error as CancellationError {
                throw error
            } catch {
                return try await refreshingBalances(
                    after: failedDeployment(error, credentialId: credentialId, previousContract: previousContract)
                )
            }
            // The SDK returns a funding failure only after the network
            // confirmed the deployment and the kit connected the wallet.
            if let fundingFailure = deployment.fundingFailure {
                return try await refreshingBalances(after: failedDeployment(fundingFailure, confirmed: true))
            }
            activityLog.success("Contract deployed successfully: \(truncateAddress(deployment.contractId))")

            let xlmBalance: String
            do {
                xlmBalance = try await fetchXlmBalance(for: deployment.contractId)
                demoState.setXlmBalance(xlmBalance)
            } catch let error as CancellationError {
                throw error
            } catch {
                return failedDeployment(error, credentialId: credentialId, previousContract: previousContract)
            }
            return try await provisionedDeployment(deployment, xlmBalance: xlmBalance, onProgress: onProgress)
        }
    }

    /// Provisions the DEMO token to the deployed and funded wallet and builds
    /// the successful result.
    ///
    /// - Throws: `CancellationError` only; a mint failure is logged.
    private func provisionedDeployment(
        _ deployment: PendingDeployResult,
        xlmBalance: String,
        onProgress: (String) -> Void
    ) async throws -> DeploymentResult {
        let provisioning = try await provisionDeployedWallet(deployment.contractId, onProgress: onProgress)
        return DeploymentResult(
            success: true,
            deploymentConfirmed: true,
            xlmBalance: xlmBalance,
            demoTokenBalance: provisioning.balance,
            demoMintError: provisioning.mintError,
            transactionHash: deployment.transactionHash,
            error: nil
        )
    }

    /// Provisions the DEMO token to a deployed wallet when a DEMO token service
    /// is configured, then reads the DEMO balance; the XLM balance was read
    /// right after the deployment.
    ///
    /// - Returns: The DEMO balance and the mint failure; both `nil` when
    ///   provisioning was skipped.
    /// - Throws: `CancellationError` only; a mint failure is logged.
    private func provisionDeployedWallet(
        _ contractId: String,
        onProgress: (String) -> Void
    ) async throws -> DemoTokenProvisioning {
        guard let demoTokenService else { return DemoTokenProvisioning() }
        onProgress("Deploying demo token...")
        return try await provisionDemoTokens(
            service: demoTokenService,
            demoState: demoState,
            activityLog: activityLog,
            onRefreshBalances: { try await self.updateDemoTokenBalance() },
            recipientContractId: contractId
        )
    }

    /// Refreshes the balances when `failure` is a confirmed deployment, and returns `failure`.
    ///
    /// - Throws: `CancellationError` only; a failed read is logged.
    private func refreshingBalances(after failure: DeploymentResult) async throws -> DeploymentResult {
        if failure.deploymentConfirmed {
            try await updateBalances()
        }
        return failure
    }

    /// Classifies a failed deployment against the reconciled `DemoState` and
    /// logs it once.
    private func failedDeployment(
        _ error: Error,
        credentialId: String,
        previousContract: String?
    ) -> DeploymentResult {
        let confirmed = demoState.credentialId == credentialId
            && demoState.contractId != nil
            && demoState.contractId != previousContract
        return failedDeployment(error, confirmed: confirmed)
    }

    /// Builds the result of a failed deployment, confirmed or not, and logs it once.
    private func failedDeployment(_ error: Error, confirmed: Bool) -> DeploymentResult {
        let message: String
        if confirmed {
            message = deploymentConfirmedMessage(for: error, log: activityLog)
        } else {
            message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Deploy failed: \(message)")
        }
        return DeploymentResult(
            success: false,
            deploymentConfirmed: confirmed,
            xlmBalance: "0.0",
            demoTokenBalance: nil,
            transactionHash: nil,
            error: message
        )
    }
}
