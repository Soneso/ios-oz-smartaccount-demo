// DemoState.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Combine
import Foundation
import stellarsdk

// ============================================================================
// MARK: - ConnectionState
// ============================================================================

/// Describes the current wallet connection status.
///
/// Mirrors the kit: `.connected` while the kit holds a smart-account contract,
/// `.disconnected` otherwise. The credential is absent for a headless connection.
public enum ConnectionState: Sendable {
    case disconnected
    case connected(contractId: String, credentialId: String?)
}

// ============================================================================
// MARK: - KitConnection
// ============================================================================

/// The connection the kit reports: its contract and, unless headless, its credential.
public struct KitConnection: Sendable, Equatable {

    /// The connected smart-account contract, or `nil` when the kit is disconnected.
    public let contractId: String?

    /// The connected passkey credential, or `nil` when disconnected or headless.
    public let credentialId: String?

    /// Creates a snapshot of a kit connection.
    public init(contractId: String?, credentialId: String?) {
        self.contractId = contractId
        self.credentialId = credentialId
    }

    /// A kit without a connection.
    public static let disconnected = Self(contractId: nil, credentialId: nil)
}

/// Reads the connection the kit currently reports.
///
/// Production readers call ``DemoState/readKitConnection()``; tests inject a
/// fake kit's connection.
public typealias ConnectionReader = @MainActor () -> KitConnection

// ============================================================================
// MARK: - DemoState
// ============================================================================

/// Shared observable state for the Smart Account Demo.
///
/// Acts as the single source of truth that all screens observe. Uses
/// `ObservableObject` with `@Published` for iOS 16 compatibility
/// (`@Observable` requires iOS 17+). Mutation methods are public so that
/// Flow classes (which own business logic) can update state without direct
/// property access. UI screens must never mutate DemoState directly — only
/// Flows may call the setters.
///
/// Platform entry points (SmartAccountDemoApp for iOS, SmartAccountDemoMacApp
/// for macOS) inject the platform-specific providers into DemoState during
/// `init()`, before SwiftUI constructs the first view body.
@MainActor
public final class DemoState: ObservableObject {

    // -------------------------------------------------------------------------
    // MARK: - Kit
    // -------------------------------------------------------------------------

    /// The OZSmartAccountKit instance, nil until the kit is initialised.
    ///
    /// Kit initialisation is deferred to the first screen that needs it
    /// (MainScreenFlow) rather than at app launch, because creating the kit
    /// requires platform providers that must already be injected.
    @Published public private(set) var kit: OZSmartAccountKit?

    /// The credentials whose record deletion after a removal is running; the
    /// kit's event listener reads it to log their sync failures as info.
    nonisolated public let credentialCleanups = CredentialCleanupRegistry()

    // -------------------------------------------------------------------------
    // MARK: - Platform Providers
    // -------------------------------------------------------------------------

    /// Apple-platform WebAuthn provider (AuthenticationServices).
    ///
    /// Set once during app init before any view is shown. macOS 13+ supports
    /// passkeys via the same ASAuthorizationController API as iOS.
    public private(set) var webAuthnProvider: WebAuthnProvider?

    /// Keychain-backed persistent storage adapter.
    ///
    /// Injected at app startup. Never UserDefaults — those are not encrypted
    /// at rest. See PASSKEY_SETUP.md for the iOS/macOS storage security model.
    public private(set) var storage: OZStorageAdapter?

    /// The app's store for a wallet from an earlier version, injected at app
    /// startup. Without one, the start skips its own read of the stored session.
    private(set) var earlierWalletStore: (any EarlierWalletStoreType)?

    /// Platform external wallet connector.
    ///
    /// Injected at app startup. On iOS this is a `ReownWalletHandler` that
    /// pairs Stellar wallets via WalletConnect. On macOS this is a
    /// `NoOpWalletConnector` whose `connect()` always throws — the macOS UI
    /// hides any external-wallet entry point so the no-op path is unreachable
    /// from production code.
    ///
    /// `nil` only in the brief window before the platform entry point runs, or
    /// in unit tests that intentionally exercise the "no connector" branch.
    public private(set) var walletConnector: (any WalletConnector)?

    // -------------------------------------------------------------------------
    // MARK: - Connection
    // -------------------------------------------------------------------------

