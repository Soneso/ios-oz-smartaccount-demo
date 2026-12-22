// MainScreenFlowTests.swift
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
// MARK: - MainScreenFlowTests
// ============================================================================

/// Tests for `MainScreenFlow`.
///
/// Strategy:
/// - `initializeKit()` is tested via the happy path (providers injected →
///   kit stored in DemoState) and the failure path (nil provider → activity log
///   error entry). A dedicated error field is absent from `DemoState`.
/// - `refreshBalances()` reads balances through an injected `FakeBalanceFetcher`;
///   the tests cover the connection guard, a successful read and a failed read.
/// - `disconnect()` verifies that the state mirrors the kit afterwards, that a
///   teardown failure is logged, and that cancellation propagates.
/// - Screens-never-call-SDK rule: verified at the end of this file via a static
///   analysis substitute — a targeted grep assertion run inside the test process.
///
/// Running tests:
///   swift test --filter "MainScreenFlow"
/// to avoid hitting the network-based integration tests in the project.
@Suite("MainScreenFlow")
struct MainScreenFlowTests {

    // -------------------------------------------------------------------------
    // MARK: - Helpers
    // -------------------------------------------------------------------------

    /// Builds a `DemoState` with the real platform providers injected.
    ///
    /// Uses `OZInMemoryStorageAdapter` so tests do not write to the Keychain and
    /// a real `AppleWebAuthnProvider`. Throws when the Associated Domains
    /// entitlement is unavailable in the test host, which is expected and
    /// acceptable — tests that require a provider handle the skip at the call site.
    @MainActor
    private func makeDemoState(withProviders: Bool = true) throws -> DemoState {
        let state = DemoState()
        if withProviders {
            do {
                let provider = try AppleWebAuthnProvider.create(
                    rpId: DemoConfig.defaultRpId,
                    rpName: DemoConfig.rpName
                )
                state.setWebAuthnProvider(provider)
            } catch {
                // AppleWebAuthnProvider may throw in a unit-test host that lacks the
                // Associated Domains entitlement. This is expected and acceptable;
                // initializeKit() surfaces the error in the activity log.
                // For the happy-path test, we skip if the provider cannot be built.
                throw error
            }
            state.setStorage(OZInMemoryStorageAdapter())
        }
        return state
    }

    // -------------------------------------------------------------------------
    // MARK: - initializeKit() — missing provider failure path
    // -------------------------------------------------------------------------

    @Test("initializeKit logs an error when WebAuthn provider is nil")
    @MainActor
    func kitInitFailsWhenProviderMissing() async {
        // Arrange: DemoState with no provider injected.
        let state = DemoState()
        // Storage present, WebAuthn provider absent.
        state.setStorage(OZInMemoryStorageAdapter())

        let log = ActivityLogState()
        let flow = MainScreenFlow(demoState: state, activityLog: log)

        // Act
        await flow.initializeKit()

        // Assert: activity log contains at least one error entry.
        let errorEntries = log.entries.filter { $0.level == .error }
        #expect(!errorEntries.isEmpty, "Expected at least one error log entry")

        // Assert: error message is actionable.
        let hasProviderMessage = errorEntries.contains {
            $0.message.contains("provider") || $0.message.contains("WebAuthn")
        }
        #expect(hasProviderMessage, "Error message should reference 'provider' or 'WebAuthn'")

        // Assert: kit is not stored after a failed init.
        #expect(state.kit == nil)
    }

    @Test("initializeKit logs an error when storage is nil")
    @MainActor
    func kitInitFailsWhenStorageMissing() async {
        // Arrange: DemoState with no storage injected.
        let state = DemoState()
        // Storage absent, WebAuthn provider present or absent — both produce the same
        // guard failure when storage is checked after provider.
        // We do not set any provider here; the provider check fires first.
        let log = ActivityLogState()
        let flow = MainScreenFlow(demoState: state, activityLog: log)

        await flow.initializeKit()

        // Activity log must have at least one error entry.
        #expect(log.entries.contains { $0.level == .error })

        // Kit must remain nil.
        #expect(state.kit == nil)
    }

