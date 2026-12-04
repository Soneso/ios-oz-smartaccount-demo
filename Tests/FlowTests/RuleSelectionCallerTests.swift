// RuleSelectionCallerTests.swift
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
// MARK: - RuleSelectionFixtures
// ============================================================================

/// The SDK error for an automatic context-rule selection and the message the
/// screens show for it.
enum RuleSelectionFixtures {

    /// The error the SDK throws when its automatic selection matched two rules.
    static func selectionError() -> SmartAccountValidationException.InvalidInput {
        SmartAccountValidationException.invalidInput(
            field: "contextRuleIds",
            reason: "Unable to resolve a unique context rule for callContract. "
                + "Pass the rule IDs through resolveContextRuleIds. Matched 2 rules: 1, 3."
        )
    }

    /// The readable message for `sdkError`.
    static func readableMessage(for sdkError: SmartAccountValidationException.InvalidInput) -> String {
        "The SDK could not select one context rule for this operation. "
            + "This transaction was not submitted. \(sdkError.message)"
    }

    /// Expects `error` to wrap `sdkError` and to keep the readable message
    /// through the screens' conversion: no user cancellation, then the
    /// redacted actionable message.
    static func expectReadable(
        _ error: ContextRuleSelectionError?,
        wrapping sdkError: SmartAccountValidationException.InvalidInput
    ) {
        guard let error else {
            Issue.record("Expected the readable rule-selection error.")
            return
        }
        #expect(error.cause === sdkError)
        #expect(!isUserCancellation(error))
        #expect(ActivityLogState.redact(actionableMessage(for: error)) == readableMessage(for: sdkError))
    }
}

// ============================================================================
// MARK: - Transfer and approve
// ============================================================================

/// Verifies that each transfer and approve entry reports the SDK's rule
/// selection failure readably and refreshes or logs no success.
@Suite("Rule selection: transfer and approve")
@MainActor
struct RuleSelectionTransferApproveTests {

    private let sdkError = RuleSelectionFixtures.selectionError()

    @Test("A single-signer transfer reports the readable selection error")
    func singleSignerTransfer() async throws {
        let txOps = MockTransactionOperations()
        txOps.error = sdkError
        let mainFlow = MockMainScreenFlow()
        let made = TransferFixtures.makeFlow(txOps: txOps, mainFlow: mainFlow)

        let error = await #expect(throws: ContextRuleSelectionError.self) {
            _ = try await made.flow.transfer(
                tokenContract: TransferFixtures.nativeTokenContract,
                recipient: TransferFixtures.recipientG,
                amount: "5",
                tokenLabel: "XLM"
            )
        }

        RuleSelectionFixtures.expectReadable(error, wrapping: sdkError)
        #expect(txOps.callCount == 1)
        #expect(mainFlow.refreshCallCount == 0)
        #expect(!made.log.entries.contains { $0.level == .success })
    }

    @Test("A multi-signer transfer reports the readable selection error")
    func multiSignerTransfer() async throws {
        let multiOps = MockMultiSignerManager()
        multiOps.error = sdkError
        let mainFlow = MockMainScreenFlow()
        let made = TransferFixtures.makeFlow(multiOps: multiOps, mainFlow: mainFlow)

        let error = await #expect(throws: ContextRuleSelectionError.self) {
            _ = try await made.flow.multiSignerTransfer(
                tokenContract: TransferFixtures.nativeTokenContract,
                recipient: TransferFixtures.recipientG,
                amount: "5",
                tokenLabel: "XLM",
                chosenSigners: [TransferFixtures.webAuthnSignerInfo().signer],
                delegatedSecrets: [:]
            )
        }

        RuleSelectionFixtures.expectReadable(error, wrapping: sdkError)
        #expect(multiOps.callCount == 1)
        #expect(mainFlow.refreshCallCount == 0)
        #expect(!made.log.entries.contains { $0.level == .success })
    }

    @Test("A single-signer approve reports the readable selection error")
    func singleSignerApprove() async throws {
        let made = ApproveFixtures.makeFlow()
        made.contractOps.error = sdkError

        let error = await #expect(throws: ContextRuleSelectionError.self) {
            _ = try await made.flow.approveAllowance(
                tokenContract: ApproveFixtures.demoTokenContract,
                spenderAddress: ApproveFixtures.spenderG,
                amount: "10",
                expirationLedger: 1_000_000
            )
        }

        RuleSelectionFixtures.expectReadable(error, wrapping: sdkError)
        #expect(made.contractOps.callCount == 1)
        #expect(!made.log.entries.contains { $0.level == .success })
    }

    @Test("A multi-signer approve reports the readable selection error")
    func multiSignerApprove() async throws {
        let made = ApproveFixtures.makeFlow()
        made.multiOps.error = sdkError

        let error = await #expect(throws: ContextRuleSelectionError.self) {
            _ = try await made.flow.multiSignerApproveAllowanceWithChosenSigners(
                tokenContract: ApproveFixtures.demoTokenContract,
                spenderAddress: ApproveFixtures.spenderG,
                amount: "10",
                expirationLedger: 1_000_000,
                chosenSigners: [],
                delegatedSecrets: [:]
            )
        }

        RuleSelectionFixtures.expectReadable(error, wrapping: sdkError)
        #expect(made.multiOps.callCount == 1)
        #expect(!made.log.entries.contains { $0.level == .success })
    }
}

