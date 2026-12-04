// ApprovalInboxSelectionTests.swift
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
// MARK: - Rule selection and cancellation
// ============================================================================

@Suite("ApprovalInboxFlow: Rule selection and cancellation")
struct ApprovalInboxFlowSelectionTests {

    @MainActor
    private func transferRequest() -> CoordinationRequest {
        InboxFixtures.request(targetFn: "transfer", args: InboxFixtures.transferArgs(
            from: InboxFixtures.smartAccount,
            to: InboxFixtures.recipientG,
            amount: "1500000000"
        ))
    }

    @Test(
        "A rule-selection failure leaves the request pending, reports nothing and records no hash",
        arguments: [
            "Unable to resolve a unique context rule for callContract. "
                + "Pass the rule IDs through resolveContextRuleIds. Matched 2 rules: 1, 3.",
            "No context rule matches callContract. Add a rule for this context type or a Default rule."
        ]
    )
    @MainActor
    func ruleSelectionFailureKeepsRequestPending(reason: String) async throws {
        let request = transferRequest()
        let coordination = MockCoordinationClient()
        coordination.pending = [request]
        let contractCall = MockContractCallOperations()
        let sdkError = SmartAccountValidationException.invalidInput(field: "contextRuleIds", reason: reason)
        contractCall.error = sdkError
        let state = InboxFixtures.connectedState()
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall, state: state)

        let result = try await flow.approveRequest(request)

        #expect(!result.success)
        #expect(!result.confirmedOnChain)
        #expect(result.error == "The SDK could not select one context rule for this operation. "
            + "This transaction was not submitted. \(sdkError.message)")
        #expect(coordination.approveCalls.isEmpty)
        #expect(coordination.rejectCalls.isEmpty)
        #expect(state.confirmedApprovalHash(requestId: request.id) == nil)
    }

    @Test("A passkey cancellation during approval stays a neutral failed result")
    @MainActor
    func passkeyCancellationIsNeutral() async throws {
        let request = transferRequest()
        let coordination = MockCoordinationClient()
        coordination.pending = [request]
        let contractCall = MockContractCallOperations()
        contractCall.error = WebAuthnException.Cancelled(message: "User cancelled passkey ceremony.", cause: nil)
        let log = ActivityLogState()
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall, log: log)

        let result = try await flow.approveRequest(request)

        #expect(!result.success)
        #expect(result.error == "Passkey authentication cancelled")
        #expect(!log.entries.contains { $0.level == .error })
        #expect(coordination.approveCalls.isEmpty)
    }

    @Test("Cancellation during the pre-submit re-check propagates before any submission")
    @MainActor
    func cancellationDuringRecheckPropagates() async throws {
        let request = transferRequest()
        let coordination = MockCoordinationClient()
        coordination.getError = CancellationError()
        let contractCall = MockContractCallOperations()
        contractCall.result = OZTransactionResult(success: true, hash: InboxFixtures.txHash, error: nil)
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall)

        await #expect(throws: CancellationError.self) {
            _ = try await flow.approveRequest(request)
        }

        #expect(contractCall.callCount == 0)
        #expect(coordination.approveCalls.isEmpty)
    }

    @Test("Cancellation during the submission propagates without a report or a recorded hash")
    @MainActor
    func cancellationDuringSubmitPropagates() async throws {
        let request = transferRequest()
        let coordination = MockCoordinationClient()
        coordination.pending = [request]
        let contractCall = MockContractCallOperations()
        contractCall.error = CancellationError()
        let state = InboxFixtures.connectedState()
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall, state: state)

        await #expect(throws: CancellationError.self) {
            _ = try await flow.approveRequest(request)
        }

        #expect(coordination.approveCalls.isEmpty)
        #expect(state.confirmedApprovalHash(requestId: request.id) == nil)
    }

    @Test("Cancellation during the report-back propagates and keeps the confirmed hash")
    @MainActor
    func cancellationDuringReportKeepsHash() async throws {
        let request = transferRequest()
        let coordination = MockCoordinationClient()
        coordination.pending = [request]
        coordination.approveError = CancellationError()
        let contractCall = MockContractCallOperations()
        contractCall.result = OZTransactionResult(success: true, hash: InboxFixtures.txHash, error: nil)
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall)

        await #expect(throws: CancellationError.self) {
            _ = try await flow.approveRequest(request)
        }

        #expect(contractCall.callCount == 1)
        #expect(flow.isAwaitingReport(request.id))
    }

    @Test("Cancellation during a retried report propagates and keeps the confirmed hash")
    @MainActor
    func cancellationDuringRetryReportKeepsHash() async throws {
        let request = transferRequest()
        let coordination = MockCoordinationClient()
        coordination.pending = [request]
        coordination.approveError = CoordinationError(message: "network down")
        let contractCall = MockContractCallOperations()
        contractCall.result = OZTransactionResult(success: true, hash: InboxFixtures.txHash, error: nil)
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall)
        let first = try await flow.approveRequest(request)
        #expect(first.confirmedOnChain)

        coordination.approveError = CancellationError()
        await #expect(throws: CancellationError.self) {
            _ = try await flow.retryReport(request)
        }

        #expect(contractCall.callCount == 1)
        #expect(flow.isAwaitingReport(request.id))
    }

    @Test("Cancellation during a rejection propagates")
    @MainActor
    func cancellationDuringRejectPropagates() async throws {
        let request = transferRequest()
        let coordination = MockCoordinationClient()
        coordination.rejectError = CancellationError()
        let log = ActivityLogState()
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: nil, log: log)

        await #expect(throws: CancellationError.self) {
            _ = try await flow.rejectRequest(request, note: "no")
        }

        #expect(coordination.rejectCalls.count == 1)
        #expect(!log.entries.contains { $0.level == .error })
    }
}
