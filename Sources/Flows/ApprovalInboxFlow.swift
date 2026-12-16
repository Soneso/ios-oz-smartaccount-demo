// ApprovalInboxFlow.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - Rejection-reason mapping
// ============================================================================

/// Maps an on-chain contract error `reason` code to a human-readable name.
///
/// The numbers come from the OpenZeppelin smart-account contract's `Error`
/// enum and are surfaced by the SDK via `OZContractErrorCodes`. Unknown codes
/// fall back to a generic `Contract error #<n>` label so the inbox never hides
/// a rejection it cannot name.
public func describeRejectionReason(_ reason: Int) -> String {
    switch reason {
    case OZContractErrorCodes.mathOverflow:
        return "Math overflow"
    case OZContractErrorCodes.keyDataTooLarge:
        return "Key data too large"
    case OZContractErrorCodes.contextRuleIdsLengthMismatch:
        return "Context rule IDs length mismatch"
    case OZContractErrorCodes.nameTooLong:
        return "Name too long"
    case OZContractErrorCodes.unauthorizedSigner:
        return "Unauthorized signer"
    default:
        return "Contract error #\(reason)"
    }
}

// ============================================================================
// MARK: - DecodedCall
// ============================================================================

/// The call shape the inbox recognised in a request's decoded arguments.
public enum DecodedCallKind: Sendable, Equatable {

    /// `transfer(from, to, amount)` — the recipient is the `to` argument.
    case transfer

    /// `approve(from, spender, amount, expiration)` — the recipient is the
    /// `spender` argument.
    case approve

    /// A shape the inbox does not special-case; the full argument list is shown.
    case unknown

    /// The stored arguments could not be decoded at all.
    case undecodable
}

/// A single decoded argument rendered for an unrecognised call shape.
public struct DecodedArgument: Sendable, Equatable, Identifiable {

    /// Position + type label, for example `Arg 1 (address)`.
    public let label: String

    /// Human-readable value (a decoded address, integer, symbol, or — for
    /// exotic types — the verbatim base64 that re-submits).
    public let value: String

    public var id: String { label }

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// Authoritative consent data derived from a request's stored `args`.
///
/// These values come from decoding the opaque base64 `XdrSCVal` arguments that
/// are actually re-submitted on-chain, NOT from the server-supplied,
/// display-only `amount` string. The card the user approves renders THESE
/// values so the displayed call matches the executed call exactly.
public struct DecodedCall: Sendable, Equatable {

    /// The recognised call shape.
    public let kind: DecodedCallKind

    /// Decoded recipient address (`to`/`spender`), or `nil` when the shape is
    /// unknown/undecodable.
    public let recipient: String?

    /// Label for ``recipient``: `Recipient` for transfer, `Spender` for approve.
    public let recipientLabel: String?

    /// ``amountBaseUnits`` formatted at the token's decimal scale, or `nil`.
    public let amount: String?

    /// Raw decoded on-chain amount in base units (the i128), or `nil`.
    public let amountBaseUnits: Int128?

    /// Full decoded argument list, populated when ``kind`` is
    /// ``DecodedCallKind/unknown``.
    public let arguments: [DecodedArgument]

    /// User-facing message when ``kind`` is ``DecodedCallKind/undecodable``.
    public let error: String?

    init(
        kind: DecodedCallKind,
        recipient: String? = nil,
        recipientLabel: String? = nil,
        amount: String? = nil,
        amountBaseUnits: Int128? = nil,
        arguments: [DecodedArgument] = [],
        error: String? = nil
    ) {
        self.kind = kind
        self.recipient = recipient
        self.recipientLabel = recipientLabel
        self.amount = amount
        self.amountBaseUnits = amountBaseUnits
        self.arguments = arguments
        self.error = error
    }
}

// ============================================================================
// MARK: - ApprovalResult / RejectionResult
// ============================================================================

/// Outcome of an ``ApprovalInboxFlow/approveRequest(_:)`` or
/// ``ApprovalInboxFlow/retryReport(_:)`` call.
///
/// ``success`` is true when the rebuilt call confirmed on-chain AND the result
/// was reported back. ``confirmedOnChain`` is true whenever the transaction
/// confirmed on-chain — even when reporting it back failed — so the inbox can
/// switch the card from a re-submittable "Approve" to an idempotent
/// "Retry report" and NEVER submit the same call twice.
public struct ApprovalResult: Sendable, Equatable {

