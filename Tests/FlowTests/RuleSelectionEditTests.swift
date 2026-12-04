// RuleSelectionEditTests.swift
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
// MARK: - RuleSelectionEditTests
// ============================================================================

/// Verifies that every kind of edit step stops the edit with the readable
/// message when the SDK cannot select a context rule: the steps before it
/// stay completed with their hashes, and no later step is submitted.
///
/// Each diff renames rule 7 first and sets its expiry last, around the step
/// under test.
@Suite("Rule selection: context-rule edits")
@MainActor
struct RuleSelectionEditTests {

    /// The step an edit stops at, and what ran before it.
    private struct ExpectedStop {
        let failedStep: String
        let hashes: [String]
        let managerCalls: [MockContextRuleManagerFull.EditCall]
        var executorCalls = 0
    }

    private static let ruleId: UInt32 = 7
    private static let rename = MockContextRuleManagerFull.EditCall.updateName(ruleId: ruleId, newName: "Renamed")
    private static let nameHash = "edit-name-hash"

    private let sdkError = RuleSelectionFixtures.selectionError()

    private static func diff(
        newSigners: [EditSignerEntry] = [],
        removedSigners: [EditSignerEntry] = [],
        newPolicies: [EditPolicyEntry] = [],
        removedPolicies: [EditPolicyEntry] = [],
        modifiedPolicies: [EditPolicyEntry] = []
    ) -> ContextRuleEditDiff {
        EditFlowFixtures.emptyDiff(
            ruleId: ruleId,
            nameChanged: true,
            newName: "Renamed",
            newSigners: newSigners,
            removedSigners: removedSigners,
            newPolicies: newPolicies,
            removedPolicies: removedPolicies,
            modifiedPolicies: modifiedPolicies,
            expiryChanged: true,
            newExpiry: 99_999
        )
    }

    /// Submits `diff` and expects the edit to stop as `stop` describes.
    private func submit(
        _ pair: EditFlowPair,
        _ diff: ContextRuleEditDiff,
        selectedSigners: [OZSelectedSigner] = [],
        expecting stop: ExpectedStop
    ) async throws {
        let result = try await pair.flow.submitContextRuleEdits(diff: diff, selectedSigners: selectedSigners) { _ in }

        let readable = RuleSelectionFixtures.readableMessage(for: sdkError)
        #expect(!result.success)
        #expect(result.error == readable)
        #expect(result.failedStep == stop.failedStep)
        #expect(result.completedOperations == stop.hashes.count)
        #expect(result.transactionHashes == stop.hashes)
        #expect(pair.manager.editCalls == stop.managerCalls)
        #expect(pair.executor.executeCalls.count == stop.executorCalls)
        let logged = "\(stop.failedStep) failed: \(readable)"
        #expect(pair.log.entries.contains { $0.level == .error && $0.message == logged })
    }

    @Test("A rename stops the edit before any later step")
    func renameFails() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.updateNameError = sdkError

