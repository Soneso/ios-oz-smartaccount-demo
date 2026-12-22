// ErrorUtils.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - User Cancellation Detection
// ============================================================================

/// Returns true if the error represents a user-initiated cancellation of a
/// passkey or wallet-signing ceremony.
///
/// The primary check is a typed match against `WebAuthnException.Cancelled`,
/// the concrete cancellation type thrown by the iOS SDK's smart-account layer.
/// A substring fallback covers non-SDK errors (e.g. system AuthenticationServices
/// cancellations) whose descriptions contain common cancellation phrases.
///
/// Using this overload is preferred over the `String`-based overload because
/// typed matching cannot be fooled by adversarial error messages that happen to
/// contain the word "cancelled".
///
/// - Parameter error: The error to classify.
public func isUserCancellation(_ error: Error) -> Bool {
    if error is WebAuthnException.Cancelled {
        return true
    }
    // Flow-typed errors are never user cancellations. Their descriptions can
    // embed user-entered data (e.g. an amount string containing "cancelled"),
    // which the substring fallback would misclassify. A rule-selection error
    // embeds SDK text about the account's rules, which is no cancellation either.
    if error is ContextRuleFlowError || error is ContextRuleSelectionError {
        return false
    }
    return isUserCancellationByMessage(error.localizedDescription)
}

/// Returns true if the error message indicates the user deliberately cancelled
/// a passkey or wallet-signing ceremony.
///
/// Substring matching is a fallback for non-SDK errors. Prefer the `Error`
/// overload when the thrown type is known.
///
/// - Parameter message: An error message string (typically lowercased on entry).
private func isUserCancellationByMessage(_ message: String) -> Bool {
    let lower = message.lowercased()
    if lower.contains("cancelled") { return true }
    if lower.contains("cancel") && lower.contains("user") { return true }
    if lower.contains("abort") && lower.contains("user") { return true }
    return false
}

// ============================================================================
// MARK: - Actionable Error Messages
// ============================================================================

/// The plain explanation of the contract's UnvalidatedContext error (#3002).
let unvalidatedContextMessage = "The account did not accept the signatures. A rule without policies needs " +
    "a signature from each of its signers, and a rule with policies needs the signatures its policies require."

/// The displayable message of an unsuccessful transaction result: the plain
/// explanation for UnvalidatedContext (#3002), otherwise the redacted SDK error.
///
/// - Parameter error: The error text of the result.
func transactionResultMessage(_ error: String?) -> String {
    if OZContractErrorCodes.decodeFromMessage(error)?.code == OZContractErrorCodes.unvalidatedContext {
        return unvalidatedContextMessage
    }
    return ActivityLogState.redact(error ?? "Unknown error")
}

/// Converts an arbitrary thrown error to a human-readable string suitable for
/// displaying in the activity log or an error banner.
///
/// Rules:
/// - User cancellations return "Operation cancelled." (neutral tone).
/// - A provenance refusal from an indexer answer that the indexer can correct
///   by itself (incomplete entry, reducer errors, malformed answer) keeps the
///   SDK message and adds that a later attempt can pass. Every other reason
///   keeps only the SDK message, which says what to change.
/// - Errors conforming to `LocalizedError` return `errorDescription` if non-nil.
/// - All others return `localizedDescription`.
/// - The message is never a raw stack trace or full XDR payload.
///
/// - Parameter error: The error that was caught.
public func actionableMessage(for error: Error) -> String {
    if isUserCancellation(error) {
        return "Operation cancelled."
    }
    if let provenance = error as? SmartAccountWalletException.ProvenanceUnverified,
       let reason = provenance.reason,
       [.indexerTargetIncomplete, .indexerReducerErrors, .indexerMalformed].contains(reason) {
        return "\(provenance.message). A later attempt can pass this check, so try again later."
    }
    // The contract reports UnvalidatedContext as a bare error code.
    if let simulation = error as? SmartAccountTransactionException.SimulationFailed,
       OZContractErrorCodes.decodeFromSimulationFailure(simulation)?.code == OZContractErrorCodes.unvalidatedContext {
        return unvalidatedContextMessage
    }
    // SDK-typed smart-account errors carry a curated `message` field
    // identifying the specific failure (contract error code, simulation
    // failure, signature gating, etc.). Surface it directly so the UI shows
    // an actionable message instead of falling through to the generic
    // `localizedDescription` which collapses non-`LocalizedError` types to
    // an opaque "The operation couldn't be completed" placeholder.
    if let sdkException = error as? SmartAccountException {
        return sdkException.message
    }
    if let urlError = error as? URLError {
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost:
            return "Network unavailable. Check your connection and retry."
        case .timedOut:
            return "Request timed out. Retry, or check the network."
        case .cannotFindHost, .cannotConnectToHost:
            return "Could not reach the server. Check the RPC endpoint."
        default:
            return urlError.localizedDescription
        }
    }
    if let localized = error as? LocalizedError, let desc = localized.errorDescription {
        return desc
    }
    return error.localizedDescription
}