    /// True when the call confirmed on-chain and the outcome was reported back.
    public let success: Bool

    /// On-chain transaction hash when known; `nil` otherwise.
    public let hash: String?

    /// Sanitised user-facing error message on failure; `nil` on success.
    public let error: String?

    /// True when the transaction confirmed on-chain regardless of whether the
    /// report-back succeeded. Once true, the request must never be re-submitted.
    public let confirmedOnChain: Bool

    public init(success: Bool, hash: String? = nil, error: String? = nil, confirmedOnChain: Bool = false) {
        self.success = success
        self.hash = hash
        self.error = error
        self.confirmedOnChain = confirmedOnChain
    }
}

/// Outcome of an ``ApprovalInboxFlow/rejectRequest(_:note:)`` call.
public struct RejectionResult: Sendable, Equatable {

    /// True when the rejection was recorded on the coordination server.
    public let success: Bool

    /// Sanitised user-facing error message on failure; `nil` on success.
    public let error: String?

    public init(success: Bool, error: String? = nil) {
        self.success = success
        self.error = error
    }
}

// ============================================================================
// MARK: - ApprovalInboxFlow
// ============================================================================

/// Business logic for the approval inbox (steps 4 + 5 of the agent-signer flow).
///
/// The single entry point the approval inbox screen uses to talk to the
/// coordination server and the smart-account SDK. Screens must not call into
/// the SDK or the HTTP client directly.
///
/// - ``loadPending()`` / ``pendingCount()`` — read the pending escalations the
///   agent posted, scoped client-side to the connected smart account.
/// - ``decodeCall(_:)`` — derive the authoritative consent data (recipient +
///   on-chain amount) from the stored base64 `XdrSCVal` arguments that are
///   actually re-submitted, NOT from the server-supplied display-only `amount`.
/// - ``approveRequest(_:)`` — rebuild the agent's EXACT call from the stored
///   arguments, sign it with the owner's passkey and let the SDK select the
///   authorizing context rule, then report the transaction hash back. If the
///   selection fails (7003), the transaction is not submitted and the request
///   stays pending.
/// - ``retryReport(_:)`` — re-report a previously confirmed on-chain approval
///   whose report-back POST failed, WITHOUT re-submitting on-chain.
/// - ``rejectRequest(_:note:)`` — decline the escalation with an optional note.
///
/// The coordination client and the contract-call submission are both injected,
/// so every path is unit-testable without a network or a live testnet. Task
/// cancellation propagates out of every action as `CancellationError`.
@MainActor
public final class ApprovalInboxFlow {

    // -------------------------------------------------------------------------
    // MARK: - Dependencies
    // -------------------------------------------------------------------------

    private let coordination: any CoordinationClientType
    private let activityLog: ActivityLogState
    private let demoState: DemoState
    private let contractCallProvider: @MainActor () -> (any ContractCallOperationsType)?
    private let loadSigners: @MainActor (_ target: String) async -> SignerLoadResult
    private let tokenDecimals: Int

    // -------------------------------------------------------------------------
    // MARK: - State
    // -------------------------------------------------------------------------

    /// True while an approve call is executing, guarding concurrent in-flight
    /// submissions.
    private var isApproving = false

    /// Marks a request that confirmed on-chain but produced no reportable hash.
    ///
    /// Stored in ``DemoState/confirmedApprovalHashes`` like a real hash so the
    /// "never re-submit" guard still trips for an approval that confirmed but
    /// returned no hash; ``isAwaitingReport(_:)`` excludes it because there is
    /// nothing to report.
    private static let confirmedNoHashSentinel = "<confirmed-without-hash>"

    private static let noWalletError = "No wallet connected. Connect a wallet to approve."