    /// Current wallet connection state, mirrored from the kit.
    ///
    /// Screens observe this value to render connected / disconnected UI.
    @Published public private(set) var connectionState: ConnectionState = .disconnected

    /// The saved wallet from an earlier version of the app, loaded when the
    /// start ends.
    @Published private(set) var earlierWallet: EarlierWallet?

    /// While true, Create Wallet is not offered.
    var offersEarlierWallet: Bool { earlierWallet != nil && !isConnected }

    /// Grows whenever the connection ends or moves to another contract, so a
    /// balance read started for one wallet can tell that its wallet is gone.
    public private(set) var connectionGeneration: Int = 0

    /// True from launch until the start settled: the kit is ready and the saved
    /// session restore ended, or the kit failed to initialise. Create Wallet and
    /// Connect Wallet are disabled meanwhile.
    @Published public private(set) var isRestoringSession: Bool = true

    /// The app start, run once and shared by every window; see ``runStartOnce(_:)``.
    private var startTask: Task<Void, Never>?

    /// The one lock every connection-changing flow holds; see ``ConnectionFlowLock``.
    ///
    /// Hosted here because every flow and screen that changes the connection
    /// shares this state object, whichever factory or screen constructed the flow.
    public let connectionFlowLock = ConnectionFlowLock()

    // -------------------------------------------------------------------------
    // MARK: - Balances
    // -------------------------------------------------------------------------

    /// XLM balance display string for the connected wallet, nil if disconnected
    /// or not yet fetched.
    @Published public private(set) var xlmBalance: String?

    /// DEMO token balance display string for the connected wallet, nil if
    /// disconnected or the DEMO contract has not been deployed yet.
    @Published public private(set) var demoTokenBalance: String?

    /// DEMO token contract ID (C-address), nil if not yet deployed.
    @Published public private(set) var demoTokenContractId: String?

    // -------------------------------------------------------------------------
    // MARK: - External Signer Adapter
    // -------------------------------------------------------------------------

    /// The shared ``ExternalSignerManagerAdapter`` configured as the wallet adapter
    /// in `OZSmartAccountConfig`. Multi-signer flows register delegated keypairs via
    /// `kit.externalSigners.addFromSecret(secretKey:)` at runtime, and the
    /// wallet-connector path routes through this adapter at signing time.
    ///
    /// Set by the kit-init pathway (`MainScreenFlow.initializeKit`) alongside
    /// kit creation. `nil` until the kit is initialised.
    @Published public private(set) var externalSignerAdapter: ExternalSignerManagerAdapter?

    /// Demo Ed25519 adapter that demonstrates the ``OZExternalEd25519SignerAdapter``
    /// callback path.
    ///
    /// Created by `MainScreenFlow.initializeKit` and wired into the kit via
    /// `OZSmartAccountConfig.externalEd25519Adapter`. The same instance is stored
    /// here so the approve flow can register verified Ed25519 secrets on it via
    /// ``DemoEd25519Adapter/add(_:seedBytes:)`` before submission and clear them
    /// via ``DemoEd25519Adapter/clearAll()`` afterward. The kit consults this
    /// adapter (via ``DemoEd25519Adapter/canSignFor(verifierAddress:publicKey:)``)
    /// ahead of its in-process keypair registry, so secrets registered here route
    /// through the adapter custody path. The transfer and context-rule flows use
    /// the in-process path
    /// (``OZExternalSignerManager/addEd25519FromRawKey(secretKeyBytes:verifierAddress:)``)
    /// instead, for which this adapter holds no secret.
    ///
    /// `nil` until the kit is initialised.
    @Published public private(set) var demoEd25519Adapter: DemoEd25519Adapter?

    /// Test-injection seam for the kit's external signer manager.
    ///
    /// Production code leaves this `nil`; the ``externalSigners`` accessor then
    /// resolves to `kit?.externalSigners`. Unit tests inject a real
    /// ``OZExternalSignerManager`` (constructed standalone via its public
    /// initialiser) so the multi-signer registration / cleanup paths can be
    /// exercised against the real actor without standing up a full kit.
    private var injectedExternalSigners: OZExternalSignerManager?

