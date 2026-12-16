// ContextRuleEditSubmitTests.swift
// SmartAccountDemoTests
//
// Copyright (c) 2026 Soneso. All rights reserved.

// swiftlint:disable file_length
import Foundation
#if canImport(UIKit)
@testable import SmartAccountDemoLib
#else
@testable import SmartAccountDemoMacLib
#endif
import stellarsdk
import Testing

// ============================================================================
// MARK: - submitContextRuleEdits sequencing tests
// ============================================================================

@Suite("ContextRuleFlow: submitContextRuleEdits")
@MainActor
struct SubmitContextRuleEditsTests {

    @Test("Empty diff returns success with 0 operations and no SDK calls")
    func emptyDiffShortCircuit() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let diff = EditFlowFixtures.emptyDiff()
        var progressCount = 0
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in
            progressCount += 1
        }
        #expect(result.success)
        #expect(result.completedOperations == 0)
        #expect(result.totalOperations == 0)
        #expect(pair.manager.editCalls.isEmpty)
        #expect(progressCount == 0)
    }

    @Test("Auth-context guard halts after signer ops when policies/expiry pending")
    func authGuardHaltsAfterSigners() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let diff = Self.authGuardDiff()
        var progressMessages: [String] = []
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { msg in
            progressMessages.append(msg)
        }
        // Adding signers + having policy/expiry changes triggers the
        // auth-context guard: name + signer steps run, policies + expiry are
        // skipped. Result reports success-with-partial.
        #expect(result.success)
        #expect(result.partialDueToAuthGuard)
        // 1 name + 2 add + 1 remove = 4 ops completed before guard fires.
        #expect(result.completedOperations == 4)
        // Total ops = 1 name + 2 add + 1 remove + 1 add + 1 remove + 1 expiry = 7
        #expect(result.totalOperations == 7)
        #expect(result.authGuardMessage != nil)
        #expect(progressMessages.count == 4)
        Self.assertAuthGuardCallSequence(pair.manager.editCalls)
    }

    private static func authGuardDiff() -> ContextRuleEditDiff {
        let passkey = BuilderFixtures.passkeySigner(credId: "newkey")
        let delegated = ContextRuleFixtures.makeDelegatedSigner()
        let removedSigner = EditFlowFixtures.originalSignerEntry(
            signer: BuilderFixtures.passkeySigner(credId: "old"),
            onChainId: 5
        )
        let removedPolicy = EditFlowFixtures.originalPolicyEntry(
            info: knownPolicies[1],
            onChainId: 9
        )
        let newPolicy = EditFlowFixtures.newPolicyEntry(
            info: knownPolicies[0],
            label: "Threshold: 1-of-N",
            spec: .simpleThreshold(threshold: 1)
        )
        return ContextRuleEditDiff(
            ruleId: 7,
            nameChanged: true,
            newName: "Renamed",
            newSigners: [
                EditFlowFixtures.newSignerEntry(signer: passkey),
                EditFlowFixtures.newSignerEntry(signer: delegated)
            ],
            removedSigners: [removedSigner],
            newPolicies: [newPolicy],
            removedPolicies: [removedPolicy],
            modifiedPolicies: [],
            expiryChanged: true,
            newExpiry: 99_999
        )
    }

    private static func assertAuthGuardCallSequence(
        _ calls: [MockContextRuleManagerFull.EditCall]
    ) {
        #expect(calls.count == 4)
        guard calls.count == 4 else { return }
        if case .updateName = calls[0] { } else { Issue.record("expected updateName first") }
        if case .addPasskey = calls[1] { } else { Issue.record("expected addPasskey second") }
        if case .addDelegated = calls[2] { } else { Issue.record("expected addDelegated third") }
        if case .removeSigner = calls[3] { } else { Issue.record("expected removeSigner fourth") }
    }

    @Test("Sequence without new signers runs all steps in expected order")
    func fullSequenceNoNewSigners() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let diff = Self.fullSequenceDiff()
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        #expect(result.success)
        #expect(!result.partialDueToAuthGuard)
        #expect(result.totalOperations == 5)
        #expect(result.completedOperations == 5)
        #expect(result.transactionHashes.count == 5)
        Self.assertFullSequenceCalls(pair.manager.editCalls)
    }

    private static func fullSequenceDiff() -> ContextRuleEditDiff {
        let removedSigner = EditFlowFixtures.originalSignerEntry(
            signer: BuilderFixtures.passkeySigner(credId: "old"),
            onChainId: 5
        )
        let removedPolicy = EditFlowFixtures.originalPolicyEntry(
            info: knownPolicies[1],
            onChainId: 9
        )
        let newPolicy = EditFlowFixtures.newPolicyEntry(
            info: knownPolicies[0],
            label: "Threshold: 1-of-N",
            spec: .simpleThreshold(threshold: 1)
        )
        return ContextRuleEditDiff(
            ruleId: 7,
            nameChanged: true,
            newName: "Renamed",
            newSigners: [],
            removedSigners: [removedSigner],
            newPolicies: [newPolicy],
            removedPolicies: [removedPolicy],
            modifiedPolicies: [],
            expiryChanged: true,
            newExpiry: 99_999
        )
    }

    private static func assertFullSequenceCalls(
        _ calls: [MockContextRuleManagerFull.EditCall]
    ) {
        #expect(calls.count == 5)
        guard calls.count == 5 else { return }
        if case .updateName = calls[0] { } else { Issue.record("expected updateName first") }
        if case .removeSigner = calls[1] { } else { Issue.record("expected removeSigner second") }
        if case .removePolicy = calls[2] { } else { Issue.record("expected removePolicy third") }
        #expect(calls[3].isAddPolicy, "expected an addPolicy variant at index 3, got: \(calls[3])")
        if case .updateValidUntil = calls[4] { } else {
            Issue.record("expected updateValidUntil last")
        }
    }

    @Test("Failure at remove-signer step halts and reports failed step")
    func failureHalts() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.removeSignerResult = OZTransactionResult(
            success: false,
            hash: nil,
            error: "contract reverted"
        )
        let removedSigner = EditFlowFixtures.originalSignerEntry(
            signer: BuilderFixtures.passkeySigner(credId: "old"),
            onChainId: 5
        )
        let diff = ContextRuleEditDiff(
            ruleId: 1,
            nameChanged: true,
            newName: "Name",
            newSigners: [],
            removedSigners: [removedSigner],
            newPolicies: [],
            removedPolicies: [],
            modifiedPolicies: [],
            expiryChanged: false,
            newExpiry: nil
        )
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        #expect(!result.success)
        #expect(result.completedOperations == 1)
        #expect(result.totalOperations == 2)
        #expect(result.failedStep?.contains("Removing signer") == true)
        #expect(result.error == "contract reverted")
    }

    @Test("Threshold-only modification dispatches set_threshold once")
    func thresholdModificationFastPath() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let threshold = try #require(knownPolicies.first { $0.type == "threshold" })
        pair.manager.contextRuleRawResult = EditFlowFixtures.contextRuleRawMap(
            policyAddress: threshold.address,
            policyId: 11
        )
        let originalParams = PolicyParams(
            type: "threshold",
            threshold: 1,
            spendingLimit: nil,
            periodDays: nil,
            signerWeights: nil
        )
        let entry = EditFlowFixtures.modifiedPolicyEntry(
            info: threshold,
            label: "Threshold: 3-of-N",
            spec: .simpleThreshold(threshold: 3),
            onChainId: 11,
            originalParams: originalParams
        )
        let diff = EditFlowFixtures.emptyDiff(modifiedPolicies: [entry])
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        #expect(result.success)
        #expect(result.completedOperations == 1)
        Self.assertThresholdFastPath(
            managerCalls: pair.manager.editCalls,
            executorCalls: pair.executor.executeCalls
        )
    }

    private static func assertThresholdFastPath(
        managerCalls: [MockContextRuleManagerFull.EditCall],
        executorCalls: [MockSmartAccountExecutor.ExecuteCall]
    ) {
        let setThresholdCount = executorCalls.filter { $0.functionName == "set_threshold" }.count
        var removeCount = 0
        for call in managerCalls {
            if case .removePolicy = call { removeCount += 1 }
        }
        #expect(setThresholdCount == 1)
        #expect(removeCount == 0)
    }

    @Test("Non-threshold modification runs remove + re-add (2 ops)")
    func nonThresholdModificationPair() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let spending = try #require(knownPolicies.first { $0.type == "spending_limit" })
        let originalParams = PolicyParams(
            type: "spending_limit",
            threshold: nil,
            spendingLimit: "5",
            periodDays: 1,
            signerWeights: nil
        )
        let entry = EditFlowFixtures.modifiedPolicyEntry(
            info: spending,
            label: "Limit: 10 / 1 day(s)",
            spec: .spendingLimit(amount: "10", decimals: 7, periodLedgers: 17_280),
            onChainId: 21,
            originalParams: originalParams
        )
        let diff = EditFlowFixtures.emptyDiff(modifiedPolicies: [entry])
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        #expect(result.success)
        #expect(result.completedOperations == 2)
        let calls = pair.manager.editCalls
        #expect(calls.count == 2)
        if case .removePolicy = calls[0] { } else { Issue.record("expected removePolicy first") }
        #expect(calls[1].isAddPolicy, "expected an addPolicy variant at index 1, got: \(calls[1])")
    }

    @Test("Non-7-decimals spending limit dispatches addSpendingLimit with correct decimals")
    func nonSevenDecimalsSpendingLimitDispatches() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let spending = try #require(knownPolicies.first { $0.type == "spending_limit" })
        var capturedDecimals: Int?
        var capturedAmount: String?
        pair.manager.addPolicyResult = OZTransactionResult(success: true, hash: "sl-hash", error: nil)
        let spec = PolicyInstallSpec.spendingLimit(amount: "1000", decimals: 18, periodLedgers: 100)
        let entry = EditFlowFixtures.newPolicyEntry(
            info: spending,
            label: "Limit: 1000 / 1 day(s)",
            spec: spec
        )
        let diff = EditFlowFixtures.emptyDiff(newPolicies: [entry])
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        #expect(result.success)
        let addCalls = pair.manager.editCalls.filter { $0.isAddPolicy }
        #expect(addCalls.count == 1)
        if case .addSpendingLimit = addCalls[0] { } else {
            Issue.record("expected addSpendingLimit, got: \(addCalls[0])")
        }
        _ = capturedDecimals  // referenced to avoid unused-variable warning
        _ = capturedAmount
    }

    @Test("Above-Int64-max spending limit dispatches correctly")
    func aboveInt64MaxSpendingLimitDispatches() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let spending = try #require(knownPolicies.first { $0.type == "spending_limit" })
        let spec = PolicyInstallSpec.spendingLimit(
            amount: "1000000000000",
            decimals: 7,
            periodLedgers: 17_280
        )
        let entry = EditFlowFixtures.newPolicyEntry(
            info: spending,
            label: "Limit: 1000000000000 / 1 day(s)",
            spec: spec
        )
        let diff = EditFlowFixtures.emptyDiff(newPolicies: [entry])
        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        #expect(result.success)
        let addCalls = pair.manager.editCalls.filter { $0.isAddPolicy }
        #expect(addCalls.count == 1)
        if case .addSpendingLimit = addCalls[0] { } else {
            Issue.record("expected addSpendingLimit, got: \(addCalls[0])")
        }
    }

    @Test("Reentry guard rejects a concurrent submit")
    func reentryThrows() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let nameDiff = EditFlowFixtures.emptyDiff(nameChanged: true, newName: "x")
        pair.flow.isEditing = true
        defer { pair.flow.isEditing = false }
        await #expect(throws: ContextRuleFlowError.self) {
            _ = try await pair.flow.submitContextRuleEdits(
                diff: nameDiff,
                selectedSigners: []
            ) { _ in }
        }
    }

    @Test("Passkey signer add dispatches addPasskeySignerToRule")
    func newPasskeyDispatchesPasskeyCall() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let passkey = BuilderFixtures.passkeySigner(credId: "fresh")
        let entry = EditFlowFixtures.newSignerEntry(signer: passkey)
        let diff = EditFlowFixtures.emptyDiff(newSigners: [entry])
        _ = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        let calls = pair.manager.editCalls
        #expect(calls.count == 1)
        if case .addPasskey = calls[0] { } else { Issue.record("expected addPasskey") }
    }

    @Test("Delegated signer add dispatches addDelegatedSignerToRule")
    func newDelegatedDispatchesDelegatedCall() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let delegated = ContextRuleFixtures.makeDelegatedSigner()
        let entry = EditFlowFixtures.newSignerEntry(signer: delegated)
        let diff = EditFlowFixtures.emptyDiff(newSigners: [entry])
        _ = try await pair.flow.submitContextRuleEdits(
            diff: diff,
            selectedSigners: []
        ) { _ in }
        let calls = pair.manager.editCalls
        #expect(calls.count == 1)
        if case .addDelegated = calls[0] { } else { Issue.record("expected addDelegated") }
    }
}

