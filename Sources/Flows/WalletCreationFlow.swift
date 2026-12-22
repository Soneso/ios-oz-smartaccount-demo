// WalletCreationFlow.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - WalletCreationResult
// ============================================================================

/// Outcome of a wallet creation attempt that did not throw.
///
/// See ``outcome`` for the three cases the creation screen renders.
public struct WalletCreationResult: Sendable, Equatable {

    /// Smart account contract address (`C…` strkey); derived from the
    /// credential while deployment is pending.
    public let contractAddress: String

    /// Base64URL-encoded WebAuthn credential identifier.
    public let credentialId: String

    /// `true` only for an ordinary deployed success: the SDK returned the
    /// deploy transaction hash, or a later deployment of this result succeeded.
    public let isDeployed: Bool

    /// XLM balance display string after deployment; `nil` while deployment is
    /// pending or when the balance read failed.
    public let xlmBalance: String?

    /// DEMO token balance display string after the mint step, or `nil` when no
    /// DEMO contract was reached (no mint, or mint failed non-fatally).
    public let demoTokenBalance: String?

    /// The readable DEMO mint failure, starting with `DEMO mint failed:`, when
    /// the wallet deployed but the mint failed; `nil` otherwise.
    public let demoMintError: String?

    /// On-chain transaction hash of the deploy transaction; `nil` while
    /// deployment is pending and after a confirmed deployment whose later step
    /// failed.
    public let transactionHash: String?

    /// `nil` unless the network confirmed the deployment and a later step
    /// failed; holds the message to display.
    public let laterStepError: String?

    /// Creates a result.
    public init(
        contractAddress: String,
        credentialId: String,
        isDeployed: Bool,
        xlmBalance: String?,
        demoTokenBalance: String?,
        demoMintError: String? = nil,
        transactionHash: String?,
        laterStepError: String? = nil
    ) {
        self.contractAddress = contractAddress
        self.credentialId = credentialId
        self.isDeployed = isDeployed
        self.xlmBalance = xlmBalance
        self.demoTokenBalance = demoTokenBalance
        self.demoMintError = demoMintError
        self.transactionHash = transactionHash
        self.laterStepError = laterStepError
    }

    /// The outcome the creation screen renders; a later-step failure takes
    /// precedence over `isDeployed`.
    public var outcome: WalletCreationOutcome {
        if let laterStepError {
            return .confirmedWithLaterFailure(message: laterStepError)
        }
        return isDeployed ? .deployed : .pending
    }
}

/// The three outcomes of a wallet creation, including a later deployment of
/// the same result.
public enum WalletCreationOutcome: Sendable, Equatable {

    /// The wallet is deployed and connected.
    case deployed

    /// The network confirmed the deployment and the kit connected, but a later
    /// step failed; no Deploy action is offered.
    case confirmedWithLaterFailure(message: String)

    /// The passkey is registered and the deployment signed but not submitted;
    /// the wallet is not connected and can be deployed later.
    case pending
}

// ============================================================================
// MARK: - WalletCreationError
// ============================================================================

/// Local errors thrown by `WalletCreationFlow.createWallet(...)` and the
/// creation screen; SDK errors propagate unchanged.
///
/// Each case has an `errorDescription` suitable for display in an error banner
/// or the activity log.
public enum WalletCreationError: Error, Sendable {

    /// The username field failed local validation before any SDK call was made.
    ///
    /// Trigger: username is empty or whitespace-only.
    /// Recovery: user corrects the input and retries.
    case invalidUsername(reason: String)

    /// The demo-layer credential public key format check failed.
    ///
    /// Trigger: the public key returned by the SDK is not a valid 65-byte
    /// uncompressed secp256r1 key with the required 0x04 prefix. This indicates
    /// malformed attestation data or an unexpected key format from the passkey
    /// ceremony.
    /// Recovery: surfaced as an error banner; user may retry.
    case webAuthnKeyFormatInvalid(reason: String)

    /// Creation could not start.
    ///
    /// Trigger: a creation is already in progress, or the screen has no kit.
    /// Recovery: `underlying.errorDescription` is shown; user may retry.
    case creationFailed(underlying: Error)
}

extension WalletCreationError: LocalizedError {

    public var errorDescription: String? {
        switch self {
        case .invalidUsername(let reason):
            return "Invalid username: \(reason)"
        case .webAuthnKeyFormatInvalid(let reason):
            return "Passkey key format invalid: \(reason)"
        case .creationFailed(let underlying):
            return actionableMessage(for: underlying)
        }
    }
}