    // -------------------------------------------------------------------------
    // MARK: - initializeKit() — re-entrancy guard
    // -------------------------------------------------------------------------

    @Test("initializeKit is idempotent when kit is already initialised")
    @MainActor
    func kitInitIsIdempotent() async throws {
        // Arrange: pre-populate DemoState with a kit so the guard fires immediately.
        let state = DemoState()
        state.setStorage(OZInMemoryStorageAdapter())

        // Build a minimal kit directly and inject it.
        let config = try OZSmartAccountConfig(
            rpcUrl: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase,
            accountWasmHash: DemoConfig.accountWasmHash,
            webauthnVerifierAddress: DemoConfig.webauthnVerifierAddress,
            storage: OZInMemoryStorageAdapter()
        )
        let existingKit = OZSmartAccountKit.create(config: config)
        state.setKit(existingKit)

        let log = ActivityLogState()
        let initialEntryCount = log.entries.count
        let flow = MainScreenFlow(demoState: state, activityLog: log)

        // Act: call initializeKit() when a kit already exists.
        await flow.initializeKit()

        // Assert: no additional activity log entries were added (early return).
        #expect(log.entries.count == initialEntryCount, "No log entries should be added when kit is already present")

        // Assert: the kit in DemoState is still the original.
        #expect(state.kit === existingKit)
    }

    // -------------------------------------------------------------------------
    // MARK: - disconnect()
    // -------------------------------------------------------------------------