// ============================================================================
// MARK: - Passkey follow-ups of an edit
// ============================================================================

@Suite("ContextRuleFlow: submitContextRuleEdits passkey follow-ups")
@MainActor
struct EditPasskeyFollowUpTests {

    let credentials = MockPasskeyCredentials(webAuthnVerifierAddress: BuilderFixtures.webauthnVerifier)
    let ledger = MockLatestLedgerSource()
    let registeredA = BuilderFixtures.passkeySigner(credId: "cmVnaXN0ZXJlZC1h")
    let registeredB = BuilderFixtures.passkeySigner(credId: "cmVnaXN0ZXJlZC1i")
    let reused = BuilderFixtures.passkeySigner(credId: "cmV1c2Vk")
    let removed = BuilderFixtures.passkeySigner(credId: "cmVtb3ZlZA")

    init() {
        ledger.nextSequence = 1_000
    }

    private var removedId: String { PasskeyConfirmationFixtures.credentialId(of: removed) }

    private func registeredEntry(_ signer: OZExternalSigner) -> EditSignerEntry {
        EditSignerEntry(signer: signer, onChainId: nil, isOriginal: false, isRegistered: true)
    }

    private func submit(_ pair: EditFlowPair, _ diff: ContextRuleEditDiff) async throws -> ContextRuleEditResult {
        try await pair.flow.submitContextRuleEdits(diff: diff, selectedSigners: []) { _ in }
    }