    /// Shown in place of Approve, and returned by ``approveRequest(_:)``, without
    /// a connected passkey: the approval signs with the connected passkey only.
    public static let needsPasskeyError = SignerRequirements.needsPasskeyMessage("Approving")
    private static let accountMismatchError =
        "This escalation targets a different smart account than the one you are connected to."

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    /// Creates a flow with injected dependencies.
    ///
    /// - Parameters:
    ///   - coordination: Client for the coordination server.
    ///   - activityLog: Receives progress messages.
    ///   - demoState: Source of the connected smart account address.
    ///   - contractCallProvider: Returns the single-signer submission adapter
    ///     for the connected kit (or `nil` when no wallet is connected).
    ///     Resolved lazily on each call so a kit that becomes available after
    ///     the flow is created is picked up without rebuilding the flow.
    ///   - loadSigners: Loads the account's signers and the requirement of the
    ///     rule that authorizes a call to the given target contract.
    ///   - tokenDecimals: Decimal scale used to format decoded amounts. Defaults
    ///     to the demo token's configured scale: the agent flow scopes the
    ///     delegation to the 7-decimal demo token, and the inbox does not make a
    ///     network call to resolve a per-request token's `decimals()`.
    public init(
        coordination: any CoordinationClientType,
        activityLog: ActivityLogState,
        demoState: DemoState,
        contractCallProvider: @escaping @MainActor () -> (any ContractCallOperationsType)?,
        loadSigners: @escaping @MainActor (_ target: String) async -> SignerLoadResult,
        tokenDecimals: Int = Int(DemoConfig.demoTokenDecimals)
    ) {
        self.coordination = coordination
        self.activityLog = activityLog
        self.demoState = demoState
        self.contractCallProvider = contractCallProvider
        self.loadSigners = loadSigners
        self.tokenDecimals = tokenDecimals
    }

    // -------------------------------------------------------------------------
    // MARK: - Reads
    // -------------------------------------------------------------------------

    /// Loads the pending escalations for the connected smart account,
    /// newest-first.
    ///
    /// The server filters only by status, so the listing is scoped client-side
    /// to `request.smartAccount == ` the connected account. Returns an empty
    /// list when no wallet is connected. Propagates ``CoordinationError`` so the
    /// screen can render an error state when the server is unreachable.
    public func loadPending() async throws -> [CoordinationRequest] {
        let pending = try await coordination.listPending()
        return scopeToConnectedAccount(pending)
    }

    /// Returns the number of pending escalations for the connected account.
    ///
    /// Used by the bell badge on the main screen. Scoped exactly like
    /// ``loadPending()``; zero when no wallet is connected.
    public func pendingCount() async throws -> Int {
        let pending = try await coordination.listPending()
        return scopeToConnectedAccount(pending).count
    }

    private func scopeToConnectedAccount(_ all: [CoordinationRequest]) -> [CoordinationRequest] {
        guard let account = demoState.contractId else { return [] }
        return all.filter { $0.smartAccount == account }
    }

    // -------------------------------------------------------------------------
    // MARK: - Decode (authoritative consent data)
    // -------------------------------------------------------------------------

    /// Decodes the authoritative consent data the user is actually authorising.
    ///
    /// Decodes each base64 `XdrSCVal` entry in `request.args` and, for the known
    /// `transfer(from, to, amount)` and `approve(from, spender, amount, expiry)`
    /// shapes, derives the on-chain recipient and amount. For any other shape the
    /// full decoded argument list is returned. The server-supplied
    /// `request.amount` is deliberately ignored: it is display-only and
    /// untrusted.
    public func decodeCall(_ request: CoordinationRequest) -> DecodedCall {
        let args: [SCValXDR]
        do {
            args = try ScValDecoding.decodeArgs(request.args)
        } catch {
            return DecodedCall(
                kind: .undecodable,
                error: "Cannot decode the stored call arguments. Do not approve."
            )
        }

        switch request.targetFn {
        case "transfer" where args.count == 3:
            if let decoded = decodeTransferLike(args, recipientIndex: 1, amountIndex: 2, recipientLabel: "Recipient") {
                return decoded
            }
        case "approve" where args.count == 4:
            if let decoded = decodeTransferLike(args, recipientIndex: 1, amountIndex: 2, recipientLabel: "Spender") {
                return decoded
            }
        default:
            break
        }

        // Unknown shape (or a known function with an unexpected argument count):
        // surface the full decoded argument list so nothing is hidden.
        return DecodedCall(kind: .unknown, arguments: summariseArgs(args, encoded: request.args))
    }

    private func decodeTransferLike(
        _ args: [SCValXDR],
        recipientIndex: Int,
        amountIndex: Int,
        recipientLabel: String
    ) -> DecodedCall? {
        guard let recipient = ScValDecoding.decodeAddress(args[recipientIndex]),
              let amountBaseUnits = ScValDecoding.decodeInt128(args[amountIndex]) else {
            return nil
        }
        return DecodedCall(
            kind: recipientLabel == "Spender" ? .approve : .transfer,
            recipient: recipient,
            recipientLabel: recipientLabel,
            amount: formatBaseUnitsAsDecimal(amountBaseUnits, decimals: tokenDecimals),
            amountBaseUnits: amountBaseUnits
        )
    }

