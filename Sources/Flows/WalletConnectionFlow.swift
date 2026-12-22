// WalletConnectionFlow.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - ConnectionResult
// ============================================================================

/// Result of a passkey connection attempt.
///
/// A successful single-contract connection produces `.connected`. When several
/// addresses derived from the passkey hold a wallet, the result is `.ambiguous`
/// and the caller must present a picker to let the user select the desired
/// contract before calling `finalizeAmbiguous`.
public enum ConnectionResult: Sendable, Equatable {

    /// A single contract was resolved and the session is now active.
    ///
    /// The SDK verified that the contract is deployed and runs an accepted build.
    case connected(
        credentialId: String,
        contractId: String,
        restoredFromSession: Bool
    )

    /// Several derived addresses hold a wallet. The kit holds no new session;
    /// a restored session it refused may have been dropped.
    case ambiguous(credentialId: String, candidates: [String])
}

// ============================================================================
// MARK: - ConnectionSection
// ============================================================================

/// Identifies which section is currently executing a connection attempt.
///
/// Only one section may be active at a time. The screen uses this value to
/// show the spinner on the active button and disable all other section buttons.
public enum ConnectionSection: Sendable, Equatable {
    case passkey
    case address
}

// ============================================================================
// MARK: - ConnectionOperationsType
// ============================================================================

/// Abstraction over the SDK's wallet-operations surface needed by
/// `WalletConnectionFlow`.
///
/// Exists so unit tests can inject a mock without instantiating a real
/// `OZSmartAccountKit`. The protocol exposes only the subset of
/// `OZWalletOperations`, `OZCredentialManager` and `OZStorageAdapter` that the
/// flow requires.
///
/// All SDK types are mapped to demo-layer DTOs (`WalletConnectOptions`,
/// `EarlierWallet`, `PendingDeployResult`, `PendingCredentialInfo`) so conforming
/// mocks do not require `import stellarsdk`.
public protocol ConnectionOperationsType: Sendable {

    /// Attempts to connect to a wallet using the provided options.
    ///
    /// Returns the resolved `ConnectionResult`, or `nil` when no wallet was
    /// found and prompting was disabled.
    func connectWallet(options: WalletConnectOptions) async throws -> ConnectionResult?

    /// The passkey and contract of the SDK's stored session, `nil` without one.
    func getSessionWallet() async throws -> EarlierWallet?

    /// Connects to the contract at `contractId` without a passkey and returns
    /// the connected contract.
    func connectToContract(contractId: String) async throws -> String

    /// Deploys a pending credential whose on-chain contract was never confirmed.
    func deployPendingCredential(
        credentialId: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> PendingDeployResult

    /// Returns all credentials whose contracts have not yet been confirmed.
    func getPendingCredentials() async throws -> [PendingCredentialInfo]

    /// Deletes a credential from local storage.
    func deleteCredential(credentialId: String) async throws
}

extension ConnectionOperationsType {

    /// Deploys a pending credential the way every demo entry point does:
    /// submitted at once and funded with XLM through the native token contract.
    func deployAndFund(credentialId: String) async throws -> PendingDeployResult {
        try await deployPendingCredential(
            credentialId: credentialId,
            autoSubmit: true,
            autoFund: true,
            nativeTokenContract: DemoConfig.nativeTokenContract
        )
    }
}

// ============================================================================
// MARK: - ConnectionOperationsAdapter
// ============================================================================

/// Production adapter that forwards `ConnectionOperationsType` calls to the
/// underlying `OZSmartAccountKit`, mapping SDK types to demo DTOs.
public struct ConnectionOperationsAdapter: ConnectionOperationsType, Sendable {

    private let kit: OZSmartAccountKit

    public init(_ kit: OZSmartAccountKit) {
        self.kit = kit
    }

    public func connectWallet(options: WalletConnectOptions) async throws -> ConnectionResult? {
        let sdkResult = try await kit.walletOperations.connectWallet(options: options.toSDK())
        return sdkResult.map { $0.toConnectionResult() }
    }

    public func getSessionWallet() async throws -> EarlierWallet? {
        try await kit.config.storage.getSession().map {
            EarlierWallet(credentialId: $0.credentialId, contractId: $0.contractId)
        }
    }

    public func connectToContract(contractId: String) async throws -> String {
        try await kit.walletOperations.connectToContract(contractId: contractId).contractId
    }