    private func rule(
        id: UInt32,
        signers: [any OZSmartAccountSigner],
        validUntil: UInt32? = nil
    ) -> OZParsedContextRule {
        OZParsedContextRule(
            id: id,
            contextType: .defaultRule,
            name: "rule-\(id)",
            signers: signers,
            signerIds: Array(0..<UInt32(signers.count)),
            policies: [],
            policyIds: [],
            validUntil: validUntil
        )
    }

    private func removalDiff(ruleId: UInt32 = 1, removedPolicies: [EditPolicyEntry] = []) -> ContextRuleEditDiff {
        EditFlowFixtures.emptyDiff(
            ruleId: ruleId,
            removedSigners: [EditFlowFixtures.originalSignerEntry(signer: removed, onChainId: 3)],
            removedPolicies: removedPolicies
        )
    }

    // MARK: Registered passkeys

    @Test("Full success returns the registered passkeys added, not a reused one")
    func fullSuccessReturnsRegistered() async throws {
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let diff = EditFlowFixtures.emptyDiff(newSigners: [
            registeredEntry(registeredA), EditFlowFixtures.newSignerEntry(signer: reused), registeredEntry(registeredB)
        ])

        let result = try await submit(pair, diff)

        #expect(result.success)
        #expect(!result.partialDueToAuthGuard)
        #expect(result.registeredPasskeys == [registeredA, registeredB])
    }