    // -------------------------------------------------------------------------
    // MARK: - Approve (steps 4 + 5)
    // -------------------------------------------------------------------------

    /// Rebuilds and re-submits the agent's exact call, then reports the outcome.
    ///
    /// Before submitting, guards in order: a wallet must be connected with a
    /// passkey; the escalation must target the connected smart account (BEFORE
    /// any passkey ceremony); the stored arguments must decode; and a fresh
    /// `GET /requests/{id}` must still report `pending` (a stale inbox /
    /// cross-device resolution aborts the submission). Once a hash is confirmed,
    /// that request is recorded and can never be re-submitted — a failed
    /// report-back returns ``ApprovalResult/confirmedOnChain`` true so the inbox
    /// offers ``retryReport(_:)`` instead of a second submit.
    ///
    /// - Throws: `CancellationError` when the task is cancelled; the request
    ///   stays pending, and a hash confirmed before the cancellation stays recorded.
    public func approveRequest(_ request: CoordinationRequest) async throws -> ApprovalResult {
        guard !isApproving else {
            return ApprovalResult(success: false, error: "An approval is already in progress.")
        }
        isApproving = true
        defer { isApproving = false }

        // If this request already confirmed on-chain, never re-submit: route to
        // the idempotent report-back path instead. The dedup map lives on
        // `DemoState`, so this guard trips even for a flow instance rebuilt after
        // navigation (a fresh inbox view) that never saw the original submission.
        if demoState.confirmedApprovalHash(requestId: request.id) != nil {
            return try await retryReport(request)
        }

        let contractCall: any ContractCallOperationsType
        let targetArgs: [SCValXDR]
        switch preparedCall(request) {
        case .ready(let call, let args):
            contractCall = call
            targetArgs = args
        case .refused(let message):
            return ApprovalResult(success: false, error: message)
        }
        if let refusal = try await submissionRefusal(request) {
            return ApprovalResult(success: false, error: refusal)
        }

        activityLog.info(
            "Approving agent call \(request.targetFn) on \(truncateAddress(request.target))"
        )

        let result: OZTransactionResult
        do {
            result = try await withReadableRuleErrors {
                try await contractCall.contractCall(
                    target: request.target,
                    targetFn: request.targetFn,
                    targetArgs: targetArgs
                )
            }
        } catch let error as CancellationError {
            throw error
        } catch {
            switch passkeyFailure(error, provider: demoState.webAuthnProvider) {
            case .cancelled:
                activityLog.info("Passkey authentication cancelled")
                return ApprovalResult(success: false, error: "Passkey authentication cancelled")
            case .named(let named):
                activityLog.error("Approval failed: \(named)")
                return ApprovalResult(success: false, error: named)
            case nil:
                break
            }
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Approval failed: \(message)")
            return ApprovalResult(success: false, error: message)
        }

        guard result.success else {
            let message = "Approval failed: \(transactionResultMessage(result.error))"
            activityLog.error(message)
            return ApprovalResult(success: false, error: message)
        }

        let hash = result.hash ?? ""
        // The transaction confirmed on-chain. From here on this request must
        // NEVER be re-submitted, even when the hash is empty or report-back
        // fails. Record it on `DemoState` before attempting the report so the
        // guard survives navigation and is shared with every other flow instance.
        demoState.recordConfirmedApprovalHash(
            requestId: request.id,
            hash: hash.isEmpty ? Self.confirmedNoHashSentinel : hash
        )

        if hash.isEmpty {
            let message = "Approval confirmed on-chain but no transaction hash was returned; " +
                "the agent could not be notified automatically."
            activityLog.error(message)
            return ApprovalResult(success: false, error: message, confirmedOnChain: true)
        }

        // Step 5: report the confirmed hash back so the agent learns the outcome.
        return try await reportConfirmedApproval(id: request.id, hash: hash)
    }

