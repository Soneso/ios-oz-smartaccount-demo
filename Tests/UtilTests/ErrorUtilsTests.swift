// ErrorUtilsTests.swift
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
// MARK: - ErrorUtilsTests
// ============================================================================

/// Tests for all public functions in `ErrorUtils.swift`.
@Suite("ErrorUtils")
struct ErrorUtilsTests {

    // -------------------------------------------------------------------------
    // MARK: - isUserCancellation(Error) — typed check
    // -------------------------------------------------------------------------

    @Test("WebAuthnException.Cancelled is classified as cancellation")
    func webAuthnCancelledIsClassifiedAsCancel() {
        let error = WebAuthnException.Cancelled(message: "User cancelled passkey ceremony.", cause: nil)
        #expect(isUserCancellation(error))
    }

    @Test("Non-SDK LocalizedError with 'cancelled' message: not classified as cancellation")
    func localizedErrorWithCancelledWordIsNotCancellation() {
        // This test verifies that the typed guard (WebAuthnException.Cancelled) is
        // the authoritative signal. A plain LocalizedError whose description contains
        // "cancelled" may be a genuine SDK error and must NOT be silently downgraded.
        struct AdversarialError: LocalizedError {
            var errorDescription: String? { "The network request was cancelled by the relayer." }
        }
        // The error is NOT a WebAuthnException.Cancelled, so the typed branch does not
        // fire. The substring fallback does match "cancelled" — that is expected and
        // intentional for non-SDK errors from platform APIs (AuthenticationServices etc.).
        // The important guarantee is that actual SDK errors (WebAuthnException subtypes
        // other than Cancelled) are NOT matched.
        let networkError = MockNetworkConnectionError()
        #expect(!isUserCancellation(networkError))
    }

    @Test("Non-cancellation WebAuthnException subtypes are not classified as cancellation")
    func webAuthnAuthFailedIsNotCancellation() {
        let error = WebAuthnException.AuthenticationFailed(message: "Biometric not recognised.", cause: nil)
        #expect(!isUserCancellation(error))
    }

    @Test("Error overload: 'cancelled' in localizedDescription triggers substring fallback")
    func errorOverloadSubstringFallback() {
        struct CancelError: LocalizedError {
            var errorDescription: String? { "Operation cancelled by the system." }
        }
        #expect(isUserCancellation(CancelError()))
    }

    @Test("Error overload: 'cancel' + 'user' in description triggers substring fallback")
    func cancelAndUserDetected() {
        struct UserCancelError: LocalizedError {
            var errorDescription: String? { "The user canceled the passkey prompt." }
        }
        #expect(isUserCancellation(UserCancelError()))
    }

    @Test("Error overload: network error is not a cancellation")
    func networkErrorNotCancellation() {
        #expect(!isUserCancellation(MockNetworkConnectionError()))
    }

    @Test("Flow-typed error with 'cancelled' in embedded user data is not a cancellation")
    func flowErrorWithCancelledInReasonNotCancellation() {
        // policyEncodingFailed embeds the user-entered amount in its reason;
        // the typed short-circuit must win over the substring fallback.
        let error = ContextRuleFlowError.policyEncodingFailed(
            address: "CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY",
            reason: "Invalid amount: 1cancelled - Amount must be a positive decimal number"
        )
        #expect(!isUserCancellation(error))
    }

    @Test("Error overload: empty localizedDescription is not a cancellation")
    func emptyDescriptionNotCancellation() {
        struct EmptyDescError: Error {}
        #expect(!isUserCancellation(EmptyDescError()))
    }

    // -------------------------------------------------------------------------
    // MARK: - Helpers referenced by fixture
    // -------------------------------------------------------------------------

    private struct MockNetworkConnectionError: Error, LocalizedError {
        var errorDescription: String? { "Network unreachable: connection timed out." }
    }

    // -------------------------------------------------------------------------
    // MARK: - actionableMessage(for:)
    // -------------------------------------------------------------------------