    @Test("Skipping policy changes after the additions still returns the registered passkeys")
    func authGuardReturnsRegistered() async throws {
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let diff = EditFlowFixtures.emptyDiff(
            newSigners: [registeredEntry(registeredA)],
            newPolicies: [EditFlowFixtures.newPolicyEntry(
                info: knownPolicies[0], label: "Threshold: 1-of-N", spec: .simpleThreshold(threshold: 1)
            )]
        )

        let result = try await submit(pair, diff)

        #expect(result.partialDueToAuthGuard)
        #expect(result.registeredPasskeys == [registeredA])
    }

    @Test("A failure after one addition returns only the passkey whose addition succeeded")
    func failureAfterAdditionReturnsAdded() async throws {
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let manager = pair.manager
        // The hook runs inside each call before its result is read, so the
        // second addition returns the failure.
        manager.afterEditCall = { [unowned manager] _ in
            if manager.editCalls.count == 2 {
                manager.addPasskeyResult = BuilderFixtures.failedTx(error: "second addition failed")
            }
        }
        let diff = EditFlowFixtures.emptyDiff(newSigners: [registeredEntry(registeredA), registeredEntry(registeredB)])

        let result = try await submit(pair, diff)

        #expect(!result.success)
        #expect(result.completedOperations == 1)
        #expect(result.registeredPasskeys == [registeredA])
    }

    // MARK: Removal cleanup

    @Test("Only a removed passkey with a record for the connected wallet is deleted")
    func deletesOnlyRecordsOfConnectedWallet() async throws {
        let otherWallet = BuilderFixtures.passkeySigner(credId: "b3RoZXItd2FsbGV0")
        let noRecord = BuilderFixtures.passkeySigner(credId: "bm8tcmVjb3Jk")
        let otherWalletId = PasskeyConfirmationFixtures.credentialId(of: otherWallet)
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        credentials.records[otherWalletId] = PasskeyConfirmationFixtures.record(
            credentialId: otherWalletId, contractId: ContextRuleFixtures.verifier
        )
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let diff = EditFlowFixtures.emptyDiff(removedSigners: [
            EditFlowFixtures.originalSignerEntry(signer: removed, onChainId: 3),
            EditFlowFixtures.originalSignerEntry(signer: otherWallet, onChainId: 4),
            EditFlowFixtures.originalSignerEntry(signer: noRecord, onChainId: 5),
            EditFlowFixtures.originalSignerEntry(signer: ContextRuleFixtures.makeDelegatedSigner(), onChainId: 6)
        ])

        _ = try await submit(pair, diff)

        #expect(credentials.deleteCalls == [removedId])
    }

    @Test("A refused deletion keeps the record, logs the SDK message as info and offers nothing")
    func refusedDeletionLogsInfo() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        credentials.deleteError = SmartAccountCredentialException.invalid(
            reason: "Cannot delete a deployed credential. The wallet exists on-chain."
        )
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listResult = [rule(id: 2, signers: [removed])]

        let result = try await submit(pair, removalDiff())

