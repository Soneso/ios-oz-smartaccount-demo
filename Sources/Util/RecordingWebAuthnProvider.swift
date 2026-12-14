// RecordingWebAuthnProvider.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - RecordingWebAuthnProvider
// ============================================================================

/// Delegates to another `WebAuthnProvider` and remembers the credential id of
/// the last failed authentication, so a failed multi-signer operation can
/// name the passkey that did not sign. A cancelled prompt is no failure to
/// sign and is not remembered.
public final class RecordingWebAuthnProvider: WebAuthnProvider, @unchecked Sendable {

    private let inner: WebAuthnProvider
    private let lock = NSLock()
    private var failedCredentialId: Data?

    /// Wraps `inner`.
    public init(_ inner: WebAuthnProvider) {
        self.inner = inner
    }

    /// Returns the credential id of the last authentication when it failed and
    /// named exactly one credential, then forgets it. Returns `nil` after a
    /// success, a registration, or an earlier call.
    public func takeFailedCredentialId() -> Data? {
        lock.withLock {
            defer { failedCredentialId = nil }
            return failedCredentialId
        }
    }

    public func register(challenge: Data, userId: Data, userName: String) async throws -> WebAuthnRegistrationResult {
        setFailedCredentialId(nil)
        return try await inner.register(challenge: challenge, userId: userId, userName: userName)
    }

    public func authenticate(
        challenge: Data,
        allowCredentials: [WebAuthnAllowCredential]?
    ) async throws -> WebAuthnAuthenticationResult {
        setFailedCredentialId(nil)
        do {
            return try await inner.authenticate(challenge: challenge, allowCredentials: allowCredentials)
        } catch {
            if !isUserCancellation(error), let allowCredentials, allowCredentials.count == 1 {
                setFailedCredentialId(allowCredentials[0].id)
            }
            throw error
        }
    }

    private func setFailedCredentialId(_ id: Data?) {
        lock.withLock { failedCredentialId = id }
    }
}

// ============================================================================
// MARK: - Failure messages that name the passkey
// ============================================================================

/// How a failed passkey operation is reported.
public enum PasskeyFailure: Equatable {

    /// The user cancelled the passkey prompt; no passkey failed to sign.
    case cancelled

    /// A passkey failed to sign; the message names it.
    case named(String)
}

/// Classifies `error` of a passkey operation: a user cancellation first, then
/// a failure of one named passkey of `provider`; `nil` for any other error.
public func passkeyFailure(_ error: Error, provider: WebAuthnProvider?) -> PasskeyFailure? {
    if isUserCancellation(error) { return .cancelled }
    return namedPasskeyFailure(error, provider: provider).map { .named($0) }
}

/// Returns a message that names the passkey whose authentication failed for
/// `error`, or `nil` when `error` is not a WebAuthn failure or the failed
/// request did not name one passkey of `provider`.
public func namedPasskeyFailure(_ error: Error, provider: WebAuthnProvider?) -> String? {
    guard let webAuthnError = error as? WebAuthnException,
          let recording = provider as? RecordingWebAuthnProvider,
          let credentialId = recording.takeFailedCredentialId() else {
        return nil
    }
    let label = truncateAddress(credentialId.base64URLEncodedString(), chars: 6)
    return "Passkey \(label) did not sign: \(webAuthnError.message)"
}
