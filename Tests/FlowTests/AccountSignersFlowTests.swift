// AccountSignersFlowTests.swift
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
// MARK: - Happy path
// ============================================================================

@Suite("AccountSignersFlow: Happy Path")
struct AccountSignersFlowHappyPathTests {

    @Test("Returns one entry per unique signer when only one rule exists")
    @MainActor
    func singleRule_returnsAllUnique() async throws {
        let ctxManager = MockContextRuleManager()
        ctxManager.result = TransferFixtures.contextRuleWithPasskeyAndDelegated()
        let state = ContextRuleFixtures.connectedState()
        let log = ActivityLogState()
        let flow = AccountSignersFlow(
            demoState: state,
            activityLog: log,
            contextRuleManager: ctxManager
        )

        let entries = try await flow.loadAccountSigners()
        #expect(entries.count == 2)
        // Each signer is referenced by exactly one rule.
        #expect(entries.allSatisfy { $0.contextRules.count == 1 })
    }

    @Test("Deduplicates the same signer across multiple rules and merges rule memberships")
    @MainActor
    func multipleRules_dedupesAndMerges() async throws {
        let passkey = ContextRuleFixtures.makePasskeySigner()
        let delegated = ContextRuleFixtures.makeDelegatedSigner()
        let ruleA = AccountSignerFixtures.rule(
            id: 1, name: "rule-a", signers: [passkey, delegated]
        )
        let ruleB = AccountSignerFixtures.rule(
            id: 2,
            name: "rule-b",
            signers: [passkey],
            contextType: .callContract(contractAddress: ContextRuleFixtures.contractId)
        )
        let flow = AccountSignerFixtures.makeFlow(rules: [ruleA, ruleB])
        let entries = try await flow.loadAccountSigners()

        #expect(entries.count == 2)
        let passkeyEntry = entries.first { $0.signer.uniqueKey == passkey.uniqueKey }
        #expect(passkeyEntry?.contextRules.count == 2)
        #expect(passkeyEntry?.contextRules.map(\.id).sorted() == [1, 2])
        let delegatedEntry = entries.first { $0.signer.uniqueKey == delegated.uniqueKey }
        #expect(delegatedEntry?.contextRules.count == 1)
        #expect(delegatedEntry?.contextRules.first?.id == 1)
    }

    @Test("Preserves insertion order of first signer appearance across rules")
    @MainActor
    func preservesInsertionOrder() async throws {
        let signerA = ContextRuleFixtures.makePasskeySigner(credId: "credA")
        let signerB = ContextRuleFixtures.makeDelegatedSigner(
            address: "GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5"
        )
        let signerC = ContextRuleFixtures.makeDelegatedSigner(
            address: "GAIH3ULLFQ4DGSECF2AR555KZ4KNDGEKN4AFI4SU2M7B43MGK3QJZNSR"
        )
        let ruleA = AccountSignerFixtures.rule(id: 1, name: "a", signers: [signerA, signerB])
        let ruleB = AccountSignerFixtures.rule(id: 2, name: "b", signers: [signerC])
        let flow = AccountSignerFixtures.makeFlow(rules: [ruleA, ruleB])

        let entries = try await flow.loadAccountSigners()
        #expect(entries.count == 3)
        #expect(entries[0].signer.uniqueKey == signerA.uniqueKey)
        #expect(entries[1].signer.uniqueKey == signerB.uniqueKey)
        #expect(entries[2].signer.uniqueKey == signerC.uniqueKey)
    }

    @Test("Logs success with N signers / M rules count")
    @MainActor
    func logsSuccess_withCorrectCounts() async throws {
        let ctxManager = MockContextRuleManager()
        ctxManager.result = TransferFixtures.contextRuleWithPasskeyAndDelegated()
        let log = ActivityLogState()
        let state = ContextRuleFixtures.connectedState()
        let flow = AccountSignersFlow(
            demoState: state,
            activityLog: log,
            contextRuleManager: ctxManager
        )

        _ = try await flow.loadAccountSigners()
        let messages = log.entries.map(\.message)
        #expect(messages.contains { $0.hasPrefix("Loaded 2 unique signers from 1 context rule.") })
    }