    // -------------------------------------------------------------------------
    // MARK: - Coordination (agent-signer flow)
    // -------------------------------------------------------------------------

    /// Client for the coordination server that brokers policy-rejected calls
    /// between the autonomous reference agent and the approval inbox.
    ///
    /// Constructed from ``DemoConfig/coordinationURL`` and
    /// ``DemoConfig/coordinationToken`` at init, and shared with the approval
    /// inbox flow and the pending-count poller. Tests inject a fake via
    /// ``setCoordinationClient(_:)``.
    public private(set) var coordinationClient: (any CoordinationClientType)?

    /// Number of pending agent escalations for the connected smart account.
    ///
    /// Drives the inbox bell badge on the main screen. Refreshed by a poller on
    /// the main screen and kept in sync by the approval inbox after each load or
    /// resolution. Zero when no wallet is connected.
    @Published public private(set) var pendingRequestCount: Int = 0

    /// Confirmed on-chain transaction hashes for approved escalations, keyed by
    /// request id, with an outstanding report-back to the coordination server.
    ///
    /// Backs the "never re-submit" guard. The approval inbox screen and the bell
    /// poller each build their own short-lived ``ApprovalInboxFlow`` (the inbox
    /// view's flow is recreated whenever the `NavigationStack` rebuilds the
    /// view), so an in-flow dictionary would be lost on navigation and a
    /// confirmed-but-unreported escalation could be re-submitted a second time.
    /// Holding the map on the app-lifetime `DemoState` keeps it alive across
    /// navigation and shared between every flow instance: once an escalation
    /// confirms on-chain it is recorded here and any later flow consults this map
    /// before submitting, routing to the idempotent report-back path instead of a
    /// duplicate on-chain call.
    ///
    /// Scope: process-scoped and in-memory only — this map is NOT persisted. The
    /// guard holds for the lifetime of the running process, including across
    /// disconnect (entries are deliberately retained and removed only once the
    /// report-back succeeds or the server reports the escalation already
    /// resolved). It does NOT survive a process restart: if the app is killed in
    /// the window between the on-chain confirmation and a successful report-back
    /// POST, the escalation is still `pending` on the coordination server while
    /// the recorded hash is gone on relaunch, so that one call could be
    /// re-submitted on-chain a second time. The pre-submit `GET /requests/{id}`
    /// status re-check narrows this window but does not fully close it; persisting
    /// the map (for example to UserDefaults) would be required to eliminate it.
    private var confirmedApprovalHashes: [String: String] = [:]

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    /// Creates an empty state.
    ///
    /// Platform entry points call the setter methods immediately after init to
    /// inject providers before the first view appears. The coordination client
    /// is constructed eagerly from the demo configuration; it depends only on
    /// compile-time config values, not on platform providers.
    public init() {
        coordinationClient = URLSessionCoordinationClient(
            baseURL: DemoConfig.coordinationURL,
            token: DemoConfig.coordinationToken
        )
    }

    // -------------------------------------------------------------------------
    // MARK: - Setters (called by Flows and platform init only)
    // -------------------------------------------------------------------------

    /// Stores the initialised kit.
    ///
    /// Called by MainScreenFlow after a successful OZSmartAccountKit.create(...).
    public func setKit(_ kit: OZSmartAccountKit?) {
        self.kit = kit
    }

    /// Sets the platform WebAuthn provider.
    ///
    /// Must be called once, in the App entry point's init(), before any view body runs.
    public func setWebAuthnProvider(_ provider: WebAuthnProvider?) {
        webAuthnProvider = provider
    }

    /// Sets the platform storage adapter.
    ///
    /// Must be called once, in the App entry point's init(), before any view body runs.
    public func setStorage(_ adapter: OZStorageAdapter?) {
        storage = adapter
    }

    func setEarlierWalletStore(_ store: any EarlierWalletStoreType) {
        earlierWalletStore = store
    }

    func setEarlierWallet(_ wallet: EarlierWallet?) {
        earlierWallet = wallet
    }

    /// Sets the platform external wallet connector.
    ///
    /// Called once at app startup with the platform-appropriate implementation
    /// (`ReownWalletHandler` on iOS, `NoOpWalletConnector` on macOS). May also
    /// be called from tests to inject a mock connector.
    public func setWalletConnector(_ connector: (any WalletConnector)?) {
        walletConnector = connector
    }

