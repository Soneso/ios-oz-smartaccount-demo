// CreationErrorBannerTests.swift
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
// MARK: - CreationErrorBannerTests
// ============================================================================

/// Verifies which banner the wallet creation screen shows for an error that
/// `WalletCreationFlow.createWallet` propagates.
@Suite("CreationErrorBanner")
struct CreationErrorBannerTests {

    @Test("Task cancellation shows no banner")
    func taskCancellationShowsNothing() {
        #expect(CreationErrorBanner(error: CancellationError()) == nil)
    }

    @Test("A cancelled passkey prompt shows the neutral notice")
    func passkeyCancellationIsNeutral() {
        let error = WebAuthnException.Cancelled(message: "User cancelled passkey ceremony.", cause: nil)
        #expect(CreationErrorBanner(error: error) == .cancelled(message: "Passkey registration cancelled by user"))
    }

    @Test("A system cancellation outside the SDK shows the neutral notice")
    func systemCancellationIsNeutral() {
        let error = NSError(
            domain: "com.apple.AuthenticationServices.AuthorizationError",
            code: 1001,
            userInfo: [NSLocalizedDescriptionKey: "The operation was cancelled by the user."]
        )
        #expect(CreationErrorBanner(error: error) == .cancelled(message: "Passkey registration cancelled by user"))
    }

    @Test("An invalid username shows its reason")
    func invalidUsernameShowsReason() {
        let error = WalletCreationError.invalidUsername(reason: "Username must not be empty")
        #expect(CreationErrorBanner(error: error) == .failed(
            message: "Failed to create wallet: Username must not be empty"
        ))
    }

    @Test("A creation-flow error stays a failure even when its text mentions a cancellation")
    func creationFlowErrorIsNeverCancellation() {
        let error = WalletCreationError.webAuthnKeyFormatInvalid(reason: "attestation cancelled midway")
        #expect(CreationErrorBanner(error: error) == .failed(
            message: "Failed to create wallet: Passkey key format invalid: attestation cancelled midway"
        ))
    }

    @Test("A creation that could not start shows the underlying message")
    func creationFailedShowsUnderlyingMessage() {
        let error = WalletCreationError.creationFailed(underlying: PlainError("Kit not initialized."))
        #expect(CreationErrorBanner(error: error) == .failed(message: "Failed to create wallet: Kit not initialized."))
    }

    @Test("Any other error shows its message in the failure banner")
    func otherErrorShowsFailure() {
        let error = ReferenceError("Relayer rejected the transaction")
        #expect(CreationErrorBanner(error: error) == .failed(
            message: "Failed to create wallet: Relayer rejected the transaction"
        ))
    }
}