    @Test("disconnect clears connection state, preserves kit, logs info entry")
    @MainActor
    func disconnectClearsStateAndLogs() async throws {
        // Arrange: build a kit and connect a fake wallet state.
        let state = DemoState()
        state.setStorage(OZInMemoryStorageAdapter())
        let config = try OZSmartAccountConfig(
            rpcUrl: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase,
            accountWasmHash: DemoConfig.accountWasmHash,
            webauthnVerifierAddress: DemoConfig.webauthnVerifierAddress,
            storage: OZInMemoryStorageAdapter()
        )
        let kit = OZSmartAccountKit.create(config: config)
        state.setKit(kit)
        state.applyConnection(
            contractId: "CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF",
            credentialId: "dummyCredential"
        )
        state.setXlmBalance("10.0")
        state.setDemoTokenBalance("500.0")

        let log = ActivityLogState()
        let flow = MainScreenFlow(demoState: state, activityLog: log)

        // Act
        try await flow.disconnect()

        // Assert: kit survives so the user can immediately reconnect; only the
        // connection-state and balance display fields are cleared.
        #expect(state.kit === kit, "Kit instance must survive disconnect")
        #expect(!state.isConnected, "Should be disconnected after disconnect")
        #expect(state.xlmBalance == nil, "XLM balance should be nil after disconnect")
        #expect(state.demoTokenBalance == nil, "DEMO balance should be nil after disconnect")

        // Assert: activity log has a disconnect info entry.
        #expect(log.entries.contains { entry in
            entry.level == .info && entry.message.lowercased().contains("disconnect")
        }, "Expected a disconnect log entry")
    }

    @Test("disconnect from disconnected state logs a message without error")
    @MainActor
    func disconnectFromDisconnectedStateIsNoop() async throws {
        // Arrange: no kit, no wallet.
        let state = DemoState()
        let log = ActivityLogState()
        let flow = MainScreenFlow(demoState: state, activityLog: log)

        // Act: disconnect when already disconnected.
        try await flow.disconnect()

        // Assert: no error entries — disconnect is always a no-op when already clean.
        #expect(!log.entries.contains { $0.level == .error })
    }

    @Test("A failed disconnect is logged and the state keeps the connection the kit still holds")
    @MainActor
    func disconnectFailureMirrorsKit() async throws {
        let ops = MockConnectionOperations()
        ops.disconnectError = ReferenceError("teardown failed")
        ops.connectionAfterDisconnect = WalletConnectionFixtures.connection()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        try await deps.mainFlow.disconnect()

        #expect(deps.state.contractId == WalletConnectionFixtures.contractId)
        #expect(deps.state.xlmBalance == "12.0")
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [
            "Disconnect failed: teardown failed"
        ])
        #expect(!deps.log.entries.contains { $0.message == "Wallet disconnected." })
    }

    @Test("A cancelled disconnect propagates after mirroring the kit's connection")
    @MainActor
    func disconnectCancellationPropagates() async throws {
        let ops = MockConnectionOperations()
        ops.disconnectError = CancellationError()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)

        await #expect(throws: CancellationError.self) {
            try await deps.mainFlow.disconnect()
        }

        WalletConnectionFixtures.expectDisconnected(deps.state)
        #expect(ops.disconnectCallCount == 1)
        #expect(!deps.log.entries.contains { $0.level == .error })
    }

    // -------------------------------------------------------------------------
    // MARK: - refreshBalances() guard paths
    // -------------------------------------------------------------------------

    @Test("refreshBalances exits early when wallet is not connected")
    @MainActor
    func refreshBalancesExitsWhenDisconnected() async {
        let state = DemoState()
        let log = ActivityLogState()
        let flow = MainScreenFlow(demoState: state, activityLog: log)

        let countBefore = log.entries.count

        // Act: refresh without a connected wallet.
        await flow.refreshBalances()

        // Assert: no log entries added (early return path).
        #expect(log.entries.count == countBefore, "refreshBalances should not log when disconnected")
    }

    @Test("refreshBalances proceeds on connection state alone, independent of the kit")
    @MainActor
    func refreshBalancesRunsWithoutKit() async {
        // Arrange: connected state without a kit. Balance fetching does not
        // depend on the kit, so the only gate is the connection guard.
        let contractId = "CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF"
        let state = DemoState()
        state.applyConnection(contractId: contractId, credentialId: "cred")
        // Kit is deliberately left nil; refreshBalances must still proceed.

        let log = ActivityLogState()
        let balances = FakeBalanceFetcher()
        let flow = MainScreenFlow(demoState: state, activityLog: log, fetchBalance: balances.fetch)

        await flow.refreshBalances()

        #expect(balances.reads.map(\.contract) == [DemoConfig.nativeTokenContract])
        #expect(balances.reads.map(\.account) == [contractId])
        #expect(state.xlmBalance == "100.0")
        #expect(log.entries.contains { $0.message.contains("Refreshing balances") },
                "refreshBalances should log its start marker when connected")
        #expect(log.entries.contains { $0.message.contains("Balances refreshed") },
                "refreshBalances should run to completion when connected")
    }

    @Test("refreshBalances logs a failed read and keeps the previous label")
    @MainActor
    func refreshBalancesLogsFailedRead() async {
        let state = DemoState()
        state.applyConnection(contractId: WalletConnectionFixtures.contractId, credentialId: "cred")
        state.setXlmBalance("12.0")
        let log = ActivityLogState()
        let balances = FakeBalanceFetcher()
        balances.errors[DemoConfig.nativeTokenContract] = ReferenceError("rpc unavailable")
        let flow = MainScreenFlow(demoState: state, activityLog: log, fetchBalance: balances.fetch)

        await flow.refreshBalances()

        #expect(state.xlmBalance == "12.0")
        #expect(log.entries.filter { $0.level == .error }.map(\.message) == [
            "Failed to refresh balance: rpc unavailable"
        ])
    }

    // -------------------------------------------------------------------------
    // MARK: - BootstrapError formatting
    // -------------------------------------------------------------------------

    @Test("BootstrapError.providerMissing has an actionable localizedDescription")
    func providerMissingErrorDescription() throws {
        let err = BootstrapError.providerMissing("WebAuthn provider was not injected.")
        let desc = err.errorDescription
        #expect(desc != nil)
        let message = try #require(desc)
        #expect(message.contains("provider") || message.contains("not"),
                "BootstrapError description should reference 'provider' or 'not'")
    }

    // BalanceFetchError formatting tests are in Tests/UtilTests/SACBalanceFetcherTests.swift.
    // DemoState bootstrap-error (activity-log-only) tests are in
    // Tests/StateTests/DemoStateBootstrapErrorTest.swift.

    // -------------------------------------------------------------------------
    // MARK: - Screens-never-call-SDK guard
    // -------------------------------------------------------------------------

    @Test("iOS and macOS screen files contain no direct SDK calls or accessor reach-through")
    func screenFilesContainNoSdkCalls() throws {
        // Architecture rule: screens must delegate all SDK interactions to flow
        // classes. The deny-list covers:
        // 1. Type-name patterns — direct SDK type use in screen files.
        // 2. Property-accessor reach-through — `kit.walletOperations.` etc.
        //
        // #filePath is the compile-time absolute path of this source file.
        // Stripping three components yields the repo root.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // → FlowTests/
            .deletingLastPathComponent() // → Tests/
            .deletingLastPathComponent() // → <repo root>

        let screenDirectories: [URL] = [
            repoRoot.appendingPathComponent("Sources-iOS/Screens"),
            repoRoot.appendingPathComponent("Sources-macOS/Screens")
        ]

        let violations = Self.findSdkViolations(in: screenDirectories)

        // Issue.record and #expect take Comment? (string literals), not String
        // expressions. Log the details via a separate print-style guard first so
        // the failure message is actionable when the test host stdout is captured.
        for violation in violations {
            Issue.record("Arch violation: \(violation)")
        }
        #expect(violations.isEmpty)
    }

    /// Returns violation strings for any screen file that contains a forbidden pattern.
    ///
    /// Separated from the test body so the test itself stays within the 40-line limit.
    private static func findSdkViolations(in screenDirectories: [URL]) -> [String] {
        let forbiddenPatterns: [String] = [
            // Type-name reach-through.
            "OZSmartAccountKit", "OZWalletOperations", "OZTransactionOperations",
            "OZContextRuleManager", "OZPolicyManager", "OZSignerManager",
            "OZCredentialManager", "OZMultiSignerManager", "OZExternalSignerManager",
            "SorobanServer", "SorobanContractParser",
            // Property-accessor reach-through.
            ".walletOperations.", ".transactionOperations.", ".contextRuleManager.",
            ".policyManager.", ".signerManager.", ".credentialManager.",
            ".multiSignerManager.", ".externalSigners."
        ]
        var violations: [String] = []
        let fileManager = FileManager.default
        for screenDir in screenDirectories {
            guard let enumerator = fileManager.enumerator(atPath: screenDir.path) else {
                violations.append("Guard test setup is broken — directory not found: \(screenDir.path)")
                continue
            }
            while let relativePath = enumerator.nextObject() as? String {
                guard relativePath.hasSuffix(".swift") else { continue }
                let fullPath = screenDir.appendingPathComponent(relativePath).path
                guard let contents = try? String(contentsOfFile: fullPath, encoding: .utf8) else {
                    continue
                }
                for pattern in forbiddenPatterns where contents.contains(pattern) {
                    violations.append("\(fullPath) contains '\(pattern)'")
                }
            }
        }
        return violations
    }
}