        try await submit(pair, Self.diff(), expecting: ExpectedStop(
            failedStep: "Updating rule name",
            hashes: [],
            managerCalls: [Self.rename]
        ))
    }

    @Test("Adding a signer stops the edit and keeps the rename")
    func addSignerFails() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.addDelegatedError = sdkError
        let signer = EditFlowFixtures.newSignerEntry(signer: ContextRuleFixtures.makeDelegatedSigner())

        try await submit(pair, Self.diff(newSigners: [signer]), expecting: ExpectedStop(
            failedStep: "Adding signer 1 of 1",
            hashes: [Self.nameHash],
            managerCalls: [
                Self.rename,
                .addDelegated(ruleId: Self.ruleId, address: ContextRuleFixtures.delegatedAddress)
            ]
        ))
    }

    @Test("Removing a signer stops the edit and keeps the rename")
    func removeSignerFails() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.removeSignerError = sdkError
        let signer = EditFlowFixtures.originalSignerEntry(
            signer: BuilderFixtures.passkeySigner(credId: "old"),
            onChainId: 5
        )

        try await submit(pair, Self.diff(removedSigners: [signer]), expecting: ExpectedStop(
            failedStep: "Removing signer 1 of 1",
            hashes: [Self.nameHash],
            managerCalls: [Self.rename, .removeSigner(ruleId: Self.ruleId, signerId: 5)]
        ))
    }

    @Test("Removing a policy stops the edit and keeps the rename")
    func removePolicyFails() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.removePolicyError = sdkError
        let policy = EditFlowFixtures.originalPolicyEntry(info: knownPolicies[1], onChainId: 9)

        try await submit(pair, Self.diff(removedPolicies: [policy]), expecting: ExpectedStop(
            failedStep: "Removing policy 1 of 1",
            hashes: [Self.nameHash],
            managerCalls: [Self.rename, .removePolicy(ruleId: Self.ruleId, policyId: 9)]
        ))
    }

    @Test("Re-adding a modified policy stops the edit and keeps the rename and the removal")
    func policyReAddFails() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.addPolicyError = sdkError
        let spending = try #require(knownPolicies.first { $0.type == "spending_limit" })
        let policy = EditFlowFixtures.modifiedPolicyEntry(
            info: spending,
            label: "Limit: 10 / 1 day(s)",
            spec: .spendingLimit(amount: "10", decimals: 7, periodLedgers: 17_280),
            onChainId: 21,
            originalParams: nil
        )

        try await submit(pair, Self.diff(modifiedPolicies: [policy]), expecting: ExpectedStop(
            failedStep: "Updating policy 1 of 1 (re-add)",
            hashes: [Self.nameHash, "edit-removePolicy-hash"],
            managerCalls: [
                Self.rename,
                .removePolicy(ruleId: Self.ruleId, policyId: 21),
                .addSpendingLimit(ruleId: Self.ruleId, address: spending.address)
            ]
        ))
    }

    @Test("Adding a policy stops the edit and keeps the rename")
    func addPolicyFails() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.addPolicyError = sdkError
        let threshold = knownPolicies[0]
        let policy = EditFlowFixtures.newPolicyEntry(
            info: threshold,
            label: "Threshold: 1-of-N",
            spec: .simpleThreshold(threshold: 1)
        )

        try await submit(pair, Self.diff(newPolicies: [policy]), expecting: ExpectedStop(
            failedStep: "Adding policy 1 of 1",
            hashes: [Self.nameHash],
            managerCalls: [
                Self.rename,
                .addSimpleThreshold(ruleId: Self.ruleId, address: threshold.address, threshold: 1)
            ]
        ))
    }

    @Test("Setting the expiry stops the edit and keeps the rename")
    func expiryFails() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.updateValidUntilError = sdkError

        try await submit(pair, Self.diff(), expecting: ExpectedStop(
            failedStep: "Updating expiration",
            hashes: [Self.nameHash],
            managerCalls: [Self.rename, .updateValidUntil(ruleId: Self.ruleId, newValidUntil: 99_999)]
        ))
    }

    @Test(
        "A threshold change stops the edit and keeps the rename, with one or more signers",
        arguments: [false, true]
    )
    func thresholdChangeFails(multiSigner: Bool) async throws {
        let pair = EditFlowFixtures.makeFlow()
        if multiSigner {
            pair.executor.multiSignerExecuteError = sdkError
        } else {
            pair.executor.executeError = sdkError
        }
        let threshold = try #require(knownPolicies.first { $0.type == "threshold" })
        pair.manager.contextRuleRawResult = EditFlowFixtures.contextRuleRawMap(
            policyAddress: threshold.address,
            policyId: 11
        )
        let policy = EditFlowFixtures.modifiedPolicyEntry(
            info: threshold,
            label: "Threshold: 3-of-N",
            spec: .simpleThreshold(threshold: 3),
            onChainId: 11,
            originalParams: nil
        )
        let signers: [OZSelectedSigner] = multiSigner ? [.wallet(accountId: ContextRuleFixtures.delegatedAddress)] : []

        try await submit(pair, Self.diff(modifiedPolicies: [policy]), selectedSigners: signers, expecting: ExpectedStop(
            failedStep: "Updating policy 1 of 1",
            hashes: [Self.nameHash],
            managerCalls: [Self.rename, .getContextRuleRaw(ruleId: Self.ruleId)],
            executorCalls: 1
        ))
    }
}