    public func deployPendingCredential(
        credentialId: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> PendingDeployResult {
        let sdkResult = try await kit.walletOperations.deployPendingCredential(
            credentialId: credentialId,
            autoSubmit: autoSubmit,
            autoFund: autoFund,
            nativeTokenContract: nativeTokenContract
        )
        return sdkResult.asPendingDeployResult
    }

    public func getPendingCredentials() async throws -> [PendingCredentialInfo] {
        let sdkCredentials = try await kit.credentialManager.getPendingCredentials()
        return sdkCredentials.asPendingInfo()
    }

    public func deleteCredential(credentialId: String) async throws {
        try await kit.credentialManager.deleteCredential(credentialId: credentialId)
    }
}

// ============================================================================
// MARK: - WalletConnectionFlow
// ============================================================================

/// Business logic for the wallet connection screen, the restore at app start and Connect to Your Wallet.
///
/// Implements five connection paths:
/// - Restore at app start: reconnects the saved session without a prompt.
/// - Connect to Your Wallet: connects the wallet from an earlier version of the app.
/// - Connect with Passkey: session restore, else a passkey prompt.
/// - Open Wallet by Address: connects a contract without a passkey.
/// - Pending Deployment actions: retry or delete stored pending credentials.
///
/// All SDK interactions go through `ConnectionOperationsType` so unit tests can
/// inject a mock. The screen reads results from `DemoState` and never calls the
/// SDK directly.
///
/// Every connection-changing call holds `DemoState.connectionFlowLock` and
/// mirrors the kit's connection into `DemoState` when the call returns, throws
/// or is cancelled, before balances are refreshed or results are handled.
///
/// Thread safety:
/// `WalletConnectionFlow` is `@MainActor` because it mutates `DemoState` and
/// `ActivityLogState`, both of which have `@Published` properties.
@MainActor
public final class WalletConnectionFlow {

    // -------------------------------------------------------------------------
    // MARK: - Dependencies
    // -------------------------------------------------------------------------

    private let demoState: DemoState
    private let activityLog: ActivityLogState
    private let operations: any ConnectionOperationsType
    private let mainScreenFlow: MainScreenFlow
    private let readConnection: ConnectionReader

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    /// Creates a flow bound to the provided state, log, and operations.
    ///
    /// - Parameters:
    ///   - demoState: The shared observable demo state.
    ///   - activityLog: The shared activity log.
    ///   - operations: SDK operations adapter (or a mock for tests).
    ///   - mainScreenFlow: The main screen flow that refreshes balances after a
    ///     connection and runs the shared pending deployment.
    ///   - readConnection: Reads the kit's connection after each connection-changing
    ///     call. `nil` reads the kit held by `demoState`; tests pass a fake kit's
    ///     connection.
    public init(
        demoState: DemoState,
        activityLog: ActivityLogState,
        operations: any ConnectionOperationsType,
        mainScreenFlow: MainScreenFlow,
        readConnection: ConnectionReader? = nil
    ) {
        self.demoState = demoState
        self.activityLog = activityLog
        self.operations = operations
        self.mainScreenFlow = mainScreenFlow
        self.readConnection = readConnection ?? { demoState.readKitConnection() }
    }

    // -------------------------------------------------------------------------
    // MARK: - Restore at app start
    // -------------------------------------------------------------------------