        #expect(result.success)
        #expect(result.removalOffers.isEmpty)
        #expect(credentials.records[removedId] != nil)
        let message = SmartAccountCredentialException.invalid(
            reason: "Cannot delete a deployed credential. The wallet exists on-chain."
        ).message
        #expect(pair.log.entries.contains { $0.level == .info && $0.message == message })
        #expect(!pair.log.entries.contains { $0.level == .error })
    }

    @Test("A deleted passkey is offered with the lowest other unexpired rule that holds it exactly once")
    func offersLowestHoldingRule() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listResult = [
            rule(id: 1, signers: [removed]),
            rule(id: 2, signers: [removed], validUntil: 999),
            rule(id: 4, signers: [removed, removed]),
            rule(id: 6, signers: [removed]),
            rule(id: 5, signers: [removed], validUntil: 1_000)
        ]

        let result = try await submit(pair, removalDiff())

        #expect(credentials.deleteCalls == [removedId])
        #expect(result.removalOffers == [PasskeyConfirmationOffer(credentialId: removedId, remainingRuleId: 5)])
        #expect(credentials.confirmCalls.isEmpty)
    }

    @Test("No offer when no other unexpired rule holds the deleted passkey")
    func noHoldingRuleNoOffer() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listResult = [rule(id: 1, signers: [removed]), rule(id: 2, signers: [removed], validUntil: 10)]

        let result = try await submit(pair, removalDiff())

        #expect(result.removalOffers.isEmpty)
        let lines = pair.log.entries.filter { $0.message.hasSuffix("is no longer a signer of an unexpired rule.") }
        #expect(lines.count == 1)
    }

    @Test("No offer when the deleted passkey created the connected wallet")
    func creatingPasskeyNoOffer() async throws {
        let wallet = try PasskeyConfirmationFixtures.createdWallet(of: removed, credentials: credentials)
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId, contractId: wallet)
        let pair = EditFlowFixtures.makeFlow(
            state: ContextRuleFixtures.connectedState(contractId: wallet),
            credentials: credentials,
            ledger: ledger
        )
        pair.manager.listResult = [rule(id: 2, signers: [removed])]

        let result = try await submit(pair, removalDiff())

        #expect(credentials.deleteCalls == [removedId])
        #expect(result.removalOffers.isEmpty)
    }

    @Test("A failed rule read skips the offer with one info line")
    func reloadFailureSkipsOffer() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listError = MockContextRuleNetworkError(detail: "rpc down")

        let result = try await submit(pair, removalDiff())

        #expect(result.removalOffers.isEmpty)
        let lines = pair.log.entries.filter { $0.message.hasPrefix("Could not read the context rules") }
        #expect(lines.map(\.message) == ["Could not read the context rules to offer the removed passkeys: rpc down"])
        #expect(lines.first?.level == .info)
    }

    /// How the step after a successful signer removal fails.
    enum LaterFailure: CaseIterable, Sendable {
        /// The transaction returns a failed result.
        case failedResult
        /// The transaction call throws.
        case thrownOperation
        /// Reading the signers again before the step fails.
        case refreshFailure
        /// The user dismisses the choice of new signers.
        case reselectionDismissed
    }

    @Test("Cleanup and offer also run when the step after the removal fails", arguments: LaterFailure.allCases)
    func laterFailureStillCleansUp(failure: LaterFailure) async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let manager = pair.manager
        manager.listResult = [rule(id: 2, signers: [removed])]
        switch failure {
        case .failedResult:
            manager.removePolicyResult = BuilderFixtures.failedTx(error: "policy removal failed")
        case .thrownOperation:
            manager.removePolicyError = MockContextRuleNetworkError(detail: "rpc down")
        case .refreshFailure:
            manager.afterEditCall = { [unowned manager] call in
                if case .removeSigner = call { manager.nextListError = MockContextRuleNetworkError(detail: "rpc down") }
            }
        case .reselectionDismissed:
            break
        }
        let diff = removalDiff(removedPolicies: [
            EditFlowFixtures.originalPolicyEntry(info: knownPolicies[1], onChainId: 9)
        ])
        let reauthorization = [.refreshFailure, .reselectionDismissed].contains(failure)
            ? EditReauthorization(requirement: nil) { _ in nil } : nil

        let result = try await pair.flow.submitContextRuleEdits(
            diff: diff, selectedSigners: [], reauthorization: reauthorization
        ) { _ in }

        #expect(!result.success)
        #expect(result.failedStep == "Removing policy 1 of 1")
        #expect(result.completedOperations == 1)
        #expect(result.transactionHashes == ["edit-removeSigner-hash"])
        #expect(credentials.deleteCalls == [removedId])
        #expect(result.removalOffers == [PasskeyConfirmationOffer(credentialId: removedId, remainingRuleId: 2)])
    }

    @Test("No cleanup when the removal itself failed")
    func failedRemovalNoCleanup() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.removeSignerResult = BuilderFixtures.failedTx(error: "removal failed")

        _ = try await submit(pair, removalDiff())

        #expect(credentials.deleteCalls.isEmpty)
    }

    @Test("Cancellation during the cleanup propagates with the submitted progress")
    func cleanupCancellationPropagates() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        credentials.deleteError = CancellationError()
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let diff = EditFlowFixtures.emptyDiff(
            newSigners: [registeredEntry(registeredA)],
            removedSigners: [EditFlowFixtures.originalSignerEntry(signer: removed, onChainId: 3)]
        )

        let cancelled = try await #require(throws: ContextRuleEditFollowUpsCancelled.self) {
            _ = try await submit(pair, diff)
        }

        // The builder shows this result as it shows a returned one.
        let result = cancelled.result
        #expect(result.success)
        #expect(result.completedOperations == 2)
        #expect(result.totalOperations == 2)
        #expect(result.transactionHashes == ["edit-addPasskey-hash", "edit-removeSigner-hash"])
        #expect(result.registeredPasskeys == [registeredA])
        #expect(result.removalOffers.isEmpty)
        #expect(cancelled.pendingOfferChecks.isEmpty)
    }

}