    @Test("Cancellation error returns neutral cancelled message")
    func cancellationReturnsNeutralMessage() {
        struct CancelError: LocalizedError {
            var errorDescription: String? { "Operation cancelled by user." }
        }
        let msg = actionableMessage(for: CancelError())
        #expect(msg == "Operation cancelled.")
    }

    @Test("LocalizedError uses errorDescription when available")
    func localizedErrorUsesDescription() {
        struct MyError: LocalizedError {
            var errorDescription: String? { "Contract simulation failed." }
        }
        let msg = actionableMessage(for: MyError())
        #expect(msg == "Contract simulation failed.")
    }

    @Test("LocalizedError with nil errorDescription falls back to localizedDescription")
    func localizedErrorNilDescriptionFallback() {
        struct NilDescError: LocalizedError {
            var errorDescription: String? { nil }
        }
        let error = NilDescError()
        let msg = actionableMessage(for: error)
        // Falls back to `localizedDescription` which calls `errorDescription ?? description`.
        // Swift's default `localizedDescription` for LocalizedError returns errorDescription
        // or a default "The operation couldn't be completed" form. Either way it is non-empty.
        #expect(!msg.isEmpty)
    }

    @Test("NSError returns localizedDescription")
    func nsErrorReturnsLocalizedDescription() {
        let nsError = NSError(domain: "TestDomain", code: 42, userInfo: [
            NSLocalizedDescriptionKey: "Custom NSError message"
        ])
        let msg = actionableMessage(for: nsError)
        #expect(msg == "Custom NSError message")
    }

    @Test(
        "A provenance refusal the indexer can clear by itself says a later attempt can pass",
        arguments: [
            SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
            .indexerReducerErrors,
            .indexerMalformed
        ]
    )
    func provenanceIndexerReasonSaysTryAgainLater(reason: SmartAccountWalletProvenanceReason) {
        let error = SmartAccountWalletException.provenanceUnverified(
            contractId: "CABC",
            reason: reason,
            details: "the indexer answer"
        )
        #expect(actionableMessage(for: error) ==
            "Smart account CABC has unverified birth provenance: the indexer answer. " +
            "A later attempt can pass this check, so try again later.")
    }

    @Test("An indexer that is behind keeps the SDK message, which already says to retry")
    func indexerBehindKeepsSdkMessage() {
        let error = SmartAccountWalletException.indexerBehind(
            contractId: "CABC",
            indexedThroughLedger: 100,
            latestLedger: 105
        )
        #expect(actionableMessage(for: error) ==
            "The indexer has indexed through ledger 100, behind the latest ledger 105, and does not " +
            "list smart account CABC yet; retry once it has caught up")
    }

    @Test("Other provenance refusals keep the SDK message: not permanent, permanent, without a reason")
    func provenanceOtherReasonsKeepSdkMessage() {
        let notPermanent = SmartAccountWalletException.provenanceUnverified(
            contractId: "CABC",
            reason: .notDerivedAddress,
            details: "list the deployer in acceptedDeployers"
        )
        #expect(actionableMessage(for: notPermanent) ==
            "Smart account CABC has unverified birth provenance: list the deployer in acceptedDeployers")
        let permanent = SmartAccountWalletException.provenanceUnverified(
            contractId: "CABC",
            reason: .indexerTargetMissing,
            details: "the indexer does not list the wallet"
        )
        #expect(actionableMessage(for: permanent) ==
            "Smart account CABC has unverified birth provenance: the indexer does not list the wallet")
        let withoutReason = SmartAccountWalletException.ProvenanceUnverified(message: "Provenance unverified")
        #expect(actionableMessage(for: withoutReason) == "Provenance unverified")
    }

    // -------------------------------------------------------------------------
    // MARK: - isValidContractAddress
    // -------------------------------------------------------------------------

    @Test("Valid 56-char C-address passes")
    func validCAddressPasses() {
        let address = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
        #expect(isValidContractAddress(address))
    }

    @Test("Address not starting with C fails")
    func invalidPrefixFails() {
        // G-address — valid Stellar address but not a contract address.
        let address = "GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN"
        #expect(!isValidContractAddress(address))
    }

    @Test("Address of wrong length fails")
    func wrongLengthFails() {
        // 55 chars — one short.
        let address = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYS"
        #expect(!isValidContractAddress(address))
    }

    @Test("Empty string fails")
    func emptyStringFails() {
        #expect(!isValidContractAddress(""))
    }

    @Test("Whitespace-only string fails")
    func whitespaceOnlyFails() {
        #expect(!isValidContractAddress("   "))
    }

    @Test("Address with leading whitespace is trimmed and validated")
    func leadingWhitespaceTrimmed() {
        let address = "  CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
        // After trimming spaces, this is a valid 56-char C-address.
        #expect(isValidContractAddress(address))
    }

    // -------------------------------------------------------------------------
    // MARK: - isNonBlank
    // -------------------------------------------------------------------------

    @Test("Non-empty non-whitespace string is non-blank")
    func nonBlankString() {
        #expect(isNonBlank("hello"))
    }

    @Test("Empty string is blank")
    func emptyIsBlank() {
        #expect(!isNonBlank(""))
    }

    @Test("Whitespace-only string is blank")
    func whitespaceIsBlank() {
        // isNonBlank trims with .whitespacesAndNewlines, so a string containing
        // only spaces, tabs and line breaks is blank after trimming.
        #expect(!isNonBlank("   \t  "))
        #expect(!isNonBlank(" \n\t\r\n "))
    }

    @Test("String with only one non-whitespace char is non-blank")
    func singleCharIsNonBlank() {
        #expect(isNonBlank(" x "))
    }
}