// ============================================================================
// MARK: - WalletOperationsType
// ============================================================================

/// Abstraction over `OZWalletOperations` used by `WalletCreationFlow`.
///
/// Exists so unit tests can inject a mock without instantiating a real
/// `OZSmartAccountKit`. The protocol exposes only the subset of
/// `OZWalletOperations` that the flow requires.
///
/// Production code passes `kit.walletOperations` through a conforming adapter.
/// Tests inject a `MockWalletOperations` that controls return values and errors.
public protocol WalletOperationsType: Sendable {

    /// Creates a new smart account wallet.
    ///
    /// This is a subset of `OZWalletOperations.createWallet`; the `forceMethod`
    /// parameter is intentionally omitted because the flow always relies on the
    /// kit's default submission method.
    func createWallet(
        userName: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> OZCreateWalletResult
}

// ============================================================================
// MARK: - WalletOperationsAdapter
// ============================================================================

/// Production adapter that forwards `WalletOperationsType` calls to the
/// underlying `OZWalletOperations`.
///
/// The `OZSmartAccountKit`'s `walletOperations` property is `@unchecked
/// Sendable`, and `OZWalletOperations` is `@unchecked Sendable`. The adapter
/// conforms by forwarding unconditionally.
public struct WalletOperationsAdapter: WalletOperationsType, Sendable {

    /// The concrete SDK operations module.
    private let inner: OZWalletOperations

    public init(_ inner: OZWalletOperations) {
        self.inner = inner
    }

    public func createWallet(
        userName: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> OZCreateWalletResult {
        return try await inner.createWallet(
            userName: userName,
            autoSubmit: autoSubmit,
            autoFund: autoFund,
            nativeTokenContract: nativeTokenContract
        )
    }
}

// ============================================================================
// MARK: - WalletCreationFlow
// ============================================================================

/// Business logic for the wallet creation screen.
///
/// This is the single entry point that the iOS and macOS `WalletCreationScreen`
/// views use for all wallet-creation operations. Views must not call the SDK
/// directly; all SDK interaction is encapsulated here.
///
/// Thread Safety:
/// `WalletCreationFlow` is `@MainActor` because it mutates `DemoState` and
/// `ActivityLogState`, both of which have `@Published` properties. All public
/// methods must be awaited from a `Task` or `.task` modifier.
///
/// Re-entrancy:
/// `createWallet(...)` uses an `isCreating` flag to reject concurrent invocations.
/// Any call that arrives while a creation is already in flight throws
/// `WalletCreationError.creationFailed` immediately. The screen's `LoadingButton`
/// also prevents concurrent taps; the flag is an additional safeguard for
/// callers outside the screen.
///
/// Connection:
/// `DemoState` mirrors the kit connection after the SDK call, whether it
/// returns or throws. Build-only creation (`autoSubmit == false`) registers the
/// passkey and signs the deployment without connecting the new wallet; an
/// existing connection stays. The kit connects only after the network confirms
/// the deployment and the wallet runs an accepted build.
///
/// Failure modes:
/// - Invalid username: caught before any SDK call; never logged as an error.
/// - Confirmed deployment with a later failure, including a funding failure
///   the SDK returns: returned as a result with `laterStepError` instead of thrown.
/// - Credential key format invalid: the public key returned by the SDK failed
///   the secp256r1 uncompressed-format check (`WalletCreationError`).
/// - Any other SDK error, including a passkey cancellation, propagates
///   unchanged; `isUserCancellation(_:)` identifies passkey cancellations.
@MainActor
public final class WalletCreationFlow {

    // -------------------------------------------------------------------------
    // MARK: - Dependencies
    // -------------------------------------------------------------------------

    /// Shared observable demo state mutated when wallet creation succeeds.
    private let demoState: DemoState

    /// Shared append-only activity log.
    private let activityLog: ActivityLogState

    /// Abstraction over the SDK's wallet operations module.
    ///
    /// Injected rather than resolved from `demoState.kit` at call time so that
    /// unit tests can supply a mock without a real kit. In production the flow
    /// is constructed by `WalletCreationScreen` which reads `demoState.kit`
    /// and wraps `walletOperations` in a `WalletOperationsAdapter`.
    private let walletOperations: any WalletOperationsType

    /// DEMO token service used for the post-creation mint step.
    ///
    /// Injected as a protocol type so tests can supply a mock.
    private let demoTokenService: (any DemoTokenServiceType)?