    /// Runs `body` as the app start on the first call; every call returns when
    /// that run ended. The run is a task of its own, so a window that closes
    /// or a view that disappears does not cancel it.
    public func runStartOnce(_ body: @escaping @MainActor () async -> Void) async {
        let task = startTask ?? Task { await body() }
        startTask = task
        await task.value
    }

    /// Marks whether the saved session is being restored.
    public func setRestoringSession(_ restoring: Bool) {
        isRestoringSession = restoring
    }

    /// Mirrors a kit connection: a contract means connected, `nil` means disconnected.
    ///
    /// The balances and the pending-request count belong to one wallet, so they
    /// are cleared whenever the contract changes or the connection ends, and kept
    /// for the same contract, also when only the credential changes. A
    /// disconnected state carries no credential. The DEMO token contract ID and
    /// the confirmed approval hashes outlive connections and stay untouched.
    public func applyConnection(contractId: String?, credentialId: String?) {
        if contractId == nil || contractId != self.contractId {
            xlmBalance = nil
            demoTokenBalance = nil
            pendingRequestCount = 0
            connectionGeneration += 1
        }
        if let contractId {
            connectionState = .connected(contractId: contractId, credentialId: credentialId)
        } else {
            connectionState = .disconnected
        }
    }

    /// Mirrors `connection`; see ``applyConnection(contractId:credentialId:)``.
    public func applyConnection(_ connection: KitConnection) {
        applyConnection(contractId: connection.contractId, credentialId: connection.credentialId)
    }

    /// Reads the kit's current connection; a missing or disconnected kit yields no IDs.
    public func readKitConnection() -> KitConnection {
        guard let kit, kit.isConnected else { return .disconnected }
        return KitConnection(contractId: kit.contractId, credentialId: kit.credentialId)
    }

    /// Reconciles the displayed connection with the kit's current connection.
    public func syncConnection() {
        applyConnection(readKitConnection())
    }

    /// Runs `sdkCall` and then mirrors the connection `readConnection` reports,
    /// whether the call returned, threw or was cancelled.
    ///
    /// Callers hold ``connectionFlowLock`` so the reconciled state is still
    /// current when they classify the outcome.
    func reconcilingConnection<T>(
        read readConnection: ConnectionReader,
        _ sdkCall: () async throws -> T
    ) async throws -> T {
        defer { applyConnection(readConnection()) }
        return try await sdkCall()
    }

    /// Stores the shared ``ExternalSignerManagerAdapter`` after kit initialisation.
    ///
    /// Called by `MainScreenFlow.initializeKit` alongside kit creation. The adapter
    /// covers the wallet-connector signing path. In-memory delegated keypair
    /// registration is handled by `kit.externalSigners.addFromSecret(secretKey:)` at
    /// multi-signer submit time.
    public func setExternalSignerAdapter(_ adapter: ExternalSignerManagerAdapter?) {
        externalSignerAdapter = adapter
    }

    /// Stores the ``DemoEd25519Adapter`` after kit initialisation.
    ///
    /// Called by `MainScreenFlow.initializeKit` with the same adapter instance
    /// that was wired into `OZSmartAccountConfig.externalEd25519Adapter`. The
    /// approve flow registers verified Ed25519 secrets on it and clears them
    /// after submission.
    public func setDemoEd25519Adapter(_ adapter: DemoEd25519Adapter?) {
        demoEd25519Adapter = adapter
    }

    /// Injects an external signer manager for unit tests.
    ///
    /// When set, ``externalSigners`` returns this instance instead of the kit's.
    /// Production code never calls this; the production path resolves through
    /// `kit?.externalSigners`.
    public func setInjectedExternalSigners(_ manager: OZExternalSignerManager?) {
        injectedExternalSigners = manager
    }

    /// Replaces the coordination client.
    ///
    /// Production code keeps the client constructed at init. Tests inject a fake
    /// so the approval inbox and pending-count paths run without a network.
    public func setCoordinationClient(_ client: (any CoordinationClientType)?) {
        coordinationClient = client
    }

