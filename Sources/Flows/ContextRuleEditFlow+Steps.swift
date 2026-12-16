// ContextRuleEditFlow+Steps.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - Step outcome types
// ============================================================================

/// Outcome of a single edit step. Tracked at flow scope so the orchestrator
/// can assemble multi-step pipelines (for example the modified-policy
/// remove + re-add pair) without bubbling the underlying `OZTransactionResult`.
internal enum EditStepOutcome {
    /// Step succeeded; carries the optional transaction hash.
    case ok(String?)
    /// Step failed; carries the underlying failure record.
    case failed(EditStepFailure)
}

/// Describes a failed edit step. Carries both the step label (for the result
/// card's `Failed at:` line) and the sanitised error message.
internal struct EditStepFailure {

    let step: String
    let error: String

    /// Builds a ``ContextRuleEditResult`` representing the failure with the
    /// supplied progress counters and hashes captured by prior steps.
    func toEditResult(
        completed: Int,
        total: Int,
        hashes: [String]
    ) -> ContextRuleEditResult {
        return ContextRuleEditResult(
            success: false,
            completedOperations: completed,
            totalOperations: total,
            partialDueToAuthGuard: false,
            authGuardMessage: nil,
            error: error,
            failedStep: step,
            transactionHashes: hashes
        )
    }
}

/// Outcome of the per-policy modify pipeline. Threshold-only modifications
/// run a single `set_threshold` step (1 op). All other modifications run a
/// remove + re-add pair (2 ops); a partial-failure carries the completed
/// count and any hashes captured before the failing sub-step.
internal enum ModifyPolicyOutcome {
    case ok(stepCount: Int, hashes: [String])
    case partialFailure(
        stepCount: Int,
        hashes: [String],
        result: EditStepFailure,
        failedStep: String
    )
}

// ============================================================================
// MARK: - ContextRuleFlow: per-step helpers
// ============================================================================

extension ContextRuleFlow {

    /// Dispatches an `add_signer` call to the appropriate type-specific SDK
    /// method based on the signer's shape. Throws when the signer carries a
    /// verifier address neither the WebAuthn nor the Ed25519 verifier matches.
    internal func dispatchAddSigner(
        manager: any ContextRuleManagerFullType,
        ruleId: UInt32,
        entry: EditSignerEntry,
        selectedSigners: [OZSelectedSigner]
    ) async throws -> OZTransactionResult {
        if let delegated = entry.signer as? OZDelegatedSigner {
            return try await manager.addDelegatedSignerToRule(
                ruleId: ruleId,
                address: delegated.address,
                selectedSigners: selectedSigners
            )
        }
        if let external = entry.signer as? OZExternalSigner {
            return try await dispatchExternalAddSigner(
                manager: manager,
                ruleId: ruleId,
                external: external,
                selectedSigners: selectedSigners
            )
        }
        throw ContextRuleFlowError.unsupportedSignerKind(
            description: String(describing: type(of: entry.signer))
        )
    }

    private func dispatchExternalAddSigner(
        manager: any ContextRuleManagerFullType,
        ruleId: UInt32,
        external: OZExternalSigner,
        selectedSigners: [OZSelectedSigner]
    ) async throws -> OZTransactionResult {
        if external.verifierAddress == webAuthnVerifierAddress {
            // keyData layout: 65-byte SEC1 public key + credential ID bytes.
            let pkSize = SmartAccountConstants.secp256r1PublicKeySize
            guard external.keyData.count > pkSize else {
                throw ContextRuleFlowError.editStepFailed(
                    step: "Adding passkey signer",
                    reason: "Passkey signer keyData too short to contain public key and credential ID"
                )
            }
            let publicKey = external.keyData.subdata(in: 0..<pkSize)
            let credentialId = external.keyData.subdata(in: pkSize..<external.keyData.count)
            return try await manager.addPasskeySignerToRule(
                ruleId: ruleId,
                publicKey: publicKey,
                credentialId: credentialId,
                selectedSigners: selectedSigners
            )
        }
        guard let ed25519Verifier = ed25519VerifierAddress,
              external.verifierAddress == ed25519Verifier else {
            throw ContextRuleFlowError.editStepFailed(
                step: "Adding external signer",
                reason: "Unknown verifier address: \(external.verifierAddress)"
            )
        }
        return try await manager.addEd25519SignerToRule(
            ruleId: ruleId,
            verifierAddress: ed25519Verifier,
            publicKey: external.keyData,
            selectedSigners: selectedSigners
        )
    }