// ============================================================================
// MARK: - Context rules
// ============================================================================

/// Verifies that removing a rule, adding a rule and delegating to an agent
/// report the SDK's rule selection failure readably.
@Suite("Rule selection: context rules and delegation")
@MainActor
struct RuleSelectionContextRuleTests {

    private let sdkError = RuleSelectionFixtures.selectionError()

    @Test("Removing a rule reports the readable selection error")
    func removeRule() async throws {
        let made = ContextRuleFixtures.makeFlow()
        made.manager.removeError = sdkError

        let error = await #expect(throws: ContextRuleSelectionError.self) {
            _ = try await made.flow.removeContextRule(
                ruleId: 1,
                ruleName: "default",
                totalRuleCount: 2,
                selectedSigners: [],
                delegatedSecrets: [:]
            )
        }

        RuleSelectionFixtures.expectReadable(error, wrapping: sdkError)
        #expect(made.manager.removeCallCount == 1)
        #expect(!made.log.entries.contains { $0.level == .success })
    }

    @Test("Adding a rule reports the readable selection error")
    func addRule() async throws {
        let made = ContextRuleFixtures.makeFlow()
        made.manager.addError = sdkError

        let error = await #expect(throws: ContextRuleSelectionError.self) {
            _ = try await made.flow.addContextRule(
                contextType: .defaultRule,
                name: "Rule",
                validUntil: nil,
                signers: [ContextRuleFixtures.makePasskeySigner()],
                policies: [],
                selectedSigners: [],
                delegatedSecrets: [:]
            )
        }

        RuleSelectionFixtures.expectReadable(error, wrapping: sdkError)
        #expect(made.manager.addCallCount == 1)
        #expect(!made.log.entries.contains { $0.level == .success })
    }

    @Test("Delegating to an agent returns and logs the readable selection error")
    func delegateToAgent() async throws {
        let made = ContextRuleFixtures.makeFlow()
        made.manager.addError = sdkError
        let flow = DelegateToAgentFlow(contextRuleFlow: made.flow, activityLog: made.log)

        let result = await flow.delegateToAgent(
            agentPublicKey: String(repeating: "ab", count: 32),
            tokenContract: ContextRuleFixtures.contractId,
            amount: "100.0",
            periodLedgers: 17_280,
            validUntilOffsetLedgers: 0,
            tokenDecimals: 7
        )

        let readable = RuleSelectionFixtures.readableMessage(for: sdkError)
        #expect(result == DelegationResult(success: false, error: readable))
        #expect(made.manager.addCallCount == 1)
        #expect(made.log.entries.contains { $0.level == .error && $0.message == "Delegation failed: \(readable)" })
    }
}
