// RuleChangeSigningTests.swift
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
// MARK: - Context-rule changes in progress
// ============================================================================

@Suite("Context-rule changes: overlap and signers between edit steps")
@MainActor
struct RuleChangeSigningTests {

    private static var spending: PolicyInfo {
        get throws { try #require(knownPolicies.first { $0.type == "spending_limit" }) }
    }

    private static var ruleSigners: [TransferSignerInfo] {
        [RequirementFixtures.connectedPasskey, RequirementFixtures.delegated]
    }

    /// Rule 1 with the passkey, the delegated signer and, optionally, the spending-limit policy.
    private static func rule(withPolicy: Bool) throws -> OZParsedContextRule {
        RequirementFixtures.rule(id: 1, signers: ruleSigners, policies: withPolicy ? [try spending.address] : [])
    }

    /// A diff that replaces the spending-limit policy (remove, then re-add).
    private static func replacePolicyDiff() throws -> ContextRuleEditDiff {
        let entry = EditFlowFixtures.modifiedPolicyEntry(
            info: try spending,
            label: "Limit: 10 / 1 day(s)",
            spec: .spendingLimit(amount: "10", decimals: 7, periodLedgers: 17_280),
            onChainId: 21,
            originalParams: nil
        )
        return EditFlowFixtures.emptyDiff(modifiedPolicies: [entry])
    }

    private static let renewed: [OZSelectedSigner] = [
        .wallet(accountId: DemoExternalSignersTestSupport.delegatedAddress)
    ]

    @Test("A second rule change while one is in progress is refused without a picker")
    func secondChange_refused() async {
        let manager = MockContextRuleManagerFull()
        let pending = SuspendedLedgerSource()
        let made = ContextRuleFixtures.makeFlow(manager: manager, ledgerSource: pending)

        let first = Task {
            await made.flow.authorizeRuleChange(action: "Editing a rule", pick: { _ in nil }, submit: { _ in 1 })
        }
        #expect(await eventually { pending.isWaiting }, "the first change waits for the ledger read")
        // A second change that reads the ledger lets both reads return, so it cannot hang.
        pending.release(whenWaiting: 2)
        let second = await made.flow.authorizeRuleChange(
            action: "Editing a rule",
            pick: { _ in Issue.record("the refused change opened a picker"); return nil },
            submit: { _ in 2 }
        )
        pending.release()
        let firstOutcome = await first.value

        guard case .inProgress = second, case .submitted(1) = firstOutcome else {
            Issue.record("Expected the second refused and the first submitted, got \(second) and \(firstOutcome)")
            return
        }
    }

    @Test("A policy replacement asks for new signers when removing the policy changed the requirement")
    func policyReplacement_reselectsAfterRemoval() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let manager = pair.manager
        manager.listResult = [try Self.rule(withPolicy: true)]
        let withoutPolicy = try Self.rule(withPolicy: false)
        manager.afterEditCall = { call in
            if case .removePolicy = call { manager.listResult = [withoutPolicy] }
        }
        let offered = Box<[SignerLoad]>([])

        let result = try await pair.flow.submitContextRuleEdits(
            diff: try Self.replacePolicyDiff(),
            selectedSigners: [],
            reauthorization: EditReauthorization(requirement: nil) { load in
                offered.value.append(load)
                return Self.renewed
            }
        ) { _ in }

        #expect(result.success)
        #expect(offered.value.count == 1)
        #expect(RequirementFixtures.keys(offered.value.first?.requirement) == Self.ruleSigners.map(\.signer.uniqueKey))
        #expect(manager.editSigners == [[], Self.renewed])
    }

    @Test("An unchanged requirement keeps the signers for every step")
    func unchangedRequirement_keepsSigners() async throws {
        let pair = EditFlowFixtures.makeFlow()
        pair.manager.listResult = [try Self.rule(withPolicy: true)]
        let offered = Box(0)

        let result = try await pair.flow.submitContextRuleEdits(
            diff: try Self.replacePolicyDiff(),
            selectedSigners: [],
            reauthorization: EditReauthorization(requirement: nil) { _ in
                offered.value += 1
                return Self.renewed
            }
        ) { _ in }

        #expect(result.success)
        #expect(offered.value == 0)
        #expect(pair.manager.editSigners == [[], []])
    }

    @Test("Dismissing the new signer choice stops the edit before the next step")
    func dismissedReselection_stops() async throws {
        let pair = EditFlowFixtures.makeFlow()
        let manager = pair.manager
        manager.listResult = [try Self.rule(withPolicy: true)]
        let withoutPolicy = try Self.rule(withPolicy: false)
        manager.afterEditCall = { call in
            if case .removePolicy = call { manager.listResult = [withoutPolicy] }
        }

        let result = try await pair.flow.submitContextRuleEdits(
            diff: try Self.replacePolicyDiff(),
            selectedSigners: [],
            reauthorization: EditReauthorization(requirement: nil) { _ in nil }
        ) { _ in }

        #expect(!result.success)
        #expect(result.failedStep == "Updating policy 1 of 1 (re-add)")
        #expect(manager.editCalls.count == 1)
    }

    @Test("Without a connected passkey, an empty signer list stops the edit before the next step")
    func emptySignersWithoutPasskey_stops() async throws {
        let headless = DemoState()
        headless.applyConnection(contractId: ContextRuleFixtures.contractId, credentialId: nil)
        let pair = EditFlowFixtures.makeFlow(state: headless)
        let manager = pair.manager
        let withPolicy = try Self.rule(withPolicy: true)
        manager.listResult = [withPolicy]
        // The removal step leaves the rule with its policy and without signers:
        // the requirement stays nil, before and after.
        let withoutSigners = RequirementFixtures.rule(id: 1, signers: [], policies: [try Self.spending.address])
        manager.afterEditCall = { call in
            if case .removePolicy = call { manager.listResult = [withoutSigners] }
        }
        let reselections = Box(0)
        let diff = try Self.replacePolicyDiff()

        let outcome = try await pair.flow.authorizeRuleChange(
            action: "Editing a rule",
            pick: { _ in PickedSigners(chosen: [RequirementFixtures.delegated.signer]) },
            submit: { authorized in
                try await pair.flow.submitContextRuleEdits(
                    diff: diff,
                    selectedSigners: Self.renewed,
                    reauthorization: EditReauthorization(requirement: authorized.requirement) { _ in
                        reselections.value += 1
                        return Self.renewed
                    }
                ) { _ in }
            }
        )

        guard case .submitted(let result) = outcome else {
            Issue.record("Expected a submitted edit, got \(outcome)")
            return
        }
        #expect(!result.success)
        #expect(result.completedOperations == 1)
        #expect(result.error == "Editing a rule needs a connection with a passkey.")
        #expect(reselections.value == 0)
        #expect(manager.editSigners == [Self.renewed])
    }
}
