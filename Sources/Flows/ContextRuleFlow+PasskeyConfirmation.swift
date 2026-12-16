// ContextRuleFlow+PasskeyConfirmation.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - ContextRuleFlow: passkey confirmation offers
// ============================================================================

extension ContextRuleFlow {

    /// The offers of a result card for the passkeys the form registered: one
    /// per passkey that meets ``PasskeyConfirmation/confirmableCredentialId(for:)``.
    ///
    /// - Throws: `CancellationError` when the task is cancelled.
    public func registrationOffers(for passkeys: [OZExternalSigner]) async throws -> [PasskeyConfirmationOffer] {
        guard let passkeyConfirmation else { return [] }
        var offers: [PasskeyConfirmationOffer] = []
        for passkey in passkeys {
            if let credentialId = try await passkeyConfirmation.confirmableCredentialId(for: passkey) {
                offers.append(PasskeyConfirmationOffer(credentialId: credentialId))
            }
        }
        return offers
    }

    /// Lets the passkey connect on this device; see
    /// ``PasskeyConfirmation/confirm(credentialId:)``.
    public func confirmPasskey(credentialId: String) async -> PasskeyConfirmationOutcome {
        guard let passkeyConfirmation else { return .failed("No wallet connected.") }
        return await passkeyConfirmation.confirm(credentialId: credentialId)
    }

    /// Deletes the records of the removed passkeys, then runs
    /// ``collectOffers(editedRuleId:into:)`` for the deleted ones. Each
    /// deleted passkey waits in `changes.pendingOfferChecks` until its offer
    /// check ends.
    ///
    /// - Parameters:
    ///   - removed: The signers whose removal succeeded.
    ///   - editedRuleId: The rule they were removed from.
    ///   - changes: Receives the pending checks and the offers as they are found.
    /// - Throws: `CancellationError` when the task is cancelled; the offers
    ///   found and the checks still pending stay in `changes`.
    internal func collectRemovalOffers(
        afterRemoving removed: [any OZSmartAccountSigner],
        editedRuleId: UInt32,
        into changes: EditPasskeyChanges
    ) async throws {
        guard let passkeyConfirmation else { return }
        try await passkeyConfirmation.deleteRecords(of: removed) { changes.pendingOfferChecks.append($0) }
        try await collectOffers(editedRuleId: editedRuleId, into: changes)
    }

    /// The removal offers for passkeys whose record was deleted, for the
    /// checks a cancellation left pending (``ContextRuleEditFollowUpsCancelled/pendingOfferChecks``).
    /// A passkey is offered under the same conditions as after the edit.
    ///
    /// - Throws: `CancellationError` when the task is cancelled.
    public func removalOffers(
        forDeleted deleted: [OZExternalSigner],
        editedRuleId: UInt32
    ) async throws -> [PasskeyConfirmationOffer] {
        let changes = EditPasskeyChanges()
        changes.pendingOfferChecks = deleted
        try await collectOffers(editedRuleId: editedRuleId, into: changes)
        return changes.offers
    }

    /// Runs the offer check of each passkey in `changes.pendingOfferChecks`:
    /// one that still meets ``PasskeyConfirmation/confirmableCredentialId(for:)``
    /// and that another unexpired rule holds exactly once is appended to
    /// `changes.offers`, naming the lowest such rule. The rules are read again
    /// for this; when the read fails, or no other rule holds a passkey, the
    /// offer is skipped with one info line. A passkey leaves the pending checks
    /// once its check ends.
    ///
    /// - Throws: `CancellationError` when the task is cancelled.
    private func collectOffers(editedRuleId: UInt32, into changes: EditPasskeyChanges) async throws {
        guard let passkeyConfirmation, !changes.pendingOfferChecks.isEmpty else { return }
        guard let reload = try await rulesForOffers() else {
            changes.pendingOfferChecks = []
            return
        }
        while let passkey = changes.pendingOfferChecks.first {
            let holdingRuleId = Self.lowestRuleHoldingOnce(
                passkey, in: reload.rules, excluding: editedRuleId, latestLedger: reload.latestLedger
            )
            if let holdingRuleId {
                if let credentialId = try await passkeyConfirmation.confirmableCredentialId(for: passkey) {
                    changes.offers.append(
                        PasskeyConfirmationOffer(credentialId: credentialId, remainingRuleId: holdingRuleId)
                    )
                }
            } else {
                let credentialId = OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer: passkey) ?? ""
                activityLog.info(
                    "Passkey \(ActivityLogState.redactCredentialId(credentialId)) is no longer a signer " +
                    "of an unexpired rule."
                )
            }
            changes.pendingOfferChecks.removeFirst()
        }
    }

    /// The context rules and the latest ledger, read again for the removal
    /// offers; `nil` after logging one info line when the read fails.
    private func rulesForOffers() async throws -> (rules: [OZParsedContextRule], latestLedger: UInt32)? {
        let skipped = "Could not read the context rules to offer the removed passkeys"
        guard let manager = contextRuleManager, let ledgerSource else {
            activityLog.info("\(skipped).")
            return nil
        }
        do {
            return (try await manager.listContextRules(), try await ledgerSource.latestLedgerSequence())
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            activityLog.info("\(skipped): \(ActivityLogState.redact(actionableMessage(for: error)))")
            return nil
        }
    }

    /// The lowest rule other than `excludedRuleId` that is unexpired at
    /// `latestLedger` and holds `passkey` exactly once. A rule expires when its
    /// `validUntil` lies before the latest ledger.
    private static func lowestRuleHoldingOnce(
        _ passkey: OZExternalSigner,
        in rules: [OZParsedContextRule],
        excluding excludedRuleId: UInt32,
        latestLedger: UInt32
    ) -> UInt32? {
        rules
            .filter { rule in
                rule.id != excludedRuleId &&
                    (rule.validUntil.map { $0 >= latestLedger } ?? true) &&
                    rule.signers.filter { $0.uniqueKey == passkey.uniqueKey }.count == 1
            }
            .map(\.id)
            .min()
    }
}