    /// Returns why the connected passkey alone cannot authorize a call to
    /// `target`, or `nil` when it can. A failed load was logged by the load.
    ///
    /// The inbox submits with the connected passkey only. When the rule that
    /// authorizes the call has no policies, every one of its signers must
    /// sign, so a rule with further signers would be rejected on-chain.
    private func connectedPasskeyOnlyError(target: String) async -> String? {
        switch await loadSigners(target) {
        case .failed(let message):
            return "\(message) Tap Approve to try again."
        case .loaded(let load):
            guard let requirement = load.requirement else { return nil }
            let others = requirement.signers.filter { info in
                guard let connected = demoState.credentialId else { return true }
                return !SmartAccountBuilders.signerMatchesCredentialId(signer: info.signer, credentialId: connected)
            }
            guard !others.isEmpty else { return nil }
            let message = "Rule \"\(requirement.ruleName)\" has no policies, so this call also needs a signature " +
                "from \(others.map(\.messageLabel).joined(separator: ", ")). " +
                "This demo approves inbox requests with the connected passkey only."
            activityLog.error(message)
            return message
        }
    }

    /// Re-reports a previously confirmed on-chain approval WITHOUT re-submitting.
    ///
    /// Used by the inbox's "Retry report" affordance after ``approveRequest(_:)``
    /// confirmed the transaction on-chain but the report-back POST failed. Looks
    /// up the recorded hash and POSTs only `/requests/{id}/approve`. Never calls
    /// `contractCall`. A `409` (already resolved) is treated as success.
    ///
    /// - Throws: `CancellationError` when the task is cancelled; the recorded
    ///   hash stays.
    public func retryReport(_ request: CoordinationRequest) async throws -> ApprovalResult {
        guard let recordedHash = demoState.confirmedApprovalHash(requestId: request.id),
              recordedHash != Self.confirmedNoHashSentinel else {
            let message = "No confirmed transaction hash is available to report for this escalation."
            activityLog.error(message)
            return ApprovalResult(success: false, error: message)
        }
        return try await reportConfirmedApproval(id: request.id, hash: recordedHash)
    }

    /// Reports a confirmed on-chain `hash` back to the coordination server for
    /// `id` and clears the dedup entry on success.
    ///
    /// The single report-back path shared by the first attempt (after
    /// ``approveRequest(_:)`` confirms) and the ``retryReport(_:)`` affordance, so
    /// the two behave identically and never re-submit on-chain. Never calls
    /// `contractCall`. Outcomes:
    /// - `2xx`: success; the dedup entry is cleared.
    /// - `409` (already resolved server-side): treated as success; the report is
    ///   effectively complete and the dedup entry is cleared.
    /// - any other failure: returns ``ApprovalResult/confirmedOnChain`` true (the
    ///   transaction is on-chain) so the inbox offers a retry rather than a second
    ///   submit; the dedup entry is retained.
    /// - task cancellation: `CancellationError` propagates; the dedup entry is retained.
    private func reportConfirmedApproval(id: String, hash: String) async throws -> ApprovalResult {
        do {
            _ = try await coordination.approve(id, resultHash: hash)
        } catch let error as CancellationError {
            throw error
        } catch let error as CoordinationError where error.statusCode == 409 {
            // Already resolved server-side: the report is effectively complete.
            demoState.clearConfirmedApprovalHash(requestId: id)
            activityLog.info("Escalation already resolved on the coordination server. Hash: \(hash)")
            return ApprovalResult(success: true, hash: hash)
        } catch let error as CoordinationError {
            let message = "Reporting the approval failed: \(error.message) " +
                "(transaction confirmed on-chain: \(hash))"
            activityLog.error(message)
            return ApprovalResult(success: false, hash: hash, error: message, confirmedOnChain: true)
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Reporting the approval failed: \(message)")
            return ApprovalResult(
                success: false,
                hash: hash,
                error: "\(message) (transaction confirmed on-chain: \(hash))",
                confirmedOnChain: true
            )
        }

        demoState.clearConfirmedApprovalHash(requestId: id)
        activityLog.success("Agent call approved. Hash: \(hash)")
        return ApprovalResult(success: true, hash: hash)
    }

    /// Whether `id` has a confirmed on-chain transaction whose report-back is
    /// still outstanding. The no-hash sentinel does not count: there is nothing
    /// to report.
    public func isAwaitingReport(_ id: String) -> Bool {
        guard let hash = demoState.confirmedApprovalHash(requestId: id) else { return false }
        return hash != Self.confirmedNoHashSentinel
    }

    // -------------------------------------------------------------------------
    // MARK: - Reject
    // -------------------------------------------------------------------------

