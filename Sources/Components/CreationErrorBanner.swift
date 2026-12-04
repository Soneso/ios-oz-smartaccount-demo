// CreationErrorBanner.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation

// ============================================================================
// MARK: - CreationErrorBanner
// ============================================================================

/// The banner `WalletCreationScreenCore` shows for an error thrown by
/// `WalletCreationFlow.createWallet`.
enum CreationErrorBanner: Equatable {

    /// The neutral notice for a cancelled passkey prompt.
    case cancelled(message: String)

    /// The failure banner.
    case failed(message: String)

    /// The banner for `error`, or `nil` for task cancellation, which shows nothing.
    init?(error: Error) {
        if error is CancellationError {
            return nil
        }
        if let walletError = error as? WalletCreationError {
            // A creation-flow error is never a user cancellation, so it is
            // matched before the cancellation check.
            switch walletError {
            case .invalidUsername(let reason):
                self = .failed(message: "Failed to create wallet: \(ActivityLogState.redact(reason))")
            case .webAuthnKeyFormatInvalid, .creationFailed:
                let description = walletError.errorDescription ?? actionableMessage(for: error)
                self = .failed(message: "Failed to create wallet: \(ActivityLogState.redact(description))")
            }
        } else if isUserCancellation(error) {
            self = .cancelled(message: "Passkey registration cancelled by user")
        } else {
            let description = actionableMessage(for: error)
            self = .failed(message: "Failed to create wallet: \(ActivityLogState.redact(description))")
        }
    }
}