    @Test("Pluralizes singular signer + singular rule correctly")
    @MainActor
    func pluralizesSingular_correctly() async throws {
        let ruleId: UInt32 = 42
        let signer = ContextRuleFixtures.makePasskeySigner()
        let rule = OZParsedContextRule(
            id: ruleId,
            contextType: .defaultRule,
            name: "single",
            signers: [signer],
            signerIds: [0],
            policies: [],
            policyIds: [],
            validUntil: nil
        )
        let ctxManager = MockContextRuleManager()
        ctxManager.result = [rule]
        let log = ActivityLogState()
        let state = ContextRuleFixtures.connectedState()
        let flow = AccountSignersFlow(
            demoState: state,
            activityLog: log,
            contextRuleManager: ctxManager
        )

        _ = try await flow.loadAccountSigners()
        let messages = log.entries.map(\.message)
        #expect(messages.contains { $0.hasPrefix("Loaded 1 unique signer from 1 context rule.") })
    }
}

// ============================================================================
// MARK: - Failure / edge paths
// ============================================================================

@Suite("AccountSignersFlow: Failure / Edge")
struct AccountSignersFlowEdgeTests {

    @Test("Throws SmartAccountWalletException.NotConnected when wallet not connected")
    @MainActor
    func notConnected_throws() async {
        let state = DemoState()
        let flow = AccountSignersFlow(
            demoState: state,
            activityLog: ActivityLogState(),
            contextRuleManager: MockContextRuleManager()
        )
        await #expect(throws: (any Error).self) {
            _ = try await flow.loadAccountSigners()
        }
    }

    @Test("Throws underlying error on fetch failure")
    @MainActor
    func fetchFails_throws() async {
        let ctxManager = MockContextRuleManager()
        ctxManager.error = MockTransferNetworkError(detail: "rpc down")
        let state = ContextRuleFixtures.connectedState()
        let flow = AccountSignersFlow(
            demoState: state,
            activityLog: ActivityLogState(),
            contextRuleManager: ctxManager
        )
        await #expect(throws: (any Error).self) {
            _ = try await flow.loadAccountSigners()
        }
    }

    @Test("Returns empty array when no rules exist")
    @MainActor
    func noRules_returnsEmpty() async throws {
        let ctxManager = MockContextRuleManager()
        ctxManager.result = []
        let state = ContextRuleFixtures.connectedState()
        let flow = AccountSignersFlow(
            demoState: state,
            activityLog: ActivityLogState(),
            contextRuleManager: ctxManager
        )
        let entries = try await flow.loadAccountSigners()
        #expect(entries.isEmpty)
    }

    @Test("Returns empty array when rules exist but contain no signers")
    @MainActor
    func rulesWithoutSigners_returnsEmpty() async throws {
        let emptyRule = OZParsedContextRule(
            id: 1,
            contextType: .defaultRule,
            name: "empty",
            signers: [],
            signerIds: [],
            policies: [],
            policyIds: [],
            validUntil: nil
        )
        let ctxManager = MockContextRuleManager()
        ctxManager.result = [emptyRule]
        let state = ContextRuleFixtures.connectedState()
        let flow = AccountSignersFlow(
            demoState: state,
            activityLog: ActivityLogState(),
            contextRuleManager: ctxManager
        )
        let entries = try await flow.loadAccountSigners()
        #expect(entries.isEmpty)
    }
}

// ============================================================================
// MARK: - SignerEntry value type
// ============================================================================

@Suite("SignerEntry: Value Type")
struct SignerEntryTests {

    @Test("Init exposes signer and contextRules unchanged")
    @MainActor
    func init_exposesFields() {
        let signer = ContextRuleFixtures.makePasskeySigner()
        let rule = ContextRuleFixtures.defaultRule()
        let entry = SignerEntry(signer: signer, contextRules: [rule])
        #expect(entry.signer.uniqueKey == signer.uniqueKey)
        #expect(entry.contextRules.count == 1)
        #expect(entry.contextRules.first?.id == rule.id)
    }
}

// ============================================================================
// MARK: - AccountSignerFixtures
// ============================================================================

/// Shared helpers for the AccountSignersFlow tests so per-test bodies stay
/// within SwiftLint's `function_body_length` cap.
@MainActor
enum AccountSignerFixtures {

