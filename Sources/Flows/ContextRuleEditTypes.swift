// ContextRuleEditTypes.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - PolicyWeightedEntry
// ============================================================================

/// A signer-weight pair staged in the weighted-threshold form.
///
/// Carries the original signer object and its assigned vote weight in a
/// named struct so the value satisfies `Sendable` without wrapping an
/// existential in an anonymous tuple.
public struct PolicyWeightedEntry: Sendable {

    /// The signer contributing `weight` votes when it authorizes.
    public let signer: any OZSmartAccountSigner

    /// Vote weight contributed by the signer. Must be greater than zero.
    public let weight: UInt32

    public init(signer: any OZSmartAccountSigner, weight: UInt32) {
        self.signer = signer
        self.weight = weight
    }
}

// ============================================================================
// MARK: - PolicyInstallSpec
// ============================================================================

/// Primitive description of a policy staged in the add-policy form.
///
/// Carries enough information for the flow layer to call the appropriate
/// `OZPolicyManager` convenience method without any SDK-encoded blob crossing
/// the UI/flow boundary. The flow layer converts this to the matching
/// `OZPolicyInstallParams` variant and submits.
public enum PolicyInstallSpec: Sendable {

    /// Simple threshold policy: requires `threshold` of the context rule's
    /// signers to authorize. All signers carry equal weight.
    case simpleThreshold(threshold: UInt32)

    /// Weighted threshold policy: authorization succeeds when the summed
    /// weights of authorizing signers meet or exceed `threshold`.
    case weightedThreshold(entries: [PolicyWeightedEntry], threshold: UInt32)

    /// Spending limit policy: caps cumulative spend within a rolling window.
    ///
    /// `amount` is the decimal display string the user entered (e.g. `"100.5"`).
    /// `decimals` is the token's scale, resolved by the component before staging.
    /// `periodLedgers` is the already-computed ledger count for the chosen period.
    case spendingLimit(amount: String, decimals: Int, periodLedgers: UInt32)
}

// ============================================================================
// MARK: - EditSignerEntry
// ============================================================================

/// A signer in the edit form, tracking its on-chain state.
///
/// Used by the builder screen in edit mode to distinguish signers that were
/// loaded from the existing on-chain rule from signers the user staged during
/// the current edit session. The on-chain identifier is required to remove an
/// existing signer; freshly staged entries have a `nil` identifier and become
/// `add_signer` invocations on submit.
public struct EditSignerEntry: Sendable {

    /// The signer object (delegated or external).
    public let signer: any OZSmartAccountSigner

    /// The on-chain signer identifier assigned by the contract, or `nil` for
    /// newly added entries that are not yet on-chain.
    public let onChainId: UInt32?

    /// `true` when this entry was loaded from the existing on-chain rule.
    public let isOriginal: Bool

    /// `true` for a passkey the form registered in this edit session; once its
    /// addition succeeds the result offers to let it connect on this device.
    public let isRegistered: Bool

    public init(
        signer: any OZSmartAccountSigner,
        onChainId: UInt32?,
        isOriginal: Bool,
        isRegistered: Bool = false
    ) {
        self.signer = signer
        self.onChainId = onChainId
        self.isOriginal = isOriginal
        self.isRegistered = isRegistered
    }
}

// ============================================================================
// MARK: - PolicyParams
// ============================================================================

/// On-chain parameters read from a policy contract's storage entry.
///
/// Populated by ``ContextRuleFlow/readPolicyParams(info:ruleId:)``
/// for each known policy attached to the rule being edited. Empty / unparsed
/// shapes are dropped on read (the flow logs a single info entry and returns
/// `nil`), so a non-`nil` value indicates the corresponding `type` field
/// matched a known policy variant.
public struct PolicyParams: Sendable, Equatable {

    /// Policy type identifier (`"threshold"`, `"spending_limit"`,
    /// `"weighted_threshold"`).
    public let type: String

    /// Threshold value for `"threshold"` and `"weighted_threshold"` policies.
    public let threshold: UInt32?

    /// XLM amount string (e.g. `"1000"`) for `"spending_limit"` policies.
    public let spendingLimit: String?

    /// Period in days for `"spending_limit"` policies; minimum 1.
    public let periodDays: Int?

    /// Per-signer weight map for `"weighted_threshold"` policies, keyed by the
    /// signer's identity string (`OZSmartAccountBuilders.getSignerKey(...)`).
    public let signerWeights: [String: UInt32]?

    public init(
        type: String,
        threshold: UInt32?,
        spendingLimit: String?,
        periodDays: Int?,
        signerWeights: [String: UInt32]?
    ) {
        self.type = type
        self.threshold = threshold
        self.spendingLimit = spendingLimit
        self.periodDays = periodDays
        self.signerWeights = signerWeights
    }
}

// ============================================================================
// MARK: - EditPolicyEntry
// ============================================================================