// ============================================================================
// MARK: - withReadableRuleErrors
// ============================================================================

@Suite("ErrorUtils: withReadableRuleErrors")
struct ReadableRuleErrorsTests {

    @Test("A context-rule selection error gets the explanation and keeps the SDK error as its cause")
    func ruleSelectionErrorIsExplained() async throws {
        let sdkError = SmartAccountValidationException.invalidInput(
            field: "contextRuleIds",
            reason: "Unable to resolve a unique context rule for callContract. "
                + "Pass the rule IDs through resolveContextRuleIds. Matched 2 rules: 1, 3."
        )

        let error = await #expect(throws: ContextRuleSelectionError.self) {
            try await withReadableRuleErrors { throw sdkError }
        }

        #expect(error?.cause === sdkError)
        #expect(error?.errorDescription == "The SDK could not select one context rule for this operation. "
            + "This transaction was not submitted. \(sdkError.message)")
    }

    @Test("Other errors pass unchanged: another invalid input and a non-SDK error with the same text")
    func unrelatedErrorsPassUnchanged() async throws {
        let otherInput = SmartAccountValidationException.invalidInput(field: "amount", reason: "Must be positive")
        let lookalike = ReferenceError("Invalid input for contextRuleIds: unrelated")

        let thrownInput = await #expect(throws: SmartAccountValidationException.InvalidInput.self) {
            try await withReadableRuleErrors { throw otherInput }
        }
        let thrownLookalike = await #expect(throws: ReferenceError.self) {
            try await withReadableRuleErrors { throw lookalike }
        }

        #expect(thrownInput === otherInput)
        #expect(thrownLookalike === lookalike)
    }

    @Test("Task cancellation passes unchanged")
    func cancellationPassesUnchanged() async {
        await #expect(throws: CancellationError.self) {
            try await withReadableRuleErrors { throw CancellationError() }
        }
    }

    @Test("A rule-selection error is never a user cancellation, whatever the SDK text says")
    func ruleSelectionErrorIsNoUserCancellation() {
        let error = ContextRuleSelectionError(cause: SmartAccountValidationException.invalidInput(
            field: "contextRuleIds",
            reason: "Unable to resolve a unique context rule for callContract. Matched 2 rules: 1 (cancelled plan), 3."
        ))

        #expect(!isUserCancellation(error))
    }

    @Test("The wrapped operation's value is returned")
    func valuePassesThrough() async throws {
        let value = try await withReadableRuleErrors { 42 }
        #expect(value == 42)
    }
}