// ============================================================================
// MARK: - Connection Failures
// ============================================================================

/// Shows and logs a failed connection attempt. A cancelled task does neither; a
/// cancelled passkey ceremony is logged and not shown.
@MainActor
func handleConnectionError(_ error: Error, activityLog: ActivityLogState, _ setError: (String) -> Void) {
    if error is CancellationError {
        return
    }
    if isUserCancellation(error) {
        activityLog.info("Passkey authentication cancelled")
    } else {
        let redacted = ActivityLogState.redact(actionableMessage(for: error))
        setError(redacted)
        activityLog.error("Connection failed: \(redacted)")
    }
}

// ============================================================================
// MARK: - Readable Rule-Selection Errors
// ============================================================================

/// Explains that the SDK could not select one context rule for an operation,
/// keeping the SDK error as its cause.
public struct ContextRuleSelectionError: LocalizedError {

    /// The SDK error this explanation wraps, unchanged.
    public let cause: SmartAccountValidationException.InvalidInput

    /// The explanation followed by the SDK message.
    public var errorDescription: String? {
        "The SDK could not select one context rule for this operation. " +
        "This transaction was not submitted. \(cause.message)"
    }
}

/// Runs `operation` and makes only the SDK's context-rule selection error
/// readable, as a ``ContextRuleSelectionError``.
///
/// The SDK reports an automatic rule selection that found no candidate or more
/// than one as an invalid input for `contextRuleIds`, before anything is
/// submitted. Every other error, task cancellation included, passes unchanged.
///
/// - Parameters:
///   - isolation: The caller's actor; `operation` runs on it.
///   - operation: The SDK operation that selects context rules.
/// - Returns: The result of `operation`.
/// - Throws: ``ContextRuleSelectionError`` for a rule-selection failure, any
///   other error of `operation` unchanged.
public func withReadableRuleErrors<T>(
    isolation: isolated (any Actor)? = #isolation,
    _ operation: () async throws -> T
) async throws -> T {
    do {
        return try await operation()
    } catch let error as SmartAccountValidationException.InvalidInput
        where error.message.hasPrefix("Invalid input for contextRuleIds:") {
        throw ContextRuleSelectionError(cause: error)
    }
}

// ============================================================================
// MARK: - RPC Failure Messages
// ============================================================================

/// The message a failed Soroban RPC request carries.
///
/// `SorobanRpcRequestError` has no localized description of its own, so its
/// `localizedDescription` is only the generic "The operation couldn't be
/// completed" text.
///
/// - Parameter error: The failure the SDK reported for the request.
func rpcFailureMessage(_ error: SorobanRpcRequestError) -> String {
    switch error {
    case .requestFailed(let message), .parsingResponseFailed(let message, _):
        return message
    case .errorResponse(let rpcError):
        return rpcError.message ?? "RPC error \(rpcError.code)"
    }
}

// ============================================================================
// MARK: - Validation Helpers
// ============================================================================

/// Returns true if `input` is a syntactically valid Stellar contract address.
///
/// Delegates to `String.isValidContractId()` from the iOS SDK, which performs
/// full StrKey base32 decoding and CRC-16 checksum verification (the same check
/// used internally by `OZValidation`). Whitespace is trimmed before the check.
///
/// - Parameter input: The raw string from user input or a stored value.
public func isValidContractAddress(_ input: String) -> Bool {
    input.trimmingCharacters(in: .whitespacesAndNewlines).isValidContractId()
}

/// Returns true if `input` is a non-blank, non-whitespace-only string.
public func isNonBlank(_ input: String) -> Bool {
    !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}