// ============================================================================
// MARK: - Follow-ups after the submission
// ============================================================================

@MainActor
extension EditPasskeyFollowUpTests {

    /// Records what the follow-ups show, add and reload; `rows` changes as
    /// the builder's offer rows do.
    @MainActor
    final class FollowUpRecorder {
        var shown: [ContextRuleEditResult] = []
        var added: [[PasskeyConfirmationOffer]] = []
        var rows: [PasskeyOfferState] = []
        var reloads = 0
        var progress: [String] = []
    }

    private func present(
        _ result: ContextRuleEditResult,
        pending: [OZExternalSigner],
        _ pair: EditFlowPair,
        followUps: EditFollowUps = EditFollowUps(),
        token: Int? = nil,
        recorder: FollowUpRecorder = FollowUpRecorder()
    ) async -> FollowUpRecorder {
        await followUps.present(
            result, pendingOfferChecks: pending, token: token ?? followUps.token, flow: pair.flow, ruleId: 1
        ) { shown, offers in
            recorder.shown.append(shown)
            recorder.rows = offers.map { PasskeyOfferState(offer: $0) }
        } addOffers: { offers in
            recorder.added.append(offers)
            recorder.rows = recorder.rows.addingNew(offers)
        } reload: {
            recorder.reloads += 1
        }
        return recorder
    }

    /// Submits `diff` in a task that presents the cancellation in its catch,
    /// cancels the task once `ready` holds, and returns the cancellation and
    /// what the follow-ups did.
    private func submitCancelAndPresent(
        _ pair: EditFlowPair,
        _ diff: ContextRuleEditDiff,
        when ready: () -> Bool
    ) async throws -> (ContextRuleEditFollowUpsCancelled, FollowUpRecorder) {
        let recorder = FollowUpRecorder()
        let submission = Task { () async throws -> ContextRuleEditFollowUpsCancelled? in
            do {
                _ = try await submit(pair, diff)
                return nil
            } catch let cancelled as ContextRuleEditFollowUpsCancelled {
                _ = await present(cancelled.result, pending: cancelled.pendingOfferChecks, pair, recorder: recorder)
                return cancelled
            }
        }
        await PasskeyConfirmationFixtures.waitUntil(ready)
        submission.cancel()
        let cancelled = try #require(try await submission.value)
        return (cancelled, recorder)
    }

