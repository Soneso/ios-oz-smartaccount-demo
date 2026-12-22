// MainScreenFlow.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - MainScreenFlow
// ============================================================================

/// Business logic for the main dashboard screen.
///
/// This is the single entry point for kit initialisation, balance refresh, and
/// session teardown on the main screen. The iOS and macOS `MainScreen` views
/// delegate every SDK interaction here except the connect of `EarlierWalletView`,
/// which goes to `WalletConnectionFlow`; views must not call into the SDK
/// directly.
///
/// Thread safety:
/// `MainScreenFlow` is annotated `@MainActor` because it mutates `DemoState`
/// (an `ObservableObject` whose `@Published` properties must be written on the
/// main actor). All public methods are therefore `async` and must be awaited
/// from a `Task` or `.task` modifier.
///
/// App start:
/// ``start()`` initialises the kit and restores the saved session once per app
/// run; the root view of every window calls it, and a later call joins it.
///
/// Re-entrancy guard:
/// `initializeKit()` uses a boolean flag to prevent a second concurrent call
/// from constructing a duplicate kit instance. Any call that arrives while an
/// init is already in flight returns immediately.
///
/// Failure modes (per method):
/// - `initializeKit()`: logs to the activity log at error level; never
///   propagates the error out to the caller (the screen observes the activity log).
/// - `refreshBalances()`: logs each failed balance read and keeps the previous
///   label; a cancelled refresh ends silently.
/// - `disconnect()`: logs SDK teardown errors and mirrors whatever connection
///   the kit still reports; only task cancellation propagates.
/// - `deployPendingAndProvision(credentialId:onProgress:)`: returns a
///   ``DeploymentResult`` for every deployment outcome and throws only when
///   no kit exists or the task is cancelled; see `runPendingDeployment`.
@MainActor
public final class MainScreenFlow {

    // -------------------------------------------------------------------------
    // MARK: - Dependencies
    // -------------------------------------------------------------------------

    /// Shared observable demo state read and mutated by this flow.
    let demoState: DemoState

    /// Shared append-only activity log.
    let activityLog: ActivityLogState

    /// Optional service that deploys the DEMO token and mints it to a freshly
    /// deployed wallet.
    ///
    /// When `nil`, a pending deployment completes XLM funding (via the SDK's
    /// `autoFund` flow) but skips the DEMO token deploy + mint. Production
    /// screens construct it via `makeDemoTokenService(activityLog:)` so every
    /// deploy entry point operates on a single service configuration.
    let demoTokenService: (any DemoTokenServiceType)?

    /// SDK calls through which this flow changes the kit connection; `nil` in
    /// production, where the flow calls the kit held by `demoState`.
    private let kitCalls: KitConnectionCalls?

    /// Reads a token balance; shared by the balance refresh and both deployment
    /// entry points.
    let fetchBalance: TokenBalanceFetcher

    // -------------------------------------------------------------------------
    // MARK: - Re-entrancy guard
    // -------------------------------------------------------------------------

    /// True while `initializeKit()` is executing.
    ///
    /// Prevents a second `.task` modifier (e.g. on view re-appear) from
    /// constructing a duplicate kit or racing against an in-flight init.
    private var isInitializing: Bool = false

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    /// Creates a flow bound to the provided state, log, and optional token service.
    ///
    /// The flow does not perform any SDK work at init time. The root view calls
    /// ``start()`` to create the kit.
    ///
    /// - Parameters:
    ///   - demoState: The shared observable demo state.
    ///   - activityLog: The shared activity log.
    ///   - demoTokenService: Optional shared DEMO token service. When non-nil,
    ///     a pending deployment deploys and mints the DEMO token after the
    ///     smart-account contract is deployed so it lands the user in the same
    ///     end state as the auto-deploy creation path. When `nil`, that step is
    ///     skipped.
    ///   - kitCalls: Fakes for the connection-changing SDK calls and the
    ///     connection read; `nil` uses the kit held by `demoState`.
    ///   - fetchBalance: Reads a token balance; defaults to
    ///     `SACBalanceFetcher.fetchBalance(contract:account:)`.
    public init(
        demoState: DemoState,
        activityLog: ActivityLogState,
        demoTokenService: (any DemoTokenServiceType)? = nil,
        kitCalls: KitConnectionCalls? = nil,
        fetchBalance: @escaping TokenBalanceFetcher = { contract, account in
            try await SACBalanceFetcher.fetchBalance(contract: contract, account: account)
        }
    ) {
        self.demoState = demoState
        self.activityLog = activityLog
        self.demoTokenService = demoTokenService
        self.kitCalls = kitCalls
        self.fetchBalance = fetchBalance
    }