    /// Declines `request`, recording an optional `note`.
    ///
    /// An empty or whitespace-only note is sent as no note. Returns a
    /// ``RejectionResult``; on failure ``RejectionResult/error`` is sanitised.
    ///
    /// - Throws: `CancellationError` when the task is cancelled.
    public func rejectRequest(_ request: CoordinationRequest, note: String?) async throws -> RejectionResult {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNote = (trimmed?.isEmpty ?? true) ? nil : trimmed
        do {
            _ = try await coordination.reject(request.id, note: effectiveNote)
            activityLog.info(
                "Rejected agent call \(request.targetFn) on \(truncateAddress(request.target))"
            )
            return RejectionResult(success: true)
        } catch let error as CancellationError {
            throw error
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Rejection failed: \(message)")
            return RejectionResult(success: false, error: message)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Private: argument description
    // -------------------------------------------------------------------------

    private func summariseArgs(_ args: [SCValXDR], encoded: [String]) -> [DecodedArgument] {
        args.enumerated().map { index, val in
            let fallback = index < encoded.count ? encoded[index] : ""
            return DecodedArgument(
                label: "Arg \(index) (\(scValTypeName(val)))",
                value: describeScVal(val, fallbackBase64: fallback)
            )
        }
    }

    private func describeScVal(_ val: SCValXDR, fallbackBase64: String) -> String {
        if let decoded = ScValDecoding.decodeAddress(val) { return decoded }
        if let amount = ScValDecoding.decodeInt128(val) { return String(amount) }
        if let bool = val.bool { return String(bool) }
        if let symbol = val.symbol { return symbol }
        if let string = val.string { return string }
        // Exotic types: show the verbatim base64 that re-submits rather than
        // hide it, so the value remains verifiable.
        return fallbackBase64
    }

    private func scValTypeName(_ val: SCValXDR) -> String {
        switch val {
        case .address: return "address"
        case .i128: return "i128"
        case .u128: return "u128"
        case .i256: return "i256"
        case .u256: return "u256"
        case .u32: return "u32"
        case .i32: return "i32"
        case .u64: return "u64"
        case .i64: return "i64"
        case .bool: return "bool"
        case .symbol: return "symbol"
        case .string: return "string"
        case .bytes: return "bytes"
        case .vec: return "vec"
        case .map: return "map"
        default: return "value"
        }
    }
}

// ============================================================================
// MARK: - Checks before an approval submits
// ============================================================================

private extension ApprovalInboxFlow {

    /// The submission path and decoded arguments of an approval, or why it is
    /// refused before any network call.
    enum PreparedCall {
        case ready(any ContractCallOperationsType, [SCValXDR])
        case refused(String)
    }

    /// Checks, without a network call, that a wallet is connected with a passkey,
    /// that `request` targets it (before any passkey ceremony), and that its
    /// stored arguments decode.
    func preparedCall(_ request: CoordinationRequest) -> PreparedCall {
        guard let contractCall = contractCallProvider(), let connectedAccount = demoState.contractId else {
            return .refused(Self.noWalletError)
        }
        guard demoState.credentialId != nil else {
            return .refused(Self.needsPasskeyError)
        }
        guard connectedAccount == request.smartAccount else {
            activityLog.error(Self.accountMismatchError)
            return .refused(Self.accountMismatchError)
        }
        do {
            return .ready(contractCall, try ScValDecoding.decodeArgs(request.args))
        } catch {
            let message = "Cannot decode the stored call arguments. Do not approve."
            activityLog.error(message)
            return .refused(message)
        }
    }

    /// Returns why `request` must not be submitted now, or `nil`: the connected
    /// passkey alone cannot authorize it, or a fresh read shows it is no longer
    /// pending (a stale inbox or a resolution on another device). Each reason is
    /// logged.
    ///
    /// - Throws: `CancellationError` when the task is cancelled.
    func submissionRefusal(_ request: CoordinationRequest) async throws -> String? {
        if let signerError = await connectedPasskeyOnlyError(target: request.target) {
            return signerError
        }
        do {
            let latest = try await coordination.getRequest(request.id)
            guard latest.status == CoordinationRequest.statusPending else {
                let message = "This escalation is no longer pending (status: \(latest.status)); " +
                    "it was resolved elsewhere. Refresh the inbox."
                activityLog.info(message)
                return message
            }
            return nil
        } catch let error as CancellationError {
            throw error
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Could not re-check the escalation before submitting: \(message)")
            return message
        }
    }
}