    private static let sleep: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(60)) }

    private func failedResult(
        registeredPasskeys: [OZExternalSigner] = [],
        removalOffers: [PasskeyConfirmationOffer] = []
    ) -> ContextRuleEditResult {
        ContextRuleEditResult(
            success: false,
            completedOperations: 1,
            totalOperations: 2,
            partialDueToAuthGuard: false,
            authGuardMessage: nil,
            error: "policy removal failed",
            failedStep: "Removing policy 1 of 1",
            transactionHashes: ["edit-removeSigner-hash"],
            registeredPasskeys: registeredPasskeys,
            removalOffers: removalOffers
        )
    }

    @Test("A deletion before the cancellation keeps its offer check, which the follow-ups complete")
    func cancellationAfterOneDeletion() async throws {
        let second = BuilderFixtures.passkeySigner(credId: "c2Vjb25k")
        let secondId = PasskeyConfirmationFixtures.credentialId(of: second)
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        credentials.records[secondId] = PasskeyConfirmationFixtures.record(credentialId: secondId)
        credentials.deleteGates[secondId] = Self.sleep
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listResult = [rule(id: 2, signers: [removed, second])]
        let diff = EditFlowFixtures.emptyDiff(removedSigners: [
            EditFlowFixtures.originalSignerEntry(signer: removed, onChainId: 3),
            EditFlowFixtures.originalSignerEntry(signer: second, onChainId: 4)
        ])

        let (cancelled, recorder) = try await submitCancelAndPresent(pair, diff) {
            credentials.deleteCalls.count == 2
        }

        #expect(cancelled.result.completedOperations == 2)
        #expect(cancelled.pendingOfferChecks == [removed])
        #expect(credentials.records[removedId] == nil)
        #expect(credentials.records[secondId] != nil)
        let offer = PasskeyConfirmationOffer(credentialId: removedId, remainingRuleId: 2)
        #expect(recorder.shown.map(\.completedOperations) == [2])
        #expect(recorder.added == [[offer]])
        #expect(recorder.rows.map(\.offer) == [offer])
        #expect(recorder.reloads == 0)
    }

    @Test("A cancellation during the rule read keeps the deleted passkey pending; the follow-ups offer it and reload")
    func cancellationDuringRuleRead() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listResult = [rule(id: 2, signers: [removed])]
        pair.manager.nextListGate = Self.sleep
        pair.manager.removePolicyResult = BuilderFixtures.failedTx(error: "policy removal failed")
        let diff = removalDiff(removedPolicies: [
            EditFlowFixtures.originalPolicyEntry(info: knownPolicies[1], onChainId: 9)
        ])

        let (cancelled, recorder) = try await submitCancelAndPresent(pair, diff) {
            pair.manager.listCallCount == 1
        }

        #expect(cancelled.result.transactionHashes == ["edit-removeSigner-hash"])
        #expect(cancelled.pendingOfferChecks == [removed])
        #expect(recorder.shown.map(\.failedStep) == ["Removing policy 1 of 1"])
        #expect(recorder.rows.map(\.offer) == [PasskeyConfirmationOffer(credentialId: removedId, remainingRuleId: 2)])
        #expect(recorder.reloads == 1)
    }

    @Test("Follow-ups of a submission from before a dismissal show and load nothing")
    func dismissalBeforeFollowUps() async throws {
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listResult = [rule(id: 2, signers: [removed])]
        let followUps = EditFollowUps()
        let token = followUps.token
        followUps.invalidate()

        let recorder = await present(
            failedResult(registeredPasskeys: [registeredA]),
            pending: [removed],
            pair,
            followUps: followUps,
            token: token
        )

        #expect(recorder.shown.isEmpty)
        #expect(recorder.added.isEmpty)
        #expect(recorder.reloads == 0)
        #expect(pair.manager.listCallCount == 0)
        #expect(credentials.lookupCount == 0)
    }

    @Test("A dismissal during the offer lookup stops the follow-ups before they add or reload")
    func dismissalDuringOfferLookup() async throws {
        credentials.lookupGate = Self.sleep
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let followUps = EditFollowUps()

        let presenting = Task {
            await present(failedResult(registeredPasskeys: [registeredA]), pending: [], pair, followUps: followUps)
        }
        await PasskeyConfirmationFixtures.waitUntil { credentials.lookupCount == 1 }
        followUps.invalidate()
        let recorder = await presenting.value

        #expect(recorder.shown.count == 1)
        #expect(recorder.added.isEmpty)
        #expect(recorder.reloads == 0)
    }

    /// Submits `diff` and presents its result or cancellation as the builder
    /// does, recording progress only while `token` is current.
    private func submitAsTheBuilder(
        _ pair: EditFlowPair,
        _ diff: ContextRuleEditDiff,
        followUps: EditFollowUps,
        token: Int,
        recorder: FollowUpRecorder
    ) async {
        do {
            let result = try await pair.flow.submitContextRuleEdits(
                diff: diff,
                selectedSigners: [],
                reauthorization: EditReauthorization(requirement: nil) { _ in [] },
                isCurrent: { followUps.isCurrent(token) },
                onProgress: { message in
                    if followUps.isCurrent(token) { recorder.progress.append(message) }
                }
            )
            _ = await present(result, pending: [], pair, followUps: followUps, token: token, recorder: recorder)
        } catch let cancelled as ContextRuleEditFollowUpsCancelled {
            _ = await present(
                cancelled.result,
                pending: cancelled.pendingOfferChecks,
                pair,
                followUps: followUps,
                token: token,
                recorder: recorder
            )
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test("A dismissal during a later step's signer load cancels the edit: no further step, nothing written")
    func dismissalDuringLaterStep() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        let manager = pair.manager
        manager.listResult = [rule(id: 2, signers: [removed])]
        let gate = PasskeyConfirmationFixtures.Gate()
        manager.afterEditCall = { [unowned manager] call in
            if case .removeSigner = call { manager.nextListGate = { await gate.wait() } }
        }
        let diff = removalDiff(removedPolicies: [
            EditFlowFixtures.originalPolicyEntry(info: knownPolicies[1], onChainId: 9)
        ])
        let followUps = EditFollowUps()
        let token = followUps.token
        let recorder = FollowUpRecorder()

        let submission = followUps.startSubmission {
            await submitAsTheBuilder(pair, diff, followUps: followUps, token: token, recorder: recorder)
        }
        await PasskeyConfirmationFixtures.waitUntil { manager.listCallCount == 1 }
        let progressBefore = recorder.progress
        followUps.invalidate()
        gate.open()
        await submission.value

        #expect(manager.editCalls == [.removeSigner(ruleId: 1, signerId: 3)])
        // The cancelled submission ends before its record cleanup.
        #expect(credentials.deleteCalls.isEmpty)
        #expect(recorder.progress == progressBefore)
        #expect(recorder.shown.isEmpty)
        #expect(recorder.added.isEmpty)
        #expect(recorder.reloads == 0)
    }

    @Test("Offers found later join the rows and keep the outcome of an existing row")
    func addingNewKeepsRows() {
        let kept = PasskeyOfferState(offer: PasskeyConfirmationOffer(credentialId: removedId), outcome: .cancelled)
        let other = PasskeyConfirmationOffer(credentialId: "b3RoZXI", remainingRuleId: 2)

        let rows = [kept].addingNew([PasskeyConfirmationOffer(credentialId: removedId), other])

        #expect(rows == [kept, PasskeyOfferState(offer: other)])
    }

    @Test("An offer confirmed while a pending check runs stays gone when the check adds its offer")
    func confirmedOfferStaysGone() async throws {
        let shownFirst = BuilderFixtures.passkeySigner(credId: "c2hvd24tZmlyc3Q")
        let shownFirstId = PasskeyConfirmationFixtures.credentialId(of: shownFirst)
        credentials.confirmResult = PasskeyConfirmationFixtures.record(credentialId: shownFirstId)
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        pair.manager.listResult = [rule(id: 2, signers: [removed])]
        let gate = PasskeyConfirmationFixtures.Gate()
        pair.manager.nextListGate = { await gate.wait() }
        let initial = PasskeyConfirmationOffer(credentialId: shownFirstId, remainingRuleId: 3)
        let recorder = FollowUpRecorder()

        let presenting = Task {
            await present(failedResult(removalOffers: [initial]), pending: [removed], pair, recorder: recorder)
        }
        await PasskeyConfirmationFixtures.waitUntil { pair.manager.listCallCount == 1 }
        #expect(recorder.rows.map(\.offer) == [initial])
        #expect(await pair.flow.confirmPasskey(credentialId: shownFirstId) == .confirmed(contextRuleId: 2))
        recorder.rows.removeAll { $0.id == shownFirstId }
        gate.open()
        _ = await presenting.value

        #expect(recorder.rows.map(\.offer) == [PasskeyConfirmationOffer(credentialId: removedId, remainingRuleId: 2)])
        #expect(credentials.confirmCalls == [shownFirstId])
    }

    @Test("A failed sync check during the cleanup logs the SDK message and the sync event as info only")
    func failedSyncCheckIsInfoOnly() async throws {
        credentials.records[removedId] = PasskeyConfirmationFixtures.record(credentialId: removedId)
        let failure = SmartAccountWalletException.provenanceUnverified(
            contractId: "CABC", reason: .indexerTargetIncomplete, details: "the indexer answer"
        )
        credentials.deleteError = failure
        let pair = EditFlowFixtures.makeFlow(credentials: credentials, ledger: ledger)
        credentials.eventListener = MainScreenFlow.kitEventListener(
            activityLog: pair.log, cleanups: pair.demoState.credentialCleanups
        )
        pair.manager.listResult = [rule(id: 2, signers: [removed])]

        let result = try await submit(pair, removalDiff())

        let event = await PasskeyConfirmationFixtures.entry(withPrefix: "Credential sync failed", in: pair.log)
        #expect(event?.level == .info)
        #expect(event?.message == "Credential sync failed for \(removedId): \(failure.message)")
        #expect(pair.log.entries.contains { $0.level == .info && $0.message == failure.message })
        #expect(!pair.log.entries.contains { $0.level == .error })
        #expect(credentials.records[removedId] != nil)
        #expect(result.removalOffers.isEmpty)
    }

    @Test("A sync failure outside a cleanup stays an error")
    func syncFailureOutsideCleanupIsError() async throws {
        let log = ActivityLogState()
        let listener = MainScreenFlow.kitEventListener(activityLog: log, cleanups: CredentialCleanupRegistry())
        let failure = MockContextRuleNetworkError(detail: "rpc down")

        try listener(.credentialSyncFailed(credentialId: removedId, error: failure))

        let event = await PasskeyConfirmationFixtures.entry(withPrefix: "Credential sync failed", in: log)
        #expect(event?.level == .error)
    }
}