    /// Runs a single edit step with the signers ``nextStepSigners()``
    /// returns. Cancellations are caught and converted to a failure outcome
    /// carrying the canonical "Passkey authentication cancelled" copy so the
    /// result card renders the same wording across the app.
    internal func runStep(
        step: String,
        _ body: ([OZSelectedSigner]) async throws -> OZTransactionResult
    ) async -> EditStepOutcome {
        do {
            let signers: [OZSelectedSigner]
            switch try await nextStepSigners() {
            case .sign(let renewed):
                signers = renewed
            case .stop(let reason):
                activityLog.error("\(step) not submitted: \(reason)")
                return .failed(EditStepFailure(step: step, error: reason))
            }
            if let abandoned = abandonedStep(step) { return abandoned }
            let result = try await withReadableRuleErrors { try await body(signers) }
            if result.success {
                editSigning?.submitted += 1
                return .ok(result.hash)
            }
            let message = ActivityLogState.redact(result.error ?? "Unknown error")
            activityLog.error("\(step) failed: \(message)")
            return .failed(EditStepFailure(step: step, error: message))
        } catch {
            switch passkeyFailure(error, provider: demoState.webAuthnProvider) {
            case .cancelled:
                activityLog.info("Passkey authentication cancelled")
                return .failed(
                    EditStepFailure(step: step, error: "Passkey authentication cancelled")
                )
            case .named(let named):
                activityLog.error("\(step) failed: \(named)")
                return .failed(EditStepFailure(step: step, error: named))
            case nil:
                break
            }
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("\(step) failed: \(message)")
            return .failed(EditStepFailure(step: step, error: message))
        }
    }

    /// The failure of `step` when the edit was abandoned before it, logged as
    /// info; `nil` while the edit goes on.
    private func abandonedStep(_ step: String) -> EditStepOutcome? {
        guard editIsAbandoned else { return nil }
        activityLog.info("\(step) not submitted: the edit was cancelled.")
        return .failed(EditStepFailure(
            step: step, error: "The edit was cancelled; the remaining changes were not submitted."
        ))
    }

    /// Whether the edit in progress was cancelled or its screen no longer owns it.
    private var editIsAbandoned: Bool {
        Task.isCancelled || !(editSigning?.isCurrent() ?? true)
    }

    /// The signers of the next transaction of the edit in progress. The first
    /// transaction signs with the signers the edit was authorized with. Before
    /// each later one the requirement of the authorizing rule is loaded again,
    /// because an earlier transaction may have changed it (a removed policy, an
    /// added signer); when it changed, the user chooses the signers again.
    private func nextStepSigners() async throws -> NextStepSigners {
        guard let signing = editSigning else {
            preconditionFailure("runStep runs only inside submitContextRuleEdits")
        }
        guard signing.submitted > 0, let reauthorization = signing.reauthorization else {
            return .sign(signing.signers)
        }
        let loaded = await loadSigners()
        // An abandoned edit shows no picker; runStep stops it.
        if editIsAbandoned { return .sign(signing.signers) }
        switch loaded {
        case .failed(let message):
            return .stop(message)
        case .loaded(let load):
            // Without a connected passkey nobody is left to sign when the account
            // has no signers, whether or not the requirement changed.
            if load.signers.isEmpty && demoState.credentialId == nil {
                return .stop(SignerRequirements.needsPasskeyMessage("Editing a rule"))
            }
            let keys = EditSigning.keys(of: load.requirement)
            guard keys != signing.requirementKeys else { return .sign(signing.signers) }
            guard let renewed = try await reauthorization.reselect(load) else {
                return .stop(
                    "The previous step changed the signers this rule requires, and new signers were not " +
                    "chosen. The remaining changes were not submitted."
                )
            }
            editSigning?.signers = renewed
            editSigning?.requirementKeys = keys
            return .sign(renewed)
        }
    }

    // swiftlint:disable function_body_length