/// A policy in the edit form, tracking on-chain state and inline edits.
///
/// Entries with `isOriginal == true` were loaded from the existing rule and
/// render an inline parameter-edit form pre-populated from `originalParams`.
/// The `modified` flag flips to `true` when the user changes any value and
/// triggers a per-policy update on submit (1 op for threshold-only changes
/// via `set_threshold`, 2 ops for other types via remove + re-add).
public struct EditPolicyEntry: Sendable {

    /// Policy descriptor from `recognizedPolicies`, or `nil` for an unknown
    /// policy contract.
    public let info: PolicyInfo?

    /// Human-readable label shown in the list (e.g. `"Threshold: 2-of-N"`).
    public let label: String

    /// Policy contract address (`C…`).
    public let address: String

    /// Typed primitive install parameters, or `nil` for an existing original
    /// policy whose params have not been edited (in which case the existing
    /// on-chain params remain installed).
    public let installSpec: PolicyInstallSpec?

    /// On-chain policy identifier assigned by the contract, or `nil` for newly
    /// staged entries.
    public let onChainId: UInt32?

    /// `true` when this entry was loaded from the existing on-chain rule.
    public let isOriginal: Bool

    /// `true` when the user changed any parameter on an original policy.
    public let modified: Bool

    /// On-chain parameters loaded at edit start, used by the inline edit form
    /// and the `modified` comparison.
    public let originalParams: PolicyParams?

    public init(
        info: PolicyInfo?,
        label: String,
        address: String,
        installSpec: PolicyInstallSpec?,
        onChainId: UInt32?,
        isOriginal: Bool,
        modified: Bool = false,
        originalParams: PolicyParams? = nil
    ) {
        self.info = info
        self.label = label
        self.address = address
        self.installSpec = installSpec
        self.onChainId = onChainId
        self.isOriginal = isOriginal
        self.modified = modified
        self.originalParams = originalParams
    }

    /// Returns a copy of this entry with selected fields replaced.
    public func with(
        label: String? = nil,
        installSpec: PolicyInstallSpec?? = nil,
        modified: Bool? = nil
    ) -> Self {
        let nextSpec: PolicyInstallSpec?
        if let unwrapped = installSpec {
            nextSpec = unwrapped
        } else {
            nextSpec = self.installSpec
        }
        return Self(
            info: info,
            label: label ?? self.label,
            address: address,
            installSpec: nextSpec,
            onChainId: onChainId,
            isOriginal: isOriginal,
            modified: modified ?? self.modified,
            originalParams: originalParams
        )
    }
}

// ============================================================================
// MARK: - ContextRuleEditDiff
// ============================================================================

/// Describes the difference between an original on-chain rule and the current
/// edit-form state. Computed by the builder before submission and consumed by
/// ``ContextRuleFlow/submitContextRuleEdits(diff:selectedSigners:onProgress:)``
/// to drive the per-operation execution sequence.
///
/// `totalOperations` counts the number of on-chain transactions that will be
/// executed. Threshold-only policy modifications use `set_threshold` and count
/// as 1 op; all other modifications remove + re-add and count as 2 ops.
public struct ContextRuleEditDiff: Sendable {

    /// On-chain rule identifier being edited.
    public let ruleId: UInt32

    /// `true` if the rule name was modified.
    public let nameChanged: Bool

    /// New name value, or `nil` when unchanged.
    public let newName: String?

    /// Signers newly added during the edit session.
    public let newSigners: [EditSignerEntry]

    /// Original signers removed by the user during the edit session.
    public let removedSigners: [EditSignerEntry]

    /// Policies newly added during the edit session.
    public let newPolicies: [EditPolicyEntry]

    /// Original policies removed by the user during the edit session.
    public let removedPolicies: [EditPolicyEntry]

    /// Original policies whose parameters were edited inline.
    public let modifiedPolicies: [EditPolicyEntry]

    /// `true` if the expiry was changed (set, cleared, or replaced).
    public let expiryChanged: Bool

    /// New expiry value. While the diff is staged this carries the ledger
    /// offset chosen in the dropdown; the flow resolves it to an absolute
    /// ledger before submission via
    /// ``ContextRuleFlow/resolveEditDiffExpiry(_:)``. `nil` means "remove
    /// expiry".
    public let newExpiry: UInt32?

    public init(
        ruleId: UInt32,
        nameChanged: Bool,
        newName: String?,
        newSigners: [EditSignerEntry],
        removedSigners: [EditSignerEntry],
        newPolicies: [EditPolicyEntry],
        removedPolicies: [EditPolicyEntry],
        modifiedPolicies: [EditPolicyEntry],
        expiryChanged: Bool,
        newExpiry: UInt32?
    ) {
        self.ruleId = ruleId
        self.nameChanged = nameChanged
        self.newName = newName
        self.newSigners = newSigners
        self.removedSigners = removedSigners
        self.newPolicies = newPolicies
        self.removedPolicies = removedPolicies
        self.modifiedPolicies = modifiedPolicies
        self.expiryChanged = expiryChanged
        self.newExpiry = newExpiry
    }