    /// The shared main screen flow used to refresh balances after a successful
    /// wallet creation. Injected so that post-creation balance refresh (XLM and
    /// DEMO) is performed through the canonical refresh path rather than a
    /// separate implementation.
    private let mainScreenFlow: MainScreenFlow?

    /// Reads the kit connection that `DemoState` mirrors after the SDK call.
    private let readConnection: ConnectionReader

    // -------------------------------------------------------------------------
    // MARK: - Re-entrancy guard
    // -------------------------------------------------------------------------

    /// `true` while `createWallet(...)` is executing.
    ///
    /// Prevents a concurrent second invocation from starting a second creation
    /// attempt. The screen's `LoadingButton` already guards against double-tap;
    /// this flag is an additional safeguard for any non-screen caller.
    private var isCreating: Bool = false

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    /// Creates a flow bound to the provided state, log, operations, and optional flows.
    ///
    /// - Parameters:
    ///   - demoState: The shared observable demo state.
    ///   - activityLog: The shared activity log.
    ///   - walletOperations: SDK wallet operations adapter.
    ///   - demoTokenService: Optional DEMO token service for the mint step.
    ///   - mainScreenFlow: Optional shared main screen flow used to refresh
    ///     balances after a deployed creation. When non-nil, its balance refresh
    ///     runs immediately after the wallet is connected, so both the XLM and
    ///     DEMO token balances are populated in `DemoState`.
    ///   - readConnection: Reads the kit connection; `nil` reads the kit held
    ///     by `demoState`.
    public init(
        demoState: DemoState,
        activityLog: ActivityLogState,
        walletOperations: any WalletOperationsType,
        demoTokenService: (any DemoTokenServiceType)? = nil,
        mainScreenFlow: MainScreenFlow? = nil,
        readConnection: ConnectionReader? = nil
    ) {
        self.demoState = demoState
        self.activityLog = activityLog
        self.walletOperations = walletOperations
        self.demoTokenService = demoTokenService
        self.mainScreenFlow = mainScreenFlow
        self.readConnection = readConnection ?? { demoState.readKitConnection() }
    }

    // -------------------------------------------------------------------------
    // MARK: - Public: createWallet
    // -------------------------------------------------------------------------