// ============================================================================
// MARK: - Balance refresh across a connection change
// ============================================================================

/// The balance refresh runs outside the connection lock; a balance read for a
/// wallet that is no longer connected must not reach `DemoState`.
@Suite("MainScreenFlow: balance refresh across a connection change")
struct MainScreenFlowBalanceScopeTests {

    @Test("A balance that arrives after Disconnect is dropped")
    @MainActor
    func refreshDropsBalanceAfterDisconnect() async throws {
        let ops = MockConnectionOperations()
        let suspension = TestSuspension()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)
        deps.balances.suspension = suspension

        let refresh = Task { await deps.mainFlow.refreshBalances() }
        await suspension.waitUntilReached()
        try await deps.mainFlow.disconnect()
        suspension.release()
        await refresh.value

        WalletConnectionFixtures.expectDisconnected(deps.state)
        #expect(!deps.log.entries.contains { $0.message == "Balances refreshed." })
    }

    @Test("A DEMO balance that arrives after Disconnect is dropped")
    @MainActor
    func demoBalanceDroppedAfterDisconnect() async throws {
        let ops = MockConnectionOperations()
        let suspension = TestSuspension()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)
        deps.state.setDemoTokenContractId(WalletConnectionFixtures.contractId2)
        deps.balances.suspension = suspension

        let refresh = Task { try await deps.mainFlow.updateDemoTokenBalance() }
        await suspension.waitUntilReached()
        try await deps.mainFlow.disconnect()
        suspension.release()
        try await refresh.value

        #expect(deps.state.demoTokenBalance == nil)
    }

    @Test("A balance that arrives after another wallet connected is dropped")
    @MainActor
    func refreshDropsBalanceAfterAnotherConnection() async throws {
        let ops = MockConnectionOperations()
        let suspension = TestSuspension()
        let deps = WalletConnectionFixtures.makeFlow(ops: ops)
        WalletConnectionFixtures.connectWithBalances(ops: ops, state: deps.state)
        deps.balances.suspension = suspension

        let refresh = Task { await deps.mainFlow.refreshBalances() }
        await suspension.waitUntilReached()
        let other = WalletConnectionFixtures.contractId2
        ops.connectWalletResult = WalletConnectionFixtures.makeConnectedResult(contractId: other)
        ops.connectionAfterConnect = WalletConnectionFixtures.connection(contractId: other)
        deps.balances.balances[DemoConfig.nativeTokenContract] = 50_000_000
        _ = try await deps.flow.connectWithPasskey()
        deps.balances.balances[DemoConfig.nativeTokenContract] = FakeBalanceFetcher.defaultXlmBaseUnits
        suspension.release()
        await refresh.value

        #expect(deps.state.contractId == other)
        #expect(deps.state.xlmBalance == "5.0")
    }
}

