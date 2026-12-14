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

    @Test("A cancelled prompt is reported as cancelled; a passkey that fails to sign is named")
    func passkeyFailures_reported() async throws {
        let request = request()
        let coordination = MockCoordinationClient()
        coordination.pending = [request]
        let contractCall = MockContractCallOperations()
        let state = InboxFixtures.connectedState()
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall, state: state)

        var recorded = await recordedPasskeyFailure()
        state.setWebAuthnProvider(recorded.provider)
        contractCall.error = WebAuthnException.Cancelled()
        let cancelled = try await flow.approveRequest(request)
        recorded = await recordedPasskeyFailure()
        state.setWebAuthnProvider(recorded.provider)
        contractCall.error = WebAuthnException.AuthenticationFailed(message: "No matching credential")
        let failed = try await flow.approveRequest(request)

        #expect(cancelled.error == "Passkey authentication cancelled")
        #expect(failed.error == "Passkey \(recorded.label) did not sign: No matching credential")
    }

    private static func failedResult(code: Int) -> OZTransactionResult {
        OZTransactionResult(success: false, hash: nil, error: "Transaction failed: Error(Contract, #\(code))")
    }

    @Test("An unsuccessful result with UnvalidatedContext (#3002) gets the plain message; another code keeps it")
    func unvalidatedContextResult_plainMessage() async throws {
        let request = request()
        let coordination = MockCoordinationClient()
        coordination.pending = [request]
        let contractCall = MockContractCallOperations()
        let flow = InboxFixtures.makeFlow(coordination: coordination, contractCall: contractCall)

        contractCall.result = Self.failedResult(code: 3002)
        let unvalidated = try await flow.approveRequest(request)
        contractCall.result = Self.failedResult(code: 3000)
        let other = try await flow.approveRequest(request)

        #expect(unvalidated.error == "Approval failed: \(unvalidatedContextMessage)")
        #expect(other.error == "Approval failed: Transaction failed: Error(Contract, #3000)")
    }
}