    /// Reconnects the saved session without a passkey prompt.
    ///
    /// Sets ``DemoState/isRestoringSession`` before it returns and clears it when
    /// the restore ends. The restore runs in a task of its own, so leaving the
    /// screen that started it does not cancel it. A restored wallet is shown with
    /// its balances; without a session nothing is logged; an error is logged
    /// once and leaves the app disconnected.
    ///
    /// When the restore returns nil and a session stays stored, its wallet is saved
    /// in ``DemoState/earlierWalletStore``; a failed read of the session logs its own
    /// line. A restore that throws saves nothing. The saved wallet is then published
    /// as ``DemoState/earlierWallet``, however the restore ended.
    @discardableResult
    public func restoreSavedSession() -> Task<Void, Never> {
        demoState.setRestoringSession(true)
        return Task {
            defer { demoState.setRestoringSession(false) }
            do {
                let restored = try await connect(options: WalletConnectOptions()) {}
                if restored == nil {
                    await saveSessionWallet()
                }
            } catch {
                activityLog.error("Session restore failed: \(ActivityLogState.redact(actionableMessage(for: error)))")
            }
            demoState.setEarlierWallet(demoState.earlierWalletStore?.load())
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Connect with Passkey
    // -------------------------------------------------------------------------

    /// Restores a saved session if available, otherwise prompts for a passkey and
    /// connects the wallet it created or the wallet this device approved it for.
    ///
    /// - Returns: `ConnectionResult.connected` or `.ambiguous`, or `nil` when
    ///   no wallet was found despite prompting.
    /// - Throws: Any error thrown by the SDK. Check `isUserCancellation(_:)` to
    ///   distinguish user-initiated cancellations from hard errors.
    public func connectWithPasskey() async throws -> ConnectionResult? {
        try await connect(options: WalletConnectOptions(prompt: true)) {
            activityLog.info("No wallet session found.")
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Open Wallet by Address
    // -------------------------------------------------------------------------

    /// Connects to the contract at `contractAddress` without a passkey, then
    /// refreshes its balances.
    ///
    /// The SDK checks only that a contract with accepted code exists there; every
    /// action afterwards signs through the signers chosen in the signer picker.
    /// The kit's event listener logs the connection.
    ///
    /// - Parameter contractAddress: The C-address of the smart account contract.
    /// - Returns: The connected contract.
    /// - Throws: Any SDK error; `DemoState` is reconciled first.
    public func openWalletByAddress(contractAddress: String) async throws -> String {
        try await demoState.connectionFlowLock.withLock {
            let contractId = try await demoState.reconcilingConnection(read: readConnection) {
                try await operations.connectToContract(contractId: contractAddress)
            }
            try await mainScreenFlow.updateBalances()
            return contractId
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Finalize Ambiguous
    // -------------------------------------------------------------------------

    /// Connects to a wallet whose credential ID and contract address are already
    /// known: the choice in the `ContractPickerSheet` after an `.ambiguous`
    /// result, or the wallet from an earlier version of the app.
    ///
    /// The SDK prompts for the passkey unless this device has already approved
    /// it for the wallet.
    ///
    /// - Parameters:
    ///   - credentialId: The Base64URL credential ID of the wallet's passkey.
    ///   - contractAddress: The C-address of the wallet.
    /// - Returns: `ConnectionResult.connected` on success, or `nil` on failure.
    /// - Throws: Any SDK error.
    public func finalizeAmbiguous(
        credentialId: String,
        contractAddress: String
    ) async throws -> ConnectionResult? {
        activityLog.info("Connecting to contract: \(truncateAddress(contractAddress))...")
        let options = WalletConnectOptions(credentialId: credentialId, contractId: contractAddress)
        return try await connect(options: options) {
            activityLog.error("Failed to connect to contract.")
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Connect to Your Wallet
    // -------------------------------------------------------------------------

    func connectEarlierWallet() async throws -> ConnectionResult? {
        guard let wallet = demoState.earlierWallet else { return nil }
        return try await finalizeAmbiguous(credentialId: wallet.credentialId, contractAddress: wallet.contractId)
    }

    // -------------------------------------------------------------------------
    // MARK: - Retry Pending Deploy
    // -------------------------------------------------------------------------

    /// Retries an on-chain deployment for a stored pending credential.
    ///
    /// A pending credential exists when a wallet creation registered the passkey
    /// but the deployment did not complete. Runs the deployment shared with the
    /// creation result card through `MainScreenFlow`, so both entry points
    /// reconcile, classify and provision identically.
    ///
    /// - Parameters:
    ///   - credentialId: The Base64URL credential ID to deploy.
    ///   - onProgress: Receives "Deploying contract..." before the deployment and
    ///     "Deploying demo token..." before the DEMO token is provisioned.
    /// - Returns: The deployment outcome; a confirmed deployment with a later
    ///   failure has `deploymentConfirmed` set and `success` unset.
    /// - Throws: The kit-not-initialized error when no kit exists, and
    ///   `CancellationError` when the task is cancelled; `DemoState` is
    ///   reconciled first.
    public func retryPendingDeploy(
        credentialId: String,
        onProgress: (String) -> Void = { _ in }
    ) async throws -> DeploymentResult {
        // NilConnectionOperations stands in for a missing kit: no deployment
        // runs, so there is no outcome to classify.
        if operations is NilConnectionOperations {
            throw PlainError.kitNotInitialized
        }
        return try await mainScreenFlow.runPendingDeployment(
            credentialId: credentialId,
            readConnection: readConnection,
            deploy: { try await operations.deployAndFund(credentialId: credentialId) },
            onProgress: onProgress
        )
    }

    // -------------------------------------------------------------------------
    // MARK: - Pending Credentials
    // -------------------------------------------------------------------------

    /// Loads the list of credentials whose contracts have not yet been confirmed.
    ///
    /// - Returns: An array of `PendingCredentialInfo` objects. Empty when none exist.
    /// - Throws: Any SDK storage error.
    public func loadPendingCredentials() async throws -> [PendingCredentialInfo] {
        try await operations.getPendingCredentials()
    }

    /// Deletes a pending credential from local storage.
    ///
    /// - Parameter credentialId: The Base64URL credential ID to delete.
    /// - Returns: `true` on success; `false` if the operation failed.
    @discardableResult
    public func deletePendingCredential(credentialId: String) async -> Bool {
        let safeCredId = ActivityLogState.redactCredentialId(credentialId)
        do {
            try await operations.deleteCredential(credentialId: credentialId)
            activityLog.info("Deleted pending credential \(safeCredId).")
            return true
        } catch {
            if isUserCancellation(error) {
                activityLog.info("Delete cancelled.")
                return false
            }
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Delete failed: \(message)")
            return false
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Private: result handling
    // -------------------------------------------------------------------------

    /// Runs one `connectWallet` call under the connection lock.
    ///
    /// Mirrors the kit's connection before handling the result, so a session the
    /// SDK dropped (for example a restored wallet whose code it refused) is
    /// reflected also when the call returns `nil`, `.ambiguous` or throws.
    private func connect(
        options: WalletConnectOptions,
        onNoResult: () -> Void
    ) async throws -> ConnectionResult? {
        try await demoState.connectionFlowLock.withLock {
            let result = try await demoState.reconcilingConnection(read: readConnection) {
                try await operations.connectWallet(options: options)
            }
            switch result {
            case .connected(_, let contractId, let restoredFromSession):
                removeEarlierWallet(connectedTo: contractId)
                if restoredFromSession {
                    activityLog.success("Restored from saved session.")
                } else {
                    activityLog.success("Connected to contract: \(truncateAddress(contractId))")
                }
                try await mainScreenFlow.updateBalances()
            case .ambiguous:
                activityLog.info("Multiple wallets found for this passkey. Please pick one.")
            case nil:
                onNoResult()
            }
            return result
        }
    }

    private func saveSessionWallet() async {
        guard let store = demoState.earlierWalletStore else { return }
        do {
            if let wallet = try await operations.getSessionWallet() {
                store.save(wallet)
            }
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Failed to read the saved session: \(message)")
        }
    }

    private func removeEarlierWallet(connectedTo contractId: String) {
        guard let store = demoState.earlierWalletStore, store.load()?.contractId == contractId else { return }
        store.remove()
        demoState.setEarlierWallet(nil)
    }
}

// ============================================================================
// MARK: - NilConnectionOperations
// ============================================================================

/// No-op operations used when no kit is initialized.
///
/// All methods immediately throw so the flow never reaches SDK calls when no kit
/// is available. Screens already disable buttons when `demoState.kit == nil`;
/// this type acts as a safe sentinel so `WalletConnectionFlow` always has a
/// concrete `ConnectionOperationsType` without an optional.
struct NilConnectionOperations: ConnectionOperationsType {

    func connectWallet(options: WalletConnectOptions) async throws -> ConnectionResult? {
        throw PlainError.kitNotInitialized
    }

    func getSessionWallet() async throws -> EarlierWallet? {
        throw PlainError.kitNotInitialized
    }

    func connectToContract(contractId: String) async throws -> String {
        throw PlainError.kitNotInitialized
    }

    func deployPendingCredential(
        credentialId: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> PendingDeployResult {
        throw PlainError.kitNotInitialized
    }

    func getPendingCredentials() async throws -> [PendingCredentialInfo] { [] }

    func deleteCredential(credentialId: String) async throws {
        throw PlainError.kitNotInitialized
    }
}