    /// Creates a new smart account wallet.
    ///
    /// Happy path:
    /// 1. Validates `username` (non-empty, non-whitespace-only).
    /// 2. Under the connection flow lock, calls `walletOperations.createWallet(...)`,
    ///    which triggers the passkey ceremony and, when `autoSubmit == true`,
    ///    deploys and funds the contract. `autoFund` follows `autoSubmit`.
    ///    `DemoState` then mirrors the kit connection.
    /// 3. Runs the demo-layer credential public key format check on the returned
    ///    public key (verifies 65-byte uncompressed secp256r1 format with 0x04
    ///    prefix). The Apple platform authenticator and the SDK independently
    ///    enforce origin/type/crossOrigin and COSE key validity before this
    ///    check runs.
    /// 4. When the SDK returned a deploy transaction hash, refreshes both
    ///    balances and provisions the DEMO token. Refresh and mint failures are
    ///    logged and non-fatal. Build-only creation skips both steps.
    ///
    /// A failure of step 2 or 3 after the kit connected to a new contract is a
    /// confirmed deployment: the result carries the reconciled IDs and
    /// `laterStepError`, and the message is logged once. A funding failure that
    /// the SDK returns is a confirmed deployment too. Of step 4, both run only
    /// the balance refresh.
    ///
    /// - Parameters:
    ///   - username: Display name for the passkey credential. Must be non-empty.
    ///   - autoSubmit: When `true`, the SDK deploys the contract immediately.
    ///     Funding is also applied when `autoSubmit` is `true`.
    ///   - onProgress: Optional closure invoked on the main actor with a short
    ///     status string at long-running transitions. Called at most twice: once
    ///     at the start, and once immediately before the demo token mint step
    ///     (only after a deployment).
    /// - Returns: `WalletCreationResult` describing the created wallet.
    /// - Throws: `WalletCreationError.invalidUsername` before any SDK call,
    ///   `WalletCreationError.creationFailed` when a creation is already in
    ///   progress, `WalletCreationError.webAuthnKeyFormatInvalid` from the key
    ///   check, `CancellationError` when the task is cancelled, and any other
    ///   SDK error unchanged.
    public func createWallet(
        username: String,
        autoSubmit: Bool,
        onProgress: @MainActor (String) -> Void = { _ in }
    ) async throws -> WalletCreationResult {
        guard !isCreating else {
            throw WalletCreationError.creationFailed(
                underlying: PlainError("Wallet creation already in progress.")
            )
        }
        isCreating = true
        defer { isCreating = false }

        onProgress("Creating wallet...")
        let trimmed = try validateUsername(username)
        return try await demoState.connectionFlowLock.withLock {
            let previousContract = readConnection().contractId
            let sdkResult: OZCreateWalletResult
            do {
                sdkResult = try await demoState.reconcilingConnection(read: readConnection) {
                    try await invokeSDK(userName: trimmed, autoSubmit: autoSubmit)
                }
                try performCredentialPublicKeyCheck(publicKey: sdkResult.publicKey)
            } catch let error as CancellationError {
                throw error
            } catch {
                if let confirmed = confirmedCreationResult(after: error, previousContract: previousContract) {
                    try await mainScreenFlow?.updateBalances()
                    return confirmed
                }
                logCreationFailure(error)
                throw error
            }
            return try await completeCreation(sdkResult, onProgress: onProgress)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Private: createWallet substeps
    // -------------------------------------------------------------------------

    /// Validates the username and returns the trimmed value.
    ///
    /// Throws `WalletCreationError.invalidUsername` if empty after trimming.
    private func validateUsername(_ username: String) throws -> String {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WalletCreationError.invalidUsername(reason: "Username must not be empty.")
        }
        return trimmed
    }

    /// Calls the SDK wallet-operations `createWallet`; errors propagate unchanged.
    private func invokeSDK(userName: String, autoSubmit: Bool) async throws -> OZCreateWalletResult {
        let safeName = Self.safeUserNameForLog(userName)
        activityLog.info("Creating wallet for \"\(safeName)\"…")
        // Funding is only meaningful when the contract is deployed immediately.
        let autoFund = autoSubmit
        return try await walletOperations.createWallet(
            userName: userName,
            autoSubmit: autoSubmit,
            autoFund: autoFund,
            nativeTokenContract: autoFund ? DemoConfig.nativeTokenContract : nil
        )
    }

    /// Returns the confirmed-deployment result when the kit connected to a new
    /// contract before `error`, or `nil`.
    private func confirmedCreationResult(after error: Error, previousContract: String?) -> WalletCreationResult? {
        // A preserved older connection does not prove that this creation was confirmed.
        guard let contractId = demoState.contractId,
              let credentialId = demoState.credentialId,
              contractId != previousContract else {
            return nil
        }
        return laterStepFailure(error, contractId: contractId, credentialId: credentialId)
    }

    /// Returns the confirmed outcome when `sdkResult` reports a failed
    /// funding, or `nil`.
    private func fundingFailureResult(_ sdkResult: OZCreateWalletResult) -> WalletCreationResult? {
        // The SDK returns a funding failure only after the network confirmed
        // the deployment and the kit connected the new wallet.
        guard let fundingFailure = sdkResult.fundResult?.failure else { return nil }
        return laterStepFailure(
            fundingFailure,
            contractId: sdkResult.contractId,
            credentialId: sdkResult.credentialId
        )
    }

    /// Returns the result of a confirmed deployment whose later step failed
    /// with `error`, and logs the message once.
    private func laterStepFailure(_ error: Error, contractId: String, credentialId: String) -> WalletCreationResult {
        WalletCreationResult(
            contractAddress: contractId,
            credentialId: credentialId,
            isDeployed: false,
            xlmBalance: "0.0",
            demoTokenBalance: nil,
            transactionHash: nil,
            laterStepError: deploymentConfirmedMessage(for: error, log: activityLog)
        )
    }

    /// Logs an unconfirmed creation failure once, at the severity its kind needs.
    ///
    /// Passkey cancellations are logged at `info` (neutral); all other errors at `error`.
    private func logCreationFailure(_ error: Error) {
        if let keyError = error as? WalletCreationError, case .webAuthnKeyFormatInvalid = keyError {
            activityLog.error("Credential key format check failed: \(keyError.errorDescription ?? "")")
        } else if isUserCancellation(error) {
            activityLog.info("Wallet creation cancelled by user.")
        } else {
            activityLog.error(
                "Wallet creation failed: \(ActivityLogState.redact(actionableMessage(for: error)))"
            )
        }
    }

    /// Logs the created wallet and, after a deployment, refreshes balances and
    /// provisions the DEMO token.
    ///
    /// A funding failure in `sdkResult` returns the confirmed outcome with
    /// `laterStepError` instead, after the balance refresh alone.
    ///
    /// - Throws: `CancellationError` only; refresh and mint failures are logged.
    private func completeCreation(
        _ sdkResult: OZCreateWalletResult,
        onProgress: @MainActor (String) -> Void
    ) async throws -> WalletCreationResult {
        if let fundingFailed = fundingFailureResult(sdkResult) {
            try await mainScreenFlow?.updateBalances()
            return fundingFailed
        }
        let isDeployed = sdkResult.transactionHash != nil
        logCreation(sdkResult: sdkResult, isDeployed: isDeployed)
        guard isDeployed else {
            return WalletCreationResult(
                contractAddress: sdkResult.contractId,
                credentialId: sdkResult.credentialId,
                isDeployed: false,
                xlmBalance: nil,
                demoTokenBalance: nil,
                transactionHash: nil
            )
        }

        let mainFlow = mainScreenFlow
        try await mainFlow?.updateBalances()
        onProgress("Deploying demo token...")
        let provisioning = try await provisionDemoTokens(
            service: demoTokenService,
            demoState: demoState,
            activityLog: activityLog,
            onRefreshBalances: { try await mainFlow?.updateBalances() },
            recipientContractId: sdkResult.contractId
        )
        return WalletCreationResult(
            contractAddress: sdkResult.contractId,
            credentialId: sdkResult.credentialId,
            isDeployed: true,
            xlmBalance: demoState.xlmBalance,
            // A failed mint shows its error in place of the DEMO balance.
            demoTokenBalance: provisioning.mintError == nil ? demoState.demoTokenBalance : nil,
            demoMintError: provisioning.mintError,
            transactionHash: sdkResult.transactionHash
        )
    }

    /// Logs the created wallet.
    private func logCreation(sdkResult: OZCreateWalletResult, isDeployed: Bool) {
        let shortAddr = truncateAddress(sdkResult.contractId)
        let safeCredId = ActivityLogState.redactCredentialId(sdkResult.credentialId)
        if isDeployed {
            activityLog.success("Wallet created and deployed: \(shortAddr) (cred: \(safeCredId))")
        } else {
            activityLog.success(
                "Passkey registered: \(shortAddr) (cred: \(safeCredId)), deployment pending."
            )
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Private: credential public key check
    // -------------------------------------------------------------------------

    /// Checks that `publicKey` is a valid 65-byte uncompressed secp256r1 key.
    ///
    /// A valid secp256r1 uncompressed public key is exactly 65 bytes and starts
    /// with the 0x04 prefix byte. A key that fails this check indicates the
    /// attestation data is malformed or the SDK extracted an unexpected key format
    /// from the COSE structure.
    ///
    /// This is a structural format check, not a freshness or ceremony check:
    /// `clientDataJSON` fields (origin, type, crossOrigin) cannot be re-verified
    /// here because `OZCreateWalletResult` does not surface `clientDataJSON` or
    /// `attestationObject`.
    ///
    /// - Throws: `WalletCreationError.webAuthnKeyFormatInvalid` if the key does
    ///   not conform to the expected 65-byte / 0x04-prefix shape.
    private func performCredentialPublicKeyCheck(publicKey: Data) throws {
        guard publicKey.count == 65, publicKey.first == 0x04 else {
            throw WalletCreationError.webAuthnKeyFormatInvalid(
                reason: "Credential public key is not a valid uncompressed secp256r1 key " +
                "(expected 65 bytes starting with 0x04, got \(publicKey.count) bytes)."
            )
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Private: log helpers
    // -------------------------------------------------------------------------

    /// Returns a log-safe representation of the username.
    ///
    /// Truncates to 32 characters, strips control characters and directional
    /// override code points, and passes through `ActivityLogState.redact(_:)`.
    /// This prevents RTL/zero-width injections from reordering subsequent log
    /// entries and avoids echoing multi-KB or credential-shaped display names.
    private static func safeUserNameForLog(_ name: String) -> String {
        let truncated = String(name.prefix(32))
        let stripped = truncated.filter { $0.isASCII && !$0.isNewline }
        return ActivityLogState.redact(stripped)
    }
}

// ============================================================================
// MARK: - PlainError
// ============================================================================

/// A simple `LocalizedError` wrapper for string error messages.
///
/// Used for guard failures, for example inside
/// `WalletCreationError.creationFailed(underlying:)`.
struct PlainError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) {
        self.errorDescription = message
    }

    /// Thrown when an operation needs the kit before it is initialized.
    static let kitNotInitialized = Self("Kit not initialized.")
}
