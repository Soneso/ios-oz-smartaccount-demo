// PasskeyConfirmation.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - PasskeyCredentialsType
// ============================================================================

/// The kit's passkey records, deployer and confirmation call that
/// ``PasskeyConfirmation`` uses. Tests inject a fake.
public protocol PasskeyCredentialsType: Sendable {

    /// The WebAuthn verifier contract a passkey signer names.
    var webAuthnVerifierAddress: String { get }

    /// The network passphrase the wallets are derived for.
    var networkPassphrase: String { get }

    /// The record this device holds for the passkey, or `nil` for none.
    func getCredential(credentialId: String) async throws -> OZStoredCredential?

    /// The account ID of the deployer that derives the wallet of a creating passkey.
    func deployerAccountId() async throws -> String

    /// Approves on this device a passkey that is a signer of the connected wallet.
    func confirmPasskeySigner(credentialId: String) async throws -> OZStoredCredential

    /// Deletes the passkey's record when the passkey no longer controls its wallet.
    func deleteCredential(credentialId: String) async throws
}

// ============================================================================
// MARK: - PasskeyCredentialsAdapter
// ============================================================================

/// Production adapter that forwards ``PasskeyCredentialsType`` calls to an
/// ``OZSmartAccountKit``.
public struct PasskeyCredentialsAdapter: PasskeyCredentialsType {

    private let kit: OZSmartAccountKit

    public init(kit: OZSmartAccountKit) {
        self.kit = kit
    }

    public var webAuthnVerifierAddress: String { kit.config.webauthnVerifierAddress }

    public var networkPassphrase: String { kit.config.networkPassphrase }

    public func getCredential(credentialId: String) async throws -> OZStoredCredential? {
        try await kit.credentialManager.getCredential(credentialId: credentialId)
    }

    public func deployerAccountId() async throws -> String {
        try await kit.getDeployer().accountId
    }

    public func confirmPasskeySigner(credentialId: String) async throws -> OZStoredCredential {
        try await kit.signerManager.confirmPasskeySigner(credentialId: credentialId)
    }

    public func deleteCredential(credentialId: String) async throws {
        try await kit.credentialManager.deleteCredential(credentialId: credentialId)
    }
}

// ============================================================================
// MARK: - Offer and outcome types
// ============================================================================

/// A passkey a result card offers to let connect on this device.
public struct PasskeyConfirmationOffer: Sendable, Equatable, Identifiable {

    /// The passkey's credential ID (base64url).
    public let credentialId: String

    /// After a removal: the lowest unexpired rule that still holds the passkey;
    /// `nil` for a passkey the form registered.
    public let remainingRuleId: UInt32?

    public var id: String { credentialId }

    public init(credentialId: String, remainingRuleId: UInt32? = nil) {
        self.credentialId = credentialId
        self.remainingRuleId = remainingRuleId
    }
}

/// The outcome of a passkey confirmation.
public enum PasskeyConfirmationOutcome: Sendable, Equatable {

    /// This device approves the passkey; carries the rule its record stores.
    case confirmed(contextRuleId: UInt32?)

    /// The user cancelled the passkey prompt.
    case cancelled

    /// The confirmation failed; carries the displayable message.
    case failed(String)
}

// ============================================================================
// MARK: - PasskeyConfirmation
// ============================================================================

/// Lets a passkey signer of the connected wallet connect on this device.
///
/// A passkey connects only when it created the wallet or when this device
/// holds a record that approves it for the wallet. Passkeys the demo adds to a
/// rule get no record, so the Account Signers screen and the rule builder's
/// result cards offer ``confirm(credentialId:)``, which calls the SDK's
/// `confirmPasskeySigner` on the user's tap. After a removal the demo deletes
/// the record of a passkey that no longer controls the wallet.
@MainActor
public final class PasskeyConfirmation {

    private let demoState: DemoState
    private let activityLog: ActivityLogState
    private let credentials: any PasskeyCredentialsType

    public init(
        demoState: DemoState,
        activityLog: ActivityLogState,
        credentials: any PasskeyCredentialsType
    ) {
        self.demoState = demoState
        self.activityLog = activityLog
        self.credentials = credentials
    }

    // -------------------------------------------------------------------------
    // MARK: - Offer condition
    // -------------------------------------------------------------------------