// ============================================================================
// MARK: - App start
// ============================================================================

/// `start()` runs without any screen: the root view calls it once per window.
@Suite("MainScreenFlow: app start")
@MainActor
struct MainScreenFlowStartTests {

    /// Storage holding an expired session. A restore clears and reports it when this
    /// device approved its wallet, and keeps it without a credential record.
    private static func storageWithExpiredSession(approved: Bool = true) async throws -> OZInMemoryStorageAdapter {
        let storage = OZInMemoryStorageAdapter()
        if approved {
            try await storage.save(credential: OZStoredCredential(
                credentialId: WalletConnectionFixtures.credentialId,
                publicKey: WalletCreationFixtures.validPublicKey,
                contractId: WalletConnectionFixtures.contractId,
                deploymentStatus: .deployed,
                birthWasmHash: DemoConfig.accountWasmHash
            ))
        }
        try await storage.saveSession(OZStoredSession(
            credentialId: WalletConnectionFixtures.credentialId,
            contractId: WalletConnectionFixtures.contractId,
            connectedAt: 1_000,
            expiresAt: 2_000
        ))
        return storage
    }

    private static func state(storage: OZInMemoryStorageAdapter) -> DemoState {
        let state = DemoState()
        state.setWebAuthnProvider(MockWebAuthnProvider())
        state.setStorage(storage)
        return state
    }

    @Test("The start creates the kit, restores the saved session and settles")
    func startRestoresAndSettles() async throws {
        let storage = try await Self.storageWithExpiredSession()
        let state = Self.state(storage: storage)
        let log = ActivityLogState()

        await MainScreenFlow(demoState: state, activityLog: log).start()

        #expect(state.kit != nil)
        #expect(try await storage.getSession() == nil)
        #expect(!state.isConnected)
        #expect(!state.isRestoringSession)
        #expect(await eventually { log.entries.contains { $0.message.hasPrefix("Session expired for ") } })
        #expect(!log.entries.contains { $0.message.hasPrefix("Session restore failed") })
    }

    @Test("The start saves and shows the wallet of a session the kit does not restore")
    func startSavesUnrestoredSessionWallet() async throws {
        let storage = try await Self.storageWithExpiredSession(approved: false)
        let state = Self.state(storage: storage)
        let store = InMemoryEarlierWalletStore()
        state.setEarlierWalletStore(store)

        await MainScreenFlow(demoState: state, activityLog: ActivityLogState()).start()

        #expect(store.load() == WalletConnectionFixtures.earlierWallet)
        #expect(state.earlierWallet == WalletConnectionFixtures.earlierWallet)
        #expect(try await storage.getSession() != nil)
    }

