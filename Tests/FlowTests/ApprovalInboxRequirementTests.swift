// ApprovalInboxRequirementTests.swift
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
// MARK: - Approval inbox
// ============================================================================

@Suite("ApprovalInboxFlow: signer requirement")
@MainActor
struct ApprovalInboxRequirementTests {

    private func request() -> CoordinationRequest {
        InboxFixtures.request(
            targetFn: "transfer",
            args: InboxFixtures.transferArgs(
                from: InboxFixtures.smartAccount, to: InboxFixtures.recipientG, amount: "1500000000"
            )
        )
    }

    @Test("A rule that needs signers beyond the connected passkey is refused and names them")
    func otherRequiredSigner_refused() async throws {
        let connected = TransferFixtures.webAuthnSignerInfo(credentialId: "cred", connectedCredentialId: "cred")
        let required = SignerRequirement(ruleName: "Agent", signers: [connected, RequirementFixtures.delegated])
        let load = SignerLoad(signers: required.signers, requirement: required, storedCredentialIds: [])
        let coordination = MockCoordinationClient()
        let contractCall = MockContractCallOperations()
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall) { _ in .loaded(load) }

        let result = try await flow.approveRequest(request())

        #expect(!result.success)
        #expect(result.error == "Rule \"Agent\" has no policies, so this call also needs a signature from " +
            "\(RequirementFixtures.delegated.messageLabel). " +
            "This demo approves inbox requests with the connected passkey only.")
        #expect(contractCall.callCount == 0)
    }

    @Test("A failed load submits nothing and asks for a retry; the retry submits")
    func loadFailure_thenRetry() async throws {
        let coordination = MockCoordinationClient()
        let request = request()
        coordination.pending = [request]
        let contractCall = MockContractCallOperations()
        contractCall.result = OZTransactionResult(success: true, hash: InboxFixtures.txHash, error: nil)
        let attempts = Box(0)
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall) { _ in
            attempts.value += 1
            return attempts.value == 1
                ? .failed(message: "Could not load the account's signers: rpc down")
                : .loaded(.empty)
        }

        let first = try await flow.approveRequest(request)
        let afterFirst = contractCall.callCount
        let second = try await flow.approveRequest(request)

        #expect(first.error == "Could not load the account's signers: rpc down Tap Approve to try again.")
        #expect(afterFirst == 0)
        #expect(second.success)
        #expect(contractCall.callCount == 1)
    }

    @Test("Nothing is submitted while the load is pending")
    func pendingLoad_submitsNothing() async throws {
        let coordination = MockCoordinationClient()
        let request = request()
        coordination.pending = [request]
        let contractCall = MockContractCallOperations()
        contractCall.result = OZTransactionResult(success: true, hash: InboxFixtures.txHash, error: nil)
        let release = Box<CheckedContinuation<Void, Never>?>(nil)
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall) { _ in
            await withCheckedContinuation { release.value = $0 }
            return .loaded(.empty)
        }

        let approval = Task { try await flow.approveRequest(request) }
        #expect(await eventually { release.value != nil }, "the approval waits for the signer load")
        #expect(contractCall.callCount == 0)
        release.value?.resume()
        let result = try await approval.value

        #expect(result.success)
        #expect(contractCall.callCount == 1)
    }
}