    /// Builds a `OZParsedContextRule` with positional signer ids.
    static func rule(
        id: UInt32,
        name: String,
        signers: [any OZSmartAccountSigner],
        contextType: OZContextRuleType = .defaultRule
    ) -> OZParsedContextRule {
        OZParsedContextRule(
            id: id,
            contextType: contextType,
            name: name,
            signers: signers,
            signerIds: Array(0..<UInt32(signers.count)),
            policies: [],
            policyIds: [],
            validUntil: nil
        )
    }

    /// Builds an `AccountSignersFlow` bound to a connected state and a mock
    /// context-rule manager configured to return `rules`.
    static func makeFlow(rules: [OZParsedContextRule]) -> AccountSignersFlow {
        let manager = MockContextRuleManager()
        manager.result = rules
        return AccountSignersFlow(
            demoState: ContextRuleFixtures.connectedState(),
            activityLog: ActivityLogState(),
            contextRuleManager: manager
        )
    }
}

// ============================================================================
// MARK: - Passkey confirmation
// ============================================================================

@Suite("AccountSignersFlow: Confirm on this device")
@MainActor
struct AccountSignersConfirmationTests {

    let credentials = MockPasskeyCredentials()
    let log = ActivityLogState()
    let other = ContextRuleFixtures.makePasskeySigner(credId: PasskeyConfirmationFixtures.otherCredentialId)

    private func makeFlow(
        rules: [OZParsedContextRule],
        state: DemoState = ContextRuleFixtures.connectedState()
    ) -> AccountSignersFlow {
        let manager = MockContextRuleManager()
        manager.result = rules
        return AccountSignersFlow(
            demoState: state,
            activityLog: log,
            contextRuleManager: manager,
            passkeyConfirmation: PasskeyConfirmationFixtures.make(state: state, log: log, credentials: credentials)
        )
    }

    private func confirmable(_ entries: [SignerEntry], _ signer: any OZSmartAccountSigner) -> String? {
        entries.first { $0.signer.uniqueKey == signer.uniqueKey }?.confirmableCredentialId
    }

    @Test("A passkey without a record gets the button; the connected passkey and a delegated signer do not")
    func otherPasskeyWithoutRecord() async throws {
        let connected = ContextRuleFixtures.makePasskeySigner()
        let delegated = ContextRuleFixtures.makeDelegatedSigner()
        let flow = makeFlow(rules: [
            AccountSignerFixtures.rule(id: 1, name: "a", signers: [connected, other, delegated])
        ])

        let entries = try await flow.loadAccountSigners()

        #expect(confirmable(entries, other) == PasskeyConfirmationFixtures.otherCredentialId)
        #expect(confirmable(entries, connected) == nil)
        #expect(confirmable(entries, delegated) == nil)
    }

    @Test("The passkey that created the connected wallet gets no button")
    func creatingPasskey() async throws {
        let wallet = try PasskeyConfirmationFixtures.createdWallet(of: other, credentials: credentials)
        let state = ContextRuleFixtures.connectedState(contractId: wallet)
        let flow = makeFlow(rules: [AccountSignerFixtures.rule(id: 1, name: "a", signers: [other])], state: state)

        let entries = try await flow.loadAccountSigners()

        #expect(confirmable(entries, other) == nil)
    }

    @Test(
        "Only a deployed record with a birth WASM hash for the connected wallet hides the button",
        arguments: [
            (OZCredentialDeploymentStatus.deployed, "aa" as String?, true, false),
            (.deployed, "aa", false, true),
            (.deployed, nil, true, true),
            (.pending, "aa", true, true)
        ]
    )
    func recordApproval(
        status: OZCredentialDeploymentStatus,
        birthWasmHash: String?,
        forConnectedWallet: Bool,
        showsButton: Bool
    ) async throws {
        let id = PasskeyConfirmationFixtures.otherCredentialId
        credentials.records[id] = PasskeyConfirmationFixtures.record(
            credentialId: id,
            contractId: forConnectedWallet ? ContextRuleFixtures.contractId : ContextRuleFixtures.verifier,
            status: status,
            birthWasmHash: birthWasmHash
        )
        let flow = makeFlow(rules: [AccountSignerFixtures.rule(id: 1, name: "a", signers: [other])])

        let entries = try await flow.loadAccountSigners()

        #expect(confirmable(entries, other) == (showsButton ? id : nil))
    }