    /// The credential ID of `signer` when this device can be asked to let it
    /// connect: a passkey is connected, `signer` is a passkey of the configured
    /// WebAuthn verifier, it is not the connected passkey, it did not create the
    /// connected wallet, and this device holds no record approving it for the
    /// wallet. `nil` otherwise.
    ///
    /// A failed lookup is logged as info and yields `nil`.
    ///
    /// - Throws: `CancellationError` when the task is cancelled.
    public func confirmableCredentialId(for signer: any OZSmartAccountSigner) async throws -> String? {
        guard let contractId = demoState.contractId,
              let connectedCredentialId = demoState.credentialId,
              let passkey = signer as? OZExternalSigner,
              passkey.verifierAddress == credentials.webAuthnVerifierAddress,
              let credentialIdBytes = OZSmartAccountBuilders.getCredentialIdFromSigner(signer: passkey),
              let credentialId = OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer: passkey),
              credentialId != connectedCredentialId else {
            return nil
        }
        do {
            let created = try SmartAccountUtils.deriveContractAddress(
                credentialId: credentialIdBytes,
                deployerPublicKey: try await credentials.deployerAccountId(),
                networkPassphrase: credentials.networkPassphrase
            ) == contractId
            if created { return nil }
            let record = try await credentials.getCredential(credentialId: credentialId)
            return Self.approves(record, contractId: contractId) ? nil : credentialId
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            activityLog.info(
                "Could not check whether passkey \(ActivityLogState.redactCredentialId(credentialId)) " +
                "can connect on this device: \(ActivityLogState.redact(actionableMessage(for: error)))"
            )
            return nil
        }
    }

    /// Whether `record` holds this device's approval of wallet `contractId`.
    private static func approves(_ record: OZStoredCredential?, contractId: String) -> Bool {
        guard let record else { return false }
        return record.deploymentStatus == .deployed && record.birthWasmHash != nil && record.contractId == contractId
    }

    // -------------------------------------------------------------------------
    // MARK: - Confirmation
    // -------------------------------------------------------------------------

    /// Calls the SDK's `confirmPasskeySigner` for the passkey, which prompts that
    /// passkey once and sends no transaction, and logs the outcome.
    public func confirm(credentialId: String) async -> PasskeyConfirmationOutcome {
        let display = ActivityLogState.redactCredentialId(credentialId)
        activityLog.info("Confirming passkey \(display) on this device...")
        do {
            let record = try await credentials.confirmPasskeySigner(credentialId: credentialId)
            let rule = record.contextRuleId.map { " (rule #\($0))" } ?? ""
            activityLog.success("Passkey \(display) can now connect on this device\(rule).")
            return .confirmed(contextRuleId: record.contextRuleId)
        } catch {
            if error is CancellationError || isUserCancellation(error) {
                activityLog.info("Passkey confirmation cancelled")
                return .cancelled
            }
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Failed to confirm passkey \(display): \(message)")
            return .failed(message)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Removal cleanup
    // -------------------------------------------------------------------------

    /// Deletes the record of each removed passkey whose record names the
    /// connected wallet; the SDK deletes only when the passkey no longer
    /// controls it. A deletion or lookup that throws keeps the record and logs
    /// the SDK's message as info. While a deletion runs, its credential is
    /// marked in ``DemoState/credentialCleanups`` so that the activity log
    /// records the sync failure the deletion emits as info.
    ///
    /// - Parameters:
    ///   - removed: The removed signers; signers that are not passkeys of the
    ///     configured WebAuthn verifier are skipped.
    ///   - onDeleted: Called with each passkey right after its record was
    ///     deleted, so a caller keeps the deletions that precede a cancellation.
    /// - Returns: The passkeys whose record was deleted, in input order.
    /// - Throws: `CancellationError` when the task is cancelled.
    @discardableResult
    public func deleteRecords(
        of removed: [any OZSmartAccountSigner],
        onDeleted: (OZExternalSigner) -> Void = { _ in }
    ) async throws -> [OZExternalSigner] {
        guard let contractId = demoState.contractId else { return [] }
        var deleted: [OZExternalSigner] = []
        for signer in removed {
            guard let passkey = signer as? OZExternalSigner,
                  passkey.verifierAddress == credentials.webAuthnVerifierAddress,
                  let credentialId = OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer: passkey) else {
                continue
            }
            do {
                guard try await credentials.getCredential(credentialId: credentialId)?.contractId == contractId else {
                    continue
                }
                demoState.credentialCleanups.begin(credentialId)
                defer { demoState.credentialCleanups.end(credentialId) }
                try await credentials.deleteCredential(credentialId: credentialId)
                activityLog.info(
                    "Deleted the record of passkey \(ActivityLogState.redactCredentialId(credentialId)) on this device."
                )
                deleted.append(passkey)
                onDeleted(passkey)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                activityLog.info(ActivityLogState.redact(Self.sdkMessage(of: error)))
            }
        }
        return deleted
    }

    /// The SDK's own message of `error`, without the demo's advice.
    nonisolated static func sdkMessage(of error: Error) -> String {
        (error as? SmartAccountException)?.message ?? error.localizedDescription
    }
}

// ============================================================================
// MARK: - CredentialCleanupRegistry
// ============================================================================

/// The credentials whose record deletion after a removal is running.
///
/// The kit's event listener runs on the thread that emits, before the
/// deletion returns, so the registry is read under a lock rather than on the
/// main actor.
public final class CredentialCleanupRegistry: @unchecked Sendable {

    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    public init() {}

    /// Marks `credentialId` as being cleaned up until the matching ``end(_:)``.
    public func begin(_ credentialId: String) {
        update(credentialId, by: 1)
    }

    /// Ends one ``begin(_:)`` of `credentialId`.
    public func end(_ credentialId: String) {
        update(credentialId, by: -1)
    }

    /// Whether `event` reports a sync failure of a credential being cleaned up.
    public func isCleanupSyncFailure(_ event: OZSmartAccountEvent) -> Bool {
        guard case .credentialSyncFailed(let credentialId, _) = event else { return false }
        lock.lock()
        defer { lock.unlock() }
        return counts[credentialId, default: 0] > 0
    }

    private func update(_ credentialId: String, by delta: Int) {
        lock.lock()
        defer { lock.unlock() }
        let count = counts[credentialId, default: 0] + delta
        counts[credentialId] = count > 0 ? count : nil
    }
}