    @Test("A start whose kit cannot be created settles")
    func failedInitSettles() async {
        let state = DemoState()
        state.setStorage(OZInMemoryStorageAdapter())

        await MainScreenFlow(demoState: state, activityLog: ActivityLogState()).start()

        #expect(state.kit == nil)
        #expect(!state.isRestoringSession)
    }

    @Test("A start with an existing kit restores the saved session and settles")
    func existingKitRestoresAndSettles() async throws {
        let storage = try await Self.storageWithExpiredSession()
        let state = Self.state(storage: storage)
        let config = try MainScreenFlow.makeKitConfig(
            webAuthnProvider: state.webAuthnProvider,
            storage: storage,
            walletAdapter: nil,
            ed25519Adapter: nil
        )
        let kit = OZSmartAccountKit.create(config: config)
        state.setKit(kit)

        await MainScreenFlow(demoState: state, activityLog: ActivityLogState()).start()

        #expect(state.kit === kit)
        #expect(try await storage.getSession() == nil)
        #expect(!state.isRestoringSession)
    }

    @Test("A second caller joins the running start; cancelling the first caller does not end it")
    func secondCallerJoinsRunningStart() async throws {
        let storage = SuspendingSessionStorage(try await Self.storageWithExpiredSession())
        let suspension = TestSuspension()
        storage.suspension = suspension
        let state = DemoState()
        state.setWebAuthnProvider(MockWebAuthnProvider())
        state.setStorage(storage)
        let log = ActivityLogState()
        let done = Box<[String]>([])

        let first = Task { @MainActor in
            await MainScreenFlow(demoState: state, activityLog: log).start()
            done.value.append("first")
        }
        await suspension.waitUntilReached()
        let second = Task { @MainActor in
            await MainScreenFlow(demoState: state, activityLog: log).start()
            done.value.append("second")
        }
        for _ in 0..<100 { await Task.yield() }
        #expect(storage.sessionReads == 1)
        #expect(done.value.isEmpty)
        #expect(state.isRestoringSession)

        first.cancel()
        suspension.release()
        await first.value
        await second.value

        // One restore of an expired session reads it twice: to restore it, and
        // again before it ends it. A second restore would read it again.
        #expect(storage.sessionReads == 2)
        #expect(Set(done.value) == ["first", "second"])
        #expect(try await storage.getSession() == nil)
        #expect(log.entries.filter { $0.message == "Smart account kit initialised." }.count == 1)
        #expect(!state.isRestoringSession)
    }
}

// ============================================================================
// MARK: - SuspendingSessionStorage
// ============================================================================

/// In-memory storage whose first session read waits for ``suspension`` and that
/// counts the session reads.
private final class SuspendingSessionStorage: OZStorageAdapter, @unchecked Sendable {

    private let inner: OZInMemoryStorageAdapter
    var suspension: TestSuspension?
    private(set) var sessionReads = 0

    init(_ inner: OZInMemoryStorageAdapter) {
        self.inner = inner
    }

    func getSession() async throws -> OZStoredSession? {
        sessionReads += 1
        if let suspension {
            self.suspension = nil
            await suspension.suspend()
        }
        return try await inner.getSession()
    }

    func save(credential: OZStoredCredential) async throws { try await inner.save(credential: credential) }
    func get(credentialId: String) async throws -> OZStoredCredential? { try await inner.get(credentialId: credentialId) }
    func getByContract(contractId: String) async throws -> [OZStoredCredential] {
        try await inner.getByContract(contractId: contractId)
    }
    func getAll() async throws -> [OZStoredCredential] { try await inner.getAll() }
    func delete(credentialId: String) async throws { try await inner.delete(credentialId: credentialId) }
    func update(credentialId: String, updates: OZStoredCredentialUpdate) async throws {
        try await inner.update(credentialId: credentialId, updates: updates)
    }
    func clear() async throws { try await inner.clear() }
    func saveSession(_ session: OZStoredSession) async throws { try await inner.saveSession(session) }
    func clearSession() async throws { try await inner.clearSession() }
}