    /// Runs the modify-policy step. Splits on the policy type: threshold-only
    /// is a single `set_threshold` call; all other shapes are remove + re-add.
    internal func runModifyPolicy(
        manager: any ContextRuleManagerFullType,
        ruleId: UInt32,
        entry: EditPolicyEntry,
        step: String,
        onProgress: @MainActor @Sendable (String) -> Void
    ) async -> ModifyPolicyOutcome {
        if entry.info?.type == "threshold" {
            return await runModifyThreshold(
                manager: manager,
                ruleId: ruleId,
                entry: entry,
                step: step,
                onProgress: onProgress
            )
        }
        guard let onChainId = entry.onChainId else {
            return .partialFailure(
                stepCount: 0,
                hashes: [],
                result: EditStepFailure(
                    step: step,
                    error: "Cannot update policy without on-chain ID"
                ),
                failedStep: step
            )
        }
        guard let spec = entry.installSpec else {
            return .partialFailure(
                stepCount: 0,
                hashes: [],
                result: EditStepFailure(
                    step: step,
                    error: "Cannot re-add policy without install parameters"
                ),
                failedStep: step
            )
        }
        return await runRemoveAndReAddPolicy(
            manager: manager,
            ruleId: ruleId,
            entry: entry,
            onChainId: onChainId,
            spec: spec,
            step: step,
            onProgress: onProgress
        )
    }
    // swiftlint:enable function_body_length

    // swiftlint:disable function_parameter_count function_body_length
    private func runRemoveAndReAddPolicy(
        manager: any ContextRuleManagerFullType,
        ruleId: UInt32,
        entry: EditPolicyEntry,
        onChainId: UInt32,
        spec: PolicyInstallSpec,
        step: String,
        onProgress: @MainActor @Sendable (String) -> Void
    ) async -> ModifyPolicyOutcome {
        let removeStep = "\(step) (remove)"
        onProgress("\(step) (removing old)...")
        let removeOutcome = await runStep(step: removeStep) { signers in
            try await manager.removePolicyFromRule(
                ruleId: ruleId,
                policyId: onChainId,
                selectedSigners: signers
            )
        }
        let removeHash: String?
        switch removeOutcome {
        case .ok(let hash):
            removeHash = hash
        case .failed(let failure):
            return .partialFailure(
                stepCount: 0,
                hashes: [],
                result: failure,
                failedStep: removeStep
            )
        }
        var midHashes: [String] = []
        if let removeHash { midHashes.append(removeHash) }

        let reAddStep = "\(step) (re-add)"
        onProgress("\(step) (adding new)...")
        let addOutcome = await runStep(step: reAddStep) { signers in
            try await self.dispatchAddPolicy(
                manager: manager,
                ruleId: ruleId,
                policyAddress: entry.address,
                spec: spec,
                selectedSigners: signers
            )
        }
        switch addOutcome {
        case .ok(let hash):
            var hashes = midHashes
            if let hash { hashes.append(hash) }
            return .ok(stepCount: 2, hashes: hashes)
        case .failed(let failure):
            return .partialFailure(
                stepCount: 1,
                hashes: midHashes,
                result: failure,
                failedStep: reAddStep
            )
        }
    }
    // swiftlint:enable function_parameter_count function_body_length

    /// Dispatches an add-policy call to the matching typed convenience method on
    /// the manager based on the policy spec's type. The weighted-threshold path
    /// maps ``PolicyWeightedEntry`` values to ``OZSignerWeightEntry`` here in the
    /// flow layer.
    internal func dispatchAddPolicy(
        manager: any ContextRuleManagerFullType,
        ruleId: UInt32,
        policyAddress: String,
        spec: PolicyInstallSpec,
        selectedSigners: [OZSelectedSigner]
    ) async throws -> OZTransactionResult {
        switch spec {
        case .simpleThreshold(let threshold):
            return try await manager.addSimpleThresholdToRule(
                ruleId: ruleId,
                policyAddress: policyAddress,
                threshold: threshold,
                selectedSigners: selectedSigners
            )
        case .weightedThreshold(let entries, let threshold):
            return try await manager.addWeightedThresholdToRule(
                ruleId: ruleId,
                policyAddress: policyAddress,
                entries: entries,
                threshold: threshold,
                selectedSigners: selectedSigners
            )
        case .spendingLimit(let amount, let decimals, let periodLedgers):
            return try await manager.addSpendingLimitToRule(
                ruleId: ruleId,
                policyAddress: policyAddress,
                amount: amount,
                decimals: decimals,
                periodLedgers: periodLedgers,
                selectedSigners: selectedSigners
            )
        }
    }

    /// Extracts the threshold value from a ``PolicyInstallSpec/simpleThreshold``
    /// variant. Returns `nil` for any other spec or `nil` spec.
    internal func thresholdFromSpec(_ spec: PolicyInstallSpec?) -> UInt32? {
        guard case .simpleThreshold(let threshold) = spec else { return nil }
        return threshold
    }
}