    /// Updates the pending agent-escalation count for the inbox bell badge.
    ///
    /// Called by the main-screen poller and the approval inbox after each load
    /// or resolution. Clamped to zero.
    public func setPendingRequestCount(_ count: Int) {
        pendingRequestCount = max(0, count)
    }

    /// Records the confirmed on-chain hash for an approved escalation whose
    /// report-back is still outstanding.
    ///
    /// Called by ``ApprovalInboxFlow`` immediately after a contract call
    /// confirms, before the report-back POST is attempted. Once recorded, the
    /// escalation must never be re-submitted on-chain by any flow instance.
    public func recordConfirmedApprovalHash(requestId: String, hash: String) {
        confirmedApprovalHashes[requestId] = hash
    }

    /// Returns the recorded confirmed hash for `requestId`, or `nil` when the
    /// escalation has not yet confirmed on-chain.
    public func confirmedApprovalHash(requestId: String) -> String? {
        confirmedApprovalHashes[requestId]
    }

    /// Clears the recorded confirmed hash for `requestId` once its report-back
    /// has succeeded (or the server reports it already resolved).
    public func clearConfirmedApprovalHash(requestId: String) {
        confirmedApprovalHashes.removeValue(forKey: requestId)
    }

    /// Updates the XLM balance display string.
    ///
    /// Pass nil to clear the displayed balance (e.g. when refreshing).
    public func setXlmBalance(_ balance: String?) {
        xlmBalance = balance
    }

    /// Updates the DEMO token balance display string.
    ///
    /// Pass nil to clear the displayed balance.
    public func setDemoTokenBalance(_ balance: String?) {
        demoTokenBalance = balance
    }

    /// Stores the DEMO token contract ID after deployment.
    public func setDemoTokenContractId(_ contractId: String?) {
        demoTokenContractId = contractId
    }
}

// ============================================================================
// MARK: - Convenience Accessors
// ============================================================================

public extension DemoState {

    /// Returns the connected wallet's contract ID, or nil if disconnected.
    var contractId: String? {
        if case .connected(let id, _) = connectionState { return id }
        return nil
    }

    /// Returns the connected wallet's credential ID, or nil if disconnected or headless.
    var credentialId: String? {
        if case .connected(_, let id) = connectionState { return id }
        return nil
    }

    /// Returns true if a wallet is currently connected.
    var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    /// Badge text for the inbox bell: the pending escalation count, capped at
    /// `"99+"` so the capsule never widens past two glyphs.
    ///
    /// Shared by the iOS and macOS bell shells so the cap threshold and the "99+"
    /// overflow string are defined once.
    var pendingBadgeText: String {
        pendingRequestCount > 99 ? "99+" : "\(pendingRequestCount)"
    }

    /// Accessibility label for the inbox bell, announcing the pending escalation
    /// count when there is one.
    ///
    /// Shared by the iOS and macOS bell shells so the phrasing stays identical on
    /// both platforms.
    var inboxAccessibilityLabel: String {
        pendingRequestCount == 0
            ? "Approval inbox"
            : "Approval inbox, \(pendingRequestCount) pending"
    }

    /// The external signer manager that multi-signer flows register delegated
    /// and Ed25519 keypairs on.
    ///
    /// Resolves to the test-injected manager when one was set via
    /// ``setInjectedExternalSigners(_:)``; otherwise to the kit's
    /// `externalSigners`. `nil` only before the kit is initialised in production
    /// (and never injected).
    var externalSigners: OZExternalSignerManager? {
        injectedExternalSigners ?? kit?.externalSigners
    }

    /// Returns true when the kit is initialised and Ed25519 external signing is
    /// available via `kit.externalSigners`.
    ///
    /// Components use this to enable the "Enter Key" affordance for Ed25519 signer
    /// rows in the picker.
    var isEd25519Available: Bool {
        kit != nil
    }

    /// Returns true when an external wallet connector is configured and is a real
    /// (non-no-op) wallet connector.
    ///
    /// Components use this to show or hide the "Connect Wallet" affordance in the
    /// signer picker. On macOS this always returns `false` because the macOS
    /// target injects a `NoOpWalletConnector`.
    var hasWalletAdapter: Bool {
        guard let connector = externalSignerAdapter?.walletConnector else { return false }
        return !(connector is NoOpWalletConnectorMarker)
    }
}