    @Test("No button without a passkey connection")
    func headlessConnection() async throws {
        let state = DemoState()
        state.applyConnection(contractId: ContextRuleFixtures.contractId, credentialId: nil)
        let flow = makeFlow(rules: [AccountSignerFixtures.rule(id: 1, name: "a", signers: [other])], state: state)

        let entries = try await flow.loadAccountSigners()

        #expect(entries.count == 1)
        #expect(confirmable(entries, other) == nil)
    }

    @Test("A signer of another verifier gets no button")
    func otherVerifier() async throws {
        let foreign = BuilderFixtures.passkeySigner(credId: PasskeyConfirmationFixtures.otherCredentialId)
        let flow = makeFlow(rules: [AccountSignerFixtures.rule(id: 1, name: "a", signers: [foreign])])

        let entries = try await flow.loadAccountSigners()

        #expect(confirmable(entries, foreign) == nil)
    }

    @Test("A failed record lookup shows no button and logs the reason as info")
    func lookupFailure() async throws {
        credentials.getError = MockContextRuleNetworkError(detail: "storage locked")
        let flow = makeFlow(rules: [AccountSignerFixtures.rule(id: 1, name: "a", signers: [other])])

        let entries = try await flow.loadAccountSigners()

        #expect(confirmable(entries, other) == nil)
        #expect(log.entries.contains { $0.level == .info && $0.message.hasSuffix("on this device: storage locked") })
    }

    @Test("A cancelled lookup ends the load")
    func lookupCancellation() async throws {
        credentials.getError = CancellationError()
        let flow = makeFlow(rules: [AccountSignerFixtures.rule(id: 1, name: "a", signers: [other])])

        await #expect(throws: CancellationError.self) {
            _ = try await flow.loadAccountSigners()
        }
    }

    @Test("Confirming calls the SDK with the credential ID and logs the rule")
    func confirmSuccess() async throws {
        let id = PasskeyConfirmationFixtures.otherCredentialId
        credentials.confirmResult = PasskeyConfirmationFixtures.record(credentialId: id, contextRuleId: 4)
        let flow = makeFlow(rules: [])

        let outcome = await flow.confirmPasskey(credentialId: id)

        #expect(outcome == .confirmed(contextRuleId: 4))
        #expect(credentials.confirmCalls == [id])
        #expect(log.entries.contains {
            $0.level == .success && $0.message.hasSuffix("can now connect on this device (rule #4).")
        })
    }

    @Test("A confirmed passkey loses its button on the next load")
    func confirmThenReload() async throws {
        let id = PasskeyConfirmationFixtures.otherCredentialId
        credentials.confirmResult = PasskeyConfirmationFixtures.record(credentialId: id)
        let flow = makeFlow(rules: [AccountSignerFixtures.rule(id: 1, name: "a", signers: [other])])
        #expect(confirmable(try await flow.loadAccountSigners(), other) == id)

        _ = await flow.confirmPasskey(credentialId: id)

        #expect(confirmable(try await flow.loadAccountSigners(), other) == nil)
    }

    @Test("A refused confirmation returns the SDK message and logs it as an error")
    func confirmFailure() async throws {
        credentials.confirmError = SmartAccountValidationException.invalidInput(
            field: "credentialId", reason: "The passkey created the connected wallet"
        )
        let flow = makeFlow(rules: [])

        let outcome = await flow.confirmPasskey(credentialId: PasskeyConfirmationFixtures.otherCredentialId)

        guard case .failed(let message) = outcome else {
            Issue.record("Expected a failed outcome, got \(outcome)")
            return
        }
        #expect(message.contains("The passkey created the connected wallet"))
        #expect(log.entries.contains { $0.level == .error && $0.message.contains(message) })
    }

    @Test("A cancelled prompt is reported as cancelled")
    func confirmCancelled() async throws {
        credentials.confirmError = WebAuthnException.Cancelled(message: "User cancelled passkey ceremony.", cause: nil)
        let flow = makeFlow(rules: [])

        let outcome = await flow.confirmPasskey(credentialId: PasskeyConfirmationFixtures.otherCredentialId)

        #expect(outcome == .cancelled)
        #expect(!log.entries.contains { $0.level == .error })
    }
}