    /// `true` when no field has changed and no operation needs to be submitted.
    public var isEmpty: Bool {
        !nameChanged &&
        newSigners.isEmpty &&
        removedSigners.isEmpty &&
        newPolicies.isEmpty &&
        removedPolicies.isEmpty &&
        modifiedPolicies.isEmpty &&
        !expiryChanged
    }

    /// Total number of on-chain operations that will be executed.
    public var totalOperations: Int {
        var count = 0
        if nameChanged { count += 1 }
        count += newSigners.count
        count += removedSigners.count
        count += removedPolicies.count
        count += newPolicies.count
        for policy in modifiedPolicies {
            count += policy.info?.type == "threshold" ? 1 : 2
        }
        if expiryChanged { count += 1 }
        return count
    }

    /// Returns a copy of the diff with the supplied expiry value.
    public func withExpiry(_ value: UInt32?) -> Self {
        Self(
            ruleId: ruleId,
            nameChanged: nameChanged,
            newName: newName,
            newSigners: newSigners,
            removedSigners: removedSigners,
            newPolicies: newPolicies,
            removedPolicies: removedPolicies,
            modifiedPolicies: modifiedPolicies,
            expiryChanged: expiryChanged,
            newExpiry: value
        )
    }
}

// ============================================================================
// MARK: - ContextRuleEditResult
// ============================================================================

/// Result returned by
/// ``ContextRuleFlow/submitContextRuleEdits(diff:selectedSigners:onProgress:)``
/// covering full success, partial success (auth-context guard skipped later
/// steps), and failure.
public struct ContextRuleEditResult: Sendable {

    /// `true` when execution completed without a failing step (full or partial
    /// success). The `partialDueToAuthGuard` flag distinguishes the two.
    public let success: Bool

    /// Number of on-chain operations that succeeded before the run ended.
    public let completedOperations: Int

    /// Total operations the diff planned (`ContextRuleEditDiff.totalOperations`).
    public let totalOperations: Int

    /// `true` when later steps were skipped because adding signers altered the
    /// rule's authorization context.
    public let partialDueToAuthGuard: Bool

    /// Auth-guard explanatory text when `partialDueToAuthGuard` is `true`.
    public let authGuardMessage: String?

    /// Sanitised error message when `success` is `false`.
    public let error: String?

    /// Human-readable description of the step that failed, when applicable.
    public let failedStep: String?

    /// Per-operation transaction hashes in execution order.
    public let transactionHashes: [String]

    /// The passkeys the form registered whose addition succeeded.
    public let registeredPasskeys: [OZExternalSigner]

    /// Removed passkeys whose record this device deleted and that another
    /// unexpired rule still holds, offered to connect on this device again.
    public let removalOffers: [PasskeyConfirmationOffer]

    public init(
        success: Bool,
        completedOperations: Int,
        totalOperations: Int,
        partialDueToAuthGuard: Bool,
        authGuardMessage: String?,
        error: String?,
        failedStep: String?,
        transactionHashes: [String] = [],
        registeredPasskeys: [OZExternalSigner] = [],
        removalOffers: [PasskeyConfirmationOffer] = []
    ) {
        self.success = success
        self.completedOperations = completedOperations
        self.totalOperations = totalOperations
        self.partialDueToAuthGuard = partialDueToAuthGuard
        self.authGuardMessage = authGuardMessage
        self.error = error
        self.failedStep = failedStep
        self.transactionHashes = transactionHashes
        self.registeredPasskeys = registeredPasskeys
        self.removalOffers = removalOffers
    }

    /// Returns a copy of the result carrying the supplied passkey follow-ups.
    public func with(
        registeredPasskeys: [OZExternalSigner],
        removalOffers: [PasskeyConfirmationOffer]
    ) -> Self {
        Self(
            success: success,
            completedOperations: completedOperations,
            totalOperations: totalOperations,
            partialDueToAuthGuard: partialDueToAuthGuard,
            authGuardMessage: authGuardMessage,
            error: error,
            failedStep: failedStep,
            transactionHashes: transactionHashes,
            registeredPasskeys: registeredPasskeys,
            removalOffers: removalOffers
        )
    }
}

// ============================================================================
// MARK: - ContextRuleEditFollowUpsCancelled
// ============================================================================

/// Thrown by ``ContextRuleFlow/submitContextRuleEdits(diff:selectedSigners:reauthorization:onProgress:)``
/// when the task is cancelled during the passkey follow-ups that run after
/// the edit's transactions.
public struct ContextRuleEditFollowUpsCancelled: Error, Sendable {

    /// The result of the submitted transactions, with the registered passkeys
    /// and the removal offers gathered before the cancellation.
    public let result: ContextRuleEditResult

    /// Passkeys whose record was deleted and whose offer check had not ended;
    /// ``ContextRuleFlow/removalOffers(forDeleted:editedRuleId:)`` completes it.
    public let pendingOfferChecks: [OZExternalSigner]
}