    // -------------------------------------------------------------------------
    // MARK: - Kit initialisation
    // -------------------------------------------------------------------------

    /// Initialises the OZSmartAccountKit and registers it in DemoState.
    ///
    /// The method is idempotent: if the kit is already present in `demoState`
    /// or if another call is currently in flight, it returns immediately.
    ///
    /// On success:
    /// - `DemoState.setKit(_:)` is called with the new kit.
    /// - `DemoState.setExternalSignerAdapter(_:)` is called with the
    ///   ``ExternalSignerManagerAdapter`` that is configured as the wallet adapter.
    ///   The wallet-connector path routes through this adapter at signing time.
    ///   In-memory delegated keypair registration happens at multi-signer submit
    ///   time via `kit.externalSigners.addFromSecret(secretKey:)`.
    /// - A global event listener is registered on `kit.events`.
    /// - An info event is appended to the activity log.
    ///
    /// On failure:
    /// - An error event is appended to the activity log with an actionable message.
    /// - The error is not re-thrown (the activity log is the screen's error surface).
    ///
    /// Failure modes:
    /// - `DemoState.webAuthnProvider` or `DemoState.storage` is nil — this
    ///   should not occur in production because the App entry point always
    ///   injects them; treated as a programming error and reported in the log.
    /// - `OZSmartAccountConfig` construction throws — invalid constants in
    ///   `DemoConfig` (e.g. malformed `accountWasmHash`); also reported in the log.
    public func initializeKit() async {
        // Guard: already initialized
        guard demoState.kit == nil else { return }

        // Guard: re-entrancy
        guard !isInitializing else { return }
        isInitializing = true
        defer { isInitializing = false }

        do {
            // The wallet connector is handed to the adapter so its
            // `canSignFor(address:)` returns true for wallet-paired addresses.
            // In-memory keypair signers are registered at submission time via
            // `kit.externalSigners.addFromSecret(secretKey:)`.
            let sharedAdapter = ExternalSignerManagerAdapter()
            sharedAdapter.walletConnector = demoState.walletConnector

            let demoEd25519Adapter = DemoEd25519Adapter()
            let kit = try buildKit(
                walletAdapter: sharedAdapter,
                ed25519Adapter: demoEd25519Adapter
            )

            // Subscribe to kit events BEFORE registering the kit in DemoState
            // so no event emitted synchronously during setKit(_:) is missed.
            subscribeToKitEvents(kit: kit)

            demoState.setKit(kit)
            demoState.setExternalSignerAdapter(sharedAdapter)
            demoState.setDemoEd25519Adapter(demoEd25519Adapter)

            // DEMO token C-address is deterministic (admin keypair + salt are
            // pure constants); deriving it once at init time makes it available
            // to every screen across the kit's lifetime.
            let demoTokenContractId = try DemoTokenService.deriveContractAddress()
            demoState.setDemoTokenContractId(demoTokenContractId)

            activityLog.success("Smart account kit initialised.")

            // Surface which optional kit features are wired so developers can
            // see at a glance whether they are exercising the relayer + indexer
            // paths or the RPC-only / on-chain-scan fallbacks.
            if !DemoConfig.defaultRelayerURL.isEmpty {
                activityLog.info("Relayer fee sponsoring enabled.")
            } else {
                activityLog.info("Relayer disabled; wallet deployments and transactions cannot be submitted.")
            }
            if !DemoConfig.defaultIndexerURL.isEmpty {
                activityLog.info("Indexer lookup enabled.")
            } else {
                activityLog.info("Indexer URL empty; using the SDK's built-in testnet indexer.")
            }
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Failed to initialize SDK: \(message)")
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - App start
    // -------------------------------------------------------------------------

    /// Initialises the kit, unless one exists, and restores the saved session
    /// without a prompt; see ``WalletConnectionFlow/restoreSavedSession()``.
    ///
    /// Runs once per app run through ``DemoState/runStartOnce(_:)``: a call
    /// while the start runs joins it, a later call returns at once.
    /// ``DemoState/isRestoringSession`` clears when the start settled: after
    /// the restore, or at once when no kit could be created.
    public func start() async {
        await demoState.runStartOnce {
            await self.initializeKit()
            await self.restoreSessionAtStart()
        }
    }

    /// Restores the saved session once a kit exists; without a kit the start
    /// ends here, so Create Wallet and Connect Wallet become usable.
    private func restoreSessionAtStart() async {
        guard let kit = demoState.kit else {
            demoState.setRestoringSession(false)
            return
        }
        await WalletConnectionFlow(
            demoState: demoState,
            activityLog: activityLog,
            operations: ConnectionOperationsAdapter(kit),
            mainScreenFlow: self
        ).restoreSavedSession().value
    }

    // -------------------------------------------------------------------------
    // MARK: - Balance refresh
    // -------------------------------------------------------------------------

    /// Fetches XLM and DEMO token balances for the connected wallet and updates
    /// DemoState.
    ///
    /// Silently exits when no wallet is connected — the caller is responsible
    /// for ensuring a connection exists before calling this method.
    ///
    /// XLM balance:
    /// Calls `balance(id: <contractId>)` on the native SAC address
    /// (`DemoConfig.nativeTokenContract`) via the kit's `SorobanServer`. The
    /// SAC token interface returns the balance as a signed 128-bit integer in
    /// the innermost `i128` field; the value is in stroops (10^-7 XLM).
    ///
    /// DEMO token balance:
    /// Only fetched when `DemoState.demoTokenContractId` is non-nil. Same SAC
    /// interface, returned in the token's base units. The balance is stored
    /// alongside the XLM balance in `DemoState`.
    ///
    /// Errors:
    /// Each failed balance read is logged to the activity log at `.error` level
    /// and its stale label remains visible; an error here is not fatal to the
    /// session. A cancelled refresh ends silently.
    ///
    /// The refresh runs outside the connection lock, so a balance that arrives
    /// after the connection changed (Disconnect, another wallet) is dropped and
    /// the refresh ends.
    public func refreshBalances() async {
        // updateBalances throws only CancellationError, which ends this refresh.
        try? await updateBalances()
    }

    /// Refreshes both balances like ``refreshBalances()`` but propagates task
    /// cancellation, so lifecycle flows stop at once instead of continuing.
    ///
    /// - Throws: `CancellationError` only; every other failure is logged.
    func updateBalances() async throws {
        guard let contractId = demoState.contractId else { return }
        let generation = demoState.connectionGeneration

        activityLog.info("Refreshing balances…")

        let xlm = try await readLoggedBalance(contract: DemoConfig.nativeTokenContract, account: contractId)
        guard demoState.connectionGeneration == generation else { return }
        if let xlm {
            demoState.setXlmBalance(formatBaseUnitsAsDecimal(xlm))
        }
        try await updateDemoTokenBalance()
        guard demoState.connectionGeneration == generation else { return }

        activityLog.info("Balances refreshed.")
    }

    /// Reads the DEMO token balance of the connected wallet into `DemoState`.
    ///
    /// Skipped when no wallet is connected or no DEMO token is known. A failed
    /// read is logged and leaves the shown balance unchanged; a balance that
    /// arrives after the connection changed is dropped.
    ///
    /// - Throws: `CancellationError` only.
    func updateDemoTokenBalance() async throws {
        guard let contractId = demoState.contractId,
              let demoContractId = demoState.demoTokenContractId else { return }
        let generation = demoState.connectionGeneration
        if let demo = try await readLoggedBalance(contract: demoContractId, account: contractId),
           demoState.connectionGeneration == generation {
            demoState.setDemoTokenBalance(formatSmallestUnitsAsDecimal(demo))
        }
    }

    /// Reads the XLM balance of `contractId` as a display string.
    ///
    /// - Throws: Any balance-fetch error, so the caller decides whether it is fatal.
    func fetchXlmBalance(for contractId: String) async throws -> String {
        formatBaseUnitsAsDecimal(try await fetchBalance(DemoConfig.nativeTokenContract, contractId))
    }

    /// Reads one balance, logging a failure and returning `nil` for it.
    ///
    /// - Throws: `CancellationError` only.
    private func readLoggedBalance(contract: String, account: String) async throws -> Int128? {
        do {
            return try await fetchBalance(contract, account)
        } catch let error as CancellationError {
            throw error
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Failed to refresh balance: \(message)")
            return nil
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Disconnect
    // -------------------------------------------------------------------------

    /// Ends the kit session and mirrors the kit's connection.
    ///
    /// The kit instance, external signer manager and event subscription remain
    /// alive so the next connect can run without re-initialising the SDK.
    ///
    /// A teardown error is logged, and `DemoState` shows whatever connection the
    /// kit still reports, so the screen never claims a disconnect the kit did
    /// not perform.
    ///
    /// - Throws: `CancellationError` when the task is cancelled; `DemoState` is
    ///   reconciled first.
    public func disconnect() async throws {
        let calls = connectionCalls
        try await demoState.connectionFlowLock.withLock {
            do {
                try await demoState.reconcilingConnection(read: calls.readConnection) {
                    try await calls.disconnect()
                }
            } catch let error as CancellationError {
                throw error
            } catch {
                activityLog.error("Disconnect failed: \(ActivityLogState.redact(actionableMessage(for: error)))")
            }
            if !demoState.isConnected {
                activityLog.info("Wallet disconnected.")
            }
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Deploy pending
    // -------------------------------------------------------------------------

    /// Deploys the pending smart account of `credentialId` and provisions it.
    ///
    /// Triggered by "Deploy Now" on the wallet creation result card. Runs the
    /// deployment shared with the Pending Deployments retry; see
    /// `runPendingDeployment`.
    ///
    /// - Parameters:
    ///   - credentialId: The base64URL credential ID of the pending credential.
    ///   - onProgress: Receives "Deploying contract..." before the deployment and
    ///     "Deploying demo token..." before the DEMO token is provisioned.
    /// - Returns: The deployment outcome.
    /// - Throws: The kit-not-initialized error when no kit exists, and
    ///   `CancellationError` when the task is cancelled; `DemoState` is
    ///   reconciled first.
    public func deployPendingAndProvision(
        credentialId: String,
        onProgress: (String) -> Void = { _ in }
    ) async throws -> DeploymentResult {
        if kitCalls == nil && demoState.kit == nil {
            throw PlainError.kitNotInitialized
        }
        let calls = connectionCalls
        return try await runPendingDeployment(
            credentialId: credentialId,
            readConnection: calls.readConnection,
            deploy: { try await calls.deployPending(credentialId) },
            onProgress: onProgress
        )
    }

    /// The injected calls, or the calls of the kit currently held by `demoState`.
    private var connectionCalls: KitConnectionCalls {
        if let kitCalls { return kitCalls }
        let kit = demoState.kit
        let demoState = demoState
        return KitConnectionCalls(
            readConnection: { demoState.readKitConnection() },
            deployPending: { credentialId in
                guard let kit else { throw PlainError.kitNotInitialized }
                return try await ConnectionOperationsAdapter(kit).deployAndFund(credentialId: credentialId)
            },
            disconnect: { try await kit?.disconnect() }
        )
    }

    // -------------------------------------------------------------------------
    // MARK: - Private: kit construction
    // -------------------------------------------------------------------------

    /// Builds the `OZSmartAccountConfig` and kit from `DemoConfig` and the
    /// platform providers that were injected at app startup.
    ///
    /// - Parameters:
    ///   - walletAdapter: The wallet adapter wired into `config.externalWallet`.
    ///     The kit's `externalSigners` uses it for wallet-connector signing.
    ///   - ed25519Adapter: The Ed25519 adapter wired into
    ///     `config.externalEd25519Adapter`. The kit's `externalSigners` calls
    ///     it for Ed25519 signing when the public key is registered in the
    ///     adapter rather than via `addEd25519FromRawKey`.
    ///
    /// Throws:
    /// - `BootstrapError.providerMissing` when the App entry point did not
    ///   inject the providers (programming error; should never happen in
    ///   production).
    /// - `SmartAccountConfigurationException` when `DemoConfig` constants are invalid.
    private func buildKit(
        walletAdapter: ExternalSignerManagerAdapter,
        ed25519Adapter: DemoEd25519Adapter
    ) throws -> OZSmartAccountKit {
        guard let webAuthnProvider = demoState.webAuthnProvider else {
            throw BootstrapError.providerMissing("WebAuthn provider was not injected. Check App.init().")
        }
        guard let storage = demoState.storage else {
            throw BootstrapError.providerMissing("Storage adapter was not injected. Check App.init().")
        }

        let config = try Self.makeKitConfig(
            webAuthnProvider: webAuthnProvider,
            storage: storage,
            walletAdapter: walletAdapter,
            ed25519Adapter: ed25519Adapter
        )
        return OZSmartAccountKit.create(config: config)
    }

    /// Builds the kit configuration from `DemoConfig`, accepting the demo's
    /// account builds with their digest schemes.
    ///
    /// - Throws: `SmartAccountConfigurationException` when `DemoConfig` constants are invalid.
    static func makeKitConfig(
        webAuthnProvider: WebAuthnProvider?,
        storage: OZStorageAdapter,
        walletAdapter: OZExternalWalletAdapter?,
        ed25519Adapter: OZExternalEd25519SignerAdapter?
    ) throws -> OZSmartAccountConfig {
        // Empty URL strings pass `nil`; DemoConfig documents the effect of each.
        try OZSmartAccountConfig(
            rpcUrl: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase,
            accountWasmHash: DemoConfig.accountWasmHash,
            webauthnVerifierAddress: DemoConfig.webauthnVerifierAddress,
            relayerUrl: DemoConfig.defaultRelayerURL.isEmpty ? nil : DemoConfig.defaultRelayerURL,
            indexerUrl: DemoConfig.defaultIndexerURL.isEmpty ? nil : DemoConfig.defaultIndexerURL,
            webauthnProvider: webAuthnProvider,
            storage: storage,
            externalWallet: walletAdapter,
            externalEd25519Adapter: ed25519Adapter,
            maxContextRuleScanId: DemoConfig.maxContextRuleScanId,
            // The relayer chain the demo submits through (OpenZeppelin Relayer
            // Channels) parses the submitted auth XDR with a pre-protocol-27
            // schema and rejects ADDRESS_V2 entries. Legacy ADDRESS entries stay
            // valid on-chain, so the kit requests and builds those instead.
            // Remove this override once the relayer parses protocol-27 XDR.
            useUpgradedAuth: false,
            // The external wallet builds the demo connects to are not confirmed
            // to sign the address-bound preimage
            // (ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS), so delegated
            // wallet entries stay on the legacy ADDRESS credential arm. Flip
            // this to the SDK default (true) once a wallet is confirmed to sign
            // the address-bound form.
            useUpgradedAuthForWalletSigners: false,
            authDigestSchemes: DemoConfig.authDigestSchemes,
            acceptedWasmHashes: DemoConfig.acceptedWasmHashes
        )
    }

    // -------------------------------------------------------------------------
    // MARK: - Private: kit event subscription
    // -------------------------------------------------------------------------

    /// Registers a global listener on `kit.events` that pipes each emitted
    /// event into the activity log. Each event is converted to a
    /// human-readable entry at appropriate severity. Sensitive values
    /// (credential IDs, session topics) are redacted via the log-entry helper
    /// methods on `ActivityLogState`.
    private func subscribeToKitEvents(kit: OZSmartAccountKit) {
        _ = kit.events.addListener(
            Self.kitEventListener(activityLog: activityLog, cleanups: demoState.credentialCleanups)
        )
    }

    /// The listener that pipes each kit event into `activityLog`.
    ///
    /// Credential IDs are truncated via `ActivityLogState.redactCredentialId`.
    /// Transaction hashes are allowed in full (they are public on-chain data).
    /// All other values are included without redaction unless they carry
    /// preimage-like content (which is never present in the event payloads
    /// below). Whether a sync failure comes from a record cleanup is read when
    /// the event is emitted, while the cleanup still runs.
    nonisolated static func kitEventListener(
        activityLog: ActivityLogState,
        cleanups: CredentialCleanupRegistry
    ) -> OZSmartAccountEventListener {
        return { event in
            let duringCleanup = cleanups.isCleanupSyncFailure(event)
            // Listener body is synchronous (non-async); dispatch to main actor
            // explicitly so @Published properties are safe to read.
            Task { @MainActor in
                let (level, message) = describeKitEvent(event, duringCleanup: duringCleanup)
                activityLog.addEntry(message, level: level)
            }
        }
    }

    /// Converts an `OZSmartAccountEvent` to a `(LogLevel, String)` pair; a sync
    /// failure of a record cleanup (`duringCleanup`) is info with the SDK's
    /// message, any other one an error.
    ///
    /// Extracted as a pure static function so SwiftLint complexity/body-length
    /// limits are met without suppression.
    private static func describeKitEvent(_ event: OZSmartAccountEvent, duringCleanup: Bool) -> (LogLevel, String) {
        switch event {
        case .walletConnected(let contractId, let credentialId):
            let safeCredId = ActivityLogState.redactCredentialId(credentialId)
            return (.success,
                    "Wallet connected: \(truncateAddress(contractId)) (cred: \(safeCredId))")

        case .walletConnectedHeadless(let contractId):
            return (.info, "Connected headlessly to \(truncateAddress(contractId))")

        case .walletDisconnected(let contractId):
            return (.info, "Wallet disconnected: \(truncateAddress(contractId))")

        case .credentialCreated(let credential):
            let safeCredId = ActivityLogState.redactCredentialId(credential.credentialId)
            return (.success, "Credential registered: \(safeCredId)")

        case .credentialDeleted(let credentialId):
            let safeCredId = ActivityLogState.redactCredentialId(credentialId)
            return (.info, "Credential removed: \(safeCredId)")

        case .sessionExpired(let contractId, let credentialId):
            let safeCredId = ActivityLogState.redactCredentialId(credentialId)
            return (.error,
                    "Session expired for \(truncateAddress(contractId)) (cred: \(safeCredId)). " +
                    "Please reconnect.")

        case .transactionSigned(let contractId, let credentialId):
            let credDesc = credentialId.map { ActivityLogState.redactCredentialId($0) } ?? "external"
            return (.info,
                    "Transaction signed for \(truncateAddress(contractId)) via \(credDesc)")

        case .transactionSubmitted(let hash, let success):
            // Transaction hashes are public on-chain identifiers — no redaction needed.
            let submitLevel: LogLevel = success ? .success : .error
            let submitMsg = success
                ? "Transaction submitted: \(hash.prefix(16))…"
                : "Transaction submission failed: \(hash.prefix(16))…"
            return (submitLevel, submitMsg)

        case .credentialSyncFailed(let credentialId, let error):
            return describeSyncFailure(credentialId: credentialId, error: error, duringCleanup: duringCleanup)
        }
    }

    /// A sync failure of a record cleanup is info with the SDK's message; any
    /// other one is an error with the demo's actionable message.
    private static func describeSyncFailure(
        credentialId: String,
        error: Error,
        duringCleanup: Bool
    ) -> (LogLevel, String) {
        let safeCredId = ActivityLogState.redactCredentialId(credentialId)
        if duringCleanup {
            let detail = ActivityLogState.redact(PasskeyConfirmation.sdkMessage(of: error))
            return (.info, "Credential sync failed for \(safeCredId): \(detail)")
        }
        return (.error, "Credential sync failed for \(safeCredId): \(actionableMessage(for: error))")
    }

}

// ============================================================================
// MARK: - BootstrapError
// ============================================================================

/// Errors that can occur when building the kit from injected providers.
///
/// These are programming errors (the App entry point always injects providers
/// before the first view). They surface in the activity log via
/// `initializeKit()` rather than propagating to caller code.
public enum BootstrapError: Error, Sendable {

    /// A required platform provider was not injected before kit init was attempted.
    case providerMissing(String)
}

extension BootstrapError: LocalizedError {

    public var errorDescription: String? {
        switch self {
        case .providerMissing(let detail):
            return "Platform provider not ready: \(detail)"
        }
    }
}

// ============================================================================
// MARK: - BalanceFetchError
// ============================================================================

/// Errors that can occur during a SAC token balance fetch.
///
/// A balance refresh logs them and keeps the previous label. The initial XLM
/// read after a deployment returns them to the deployment classification.
public enum BalanceFetchError: Error, Sendable {

    /// The Soroban RPC simulation call returned an error response.
    case simulationFailed(reason: String)

    /// The simulation returned a type that is not an `i128` balance.
    case unexpectedReturnType(detail: String)
}

extension BalanceFetchError: LocalizedError {

    public var errorDescription: String? {
        switch self {
        case .simulationFailed(let reason):
            return "Balance fetch simulation failed: \(reason)"
        case .unexpectedReturnType(let detail):
            return "Unexpected balance type from RPC: \(detail)"
        }
    }
}
