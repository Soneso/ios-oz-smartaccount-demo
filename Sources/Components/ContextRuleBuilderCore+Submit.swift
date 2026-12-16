// ContextRuleBuilderCore+Submit.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

// swiftlint:disable file_length
import SwiftUI

// ============================================================================
// MARK: - ContextRuleBuilderCore: submit button and edit submission pipeline
// ============================================================================

extension ContextRuleBuilderCore {

    @ViewBuilder
    internal var submitButton: some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            Button(action: handleSubmitTap) {
                HStack(spacing: Tokens.iconLabelSpacing) {
                    if isSubmitting {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .scaleEffect(0.8)
                    }
                    ButtonLabel(isSubmitting ? "Submitting..." : primaryButtonLabel)
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Self.submitVerticalPadding)
            }
            .buttonStyle(.glassProminent)
            .disabled(!submitEnabled)
            .accessibilityLabel(isSubmitting ? "Submitting" : primaryButtonLabel)
            .accessibilityHint(submitHint)
        } else {
            Button(action: handleSubmitTap) {
                HStack(spacing: Tokens.iconLabelSpacing) {
                    if isSubmitting {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .scaleEffect(0.8)
                    }
                    ButtonLabel(isSubmitting ? "Submitting..." : primaryButtonLabel)
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Self.submitVerticalPadding)
                .background(submitEnabled ? Color.accentColor : Color.gray.opacity(Self.submitDisabledAlpha))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: Self.submitRadius))
            }
            .buttonStyle(.plain)
            .disabled(!submitEnabled)
            .accessibilityLabel(isSubmitting ? "Submitting" : primaryButtonLabel)
            .accessibilityHint(submitHint)
        }
        #else
        Button(action: handleSubmitTap) {
            HStack(spacing: Tokens.iconLabelSpacing) {
                if isSubmitting {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(0.8)
                }
                ButtonLabel(isSubmitting ? "Submitting..." : primaryButtonLabel)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Self.submitVerticalPadding)
            .background(submitEnabled ? Color.accentColor : Color.gray.opacity(Self.submitDisabledAlpha))
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: Self.submitRadius))
        }
        .buttonStyle(.plain)
        .disabled(!submitEnabled)
        .accessibilityLabel(isSubmitting ? "Submitting" : primaryButtonLabel)
        .accessibilityHint(submitHint)
        .keyboardShortcut(.defaultAction)
        #endif
    }

    /// Vertical padding applied to the submit button so it lines up with the
    /// other primary actions in the form (matches ``LoadingButton``).
    fileprivate static let submitVerticalPadding: CGFloat = 12

    /// Background alpha applied to the submit button while disabled.
    fileprivate static let submitDisabledAlpha: Double = 0.3

    /// Corner radius applied to the submit button surface.
    fileprivate static let submitRadius: CGFloat = 10

    internal var primaryButtonLabel: String {
        isEditing ? "Apply Changes" : "Create Context Rule"
    }

    private var submitHint: String {
        if isSubmitting { return "Transaction in progress." }
        if !demoState.isConnected { return "Wallet not connected." }
        if ruleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Form is incomplete." }
        if isEditing {
            if let diff = currentEditDiff, diff.isEmpty {
                return "No changes to apply."
            }
            return "Submits the queued changes for on-chain authorization."
        }
        if signers.isEmpty { return "Add at least one signer." }
        return "Submits the context rule for on-chain authorization."
    }

    internal func handleSubmitTap() {
        if isEditing {
            handleEditSubmitTap()
        } else {
            handleCreateSubmitTap()
        }
    }

    private func handleCreateSubmitTap() {
        let errors = validateForm()
        if !errors.isEmpty {
            fieldErrors = errors
            errorMessage = "Please fix the validation errors above."
            scrollTarget = Self.errorBannerAnchor
            return
        }
        fieldErrors = [:]
        errorMessage = nil
        submissionResult = nil
        passkeyOffers = []
        Task { await authorizeThenSubmit(editToken: nil) }
    }

    private func handleEditSubmitTap() {
        let errors = validateEditForm()
        if !errors.isEmpty {
            fieldErrors = errors
            errorMessage = "Please fix the validation errors above."
            scrollTarget = Self.errorBannerAnchor
            return
        }
        fieldErrors = [:]
        errorMessage = nil
        editResult = nil
        passkeyOffers = []

        guard let diff = currentEditDiff, !diff.isEmpty else {
            errorMessage = "No changes to apply"
            scrollTarget = Self.errorBannerAnchor
            return
        }

        // Taken now: a dismissal while the change is authorized or prepared
        // makes it stale.
        let token = editFollowUps.token
        editFollowUps.startSubmission { await authorizeThenSubmit(editToken: token) }
    }

    /// Submits the rule change through ``ContextRuleFlow/authorizeRuleChange(pick:submit:)``,
    /// which loads the signers and the requirement from the rules as they are
    /// now and submits nothing until they have loaded. A context-rule change is
    /// an admin operation authorized by the wallet's signer set (the SDK
    /// selects the authorizing rule), not by the signers of the rule being
    /// changed, so the picker offers every signer of the account.
    ///
    /// - Parameter editToken: The ``EditFollowUps/token`` taken at an edit's
    ///   submit tap; `nil` for a creation.
    @MainActor
    private func authorizeThenSubmit(editToken: Int?) async {
        let editing = editToken != nil
        guard !isAuthorizing else { return }
        isAuthorizing = true
        defer { isAuthorizing = false }
        let outcome = await resolvedFlow().authorizeRuleChange(
            action: editing ? "Editing a rule" : "Creating a rule",
            pick: { load in
                guard editToken.map(editFollowUps.isCurrent) ?? true else { return nil }
                return await presentSignerPicker(load, editing: editing)
            },
            submit: { authorized in
                let picked = authorized.picked
                if let editToken {
                    await performEditSubmit(
                        chosenSigners: picked.chosen,
                        delegatedSecrets: picked.delegatedSecrets,
                        ed25519Secrets: picked.ed25519Secrets,
                        requirement: authorized.requirement,
                        token: editToken
                    )
                } else {
                    await performSubmit(
                        selectedSigners: picked.chosen,
                        delegatedSecrets: picked.delegatedSecrets,
                        ed25519Secrets: picked.ed25519Secrets
                    )
                }
            }
        )
        guard editToken.map(editFollowUps.isCurrent) ?? true else { return }
        showUnsubmitted(outcome)
    }

    /// Shows why a rule change submitted nothing: a failed signer load or a
    /// missing passkey. A dismissed picker or a change in progress shows nothing.
    @MainActor
    private func showUnsubmitted<Value>(_ outcome: AuthorizedSubmission<Value>) {
        switch outcome {
        case .failed(let message):
            errorMessage = "\(message) Submit again to retry."
        case .needsPasskey(let message):
            errorMessage = message
        case .submitted, .cancelled, .inProgress:
            return
        }
        scrollTarget = Self.errorBannerAnchor
    }

    internal func validateEditForm() -> [String: String] {
        var errors: [String: String] = [:]
        let trimmedName = ruleName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            errors["ruleName"] = "Rule name is required"
        } else if trimmedName.utf8.count > ContextRuleBuilderCore.maxRuleNameBytes {
            errors["ruleName"] =
                "Rule name must be \(ContextRuleBuilderCore.maxRuleNameBytes) bytes or less"
        }
        if signerEntries.isEmpty && policyEntries.isEmpty {
            errors["signers"] = "At least one signer or policy must remain"
        }
        if signerEntries.count > OZSmartAccountConstants.maxSigners {
            errors["signers"] = "Maximum \(OZSmartAccountConstants.maxSigners) signers allowed"
        }
        if policyEntries.count > OZSmartAccountConstants.maxPolicies {
            errors["policies"] = "Maximum \(OZSmartAccountConstants.maxPolicies) policies allowed"
        }
        // Duplicate signers
        for outerIndex in signerEntries.indices {
            for innerIndex in (outerIndex + 1)..<signerEntries.count
            where SmartAccountBuilders.signersEqual(
                signerEntries[outerIndex].signer,
                signerEntries[innerIndex].signer
            ) {
                errors["signers"] = "Duplicate signers detected"
            }
        }
        if let expiryError = validateExpiryEdit() {
            errors["expiryLedger"] = expiryError
        }
        return errors
    }

    private func validateExpiryEdit() -> String? {
        guard expiryModified, hasExpiry else { return nil }
        let trimmed = expiryLedger.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == ContextRuleBuilderCore.customExpirySentinel {
            return "Please select an expiry duration"
        }
        guard let value = UInt32(trimmed), value > 0 else {
            return "Must be a positive integer"
        }
        return nil
    }

    @MainActor
    internal func performEditSubmit(
        chosenSigners: [any SmartAccountSignerProtocol],
        delegatedSecrets: [String: String],
        ed25519Secrets: [Ed25519SecretKey: Data],
        requirement: SignerRequirement?,
        token: Int
    ) async {
        guard editRuleId != nil, !editSubmitting, editFollowUps.isCurrent(token) else { return }
        editSubmitting = true
        isSubmitting = true
        editProgressMessage = ""
        let flow = resolvedFlow()
        let totalsHint = currentEditDiff?.totalOperations ?? 0

        // Both registrations and the multi-step edit submission run inside one
        // cleanup wrapper so neither delegated keypairs nor in-process Ed25519
        // keys leak if any step throws or an early-return path is taken. The
        // context-rule flow uses the in-process Ed25519 custody path, so the
        // demo adapter holds no secret for these keys.
        do {
            try await MultiSignerRegistration.registerInProcessSignersWithCleanup(
                delegatedSecrets: delegatedSecrets,
                ed25519Secrets: ed25519Secrets,
                manager: flow.demoState.externalSigners
            ) {
                await runEditSubmissionBody(
                    flow: flow,
                    chosenSigners: chosenSigners,
                    totalsHint: totalsHint,
                    reauthorization: editReauthorization(flow: flow, requirement: requirement),
                    token: token
                )
            }
        } catch {
            // A stale submission writes no result.
            if editFollowUps.isCurrent(token) {
                editResult = registrationFailureResult(error: error, totalOperations: totalsHint)
            }
        }
        editSubmitting = false
        isSubmitting = false
    }

    /// The result of a failed registration of the in-process signers.
    @MainActor
    private func registrationFailureResult(error: Error, totalOperations: Int) -> ContextRuleEditResult {
        if case .invalidDelegatedSigner(let expected)? = error as? MultiSignerRegistrationError {
            return makeEditFailureResult(
                error: ContextRuleFlowError.invalidDelegatedSigner(expected),
                failedStep: "Register delegated keypairs",
                totalOperations: totalOperations
            )
        }
        return makeEditFailureResult(error: error, failedStep: "Register signers", totalOperations: totalOperations)
    }

    @MainActor
    private func runEditSubmissionBody(
        flow: ContextRuleFlow,
        chosenSigners: [any SmartAccountSignerProtocol],
        totalsHint: Int,
        reauthorization: EditReauthorization,
        token: Int
    ) async {
        guard let editRuleId else { return }
        guard let selectedSigners = await resolveSelectedSigners(
            flow: flow,
            chosenSigners: chosenSigners,
            totalsHint: totalsHint,
            token: token
        ) else { return }
        guard let resolvedDiff = await resolveEditDiff(
            flow: flow,
            ruleId: editRuleId,
            token: token
        ) else { return }
        logMultiSignerEdit(chosenSigners: chosenSigners, selectedSigners: selectedSigners)
        await runEditSubmission(
            flow: flow,
            diff: resolvedDiff,
            selectedSigners: selectedSigners,
            reauthorization: reauthorization,
            token: token
        )
    }

    @MainActor
    private func resolveEditDiff(
        flow: ContextRuleFlow,
        ruleId: UInt32,
        token: Int
    ) async -> ContextRuleEditDiff? {
        let baseDiff = computeEditDiff(ruleId: ruleId)
        do {
            let resolved = try await flow.resolveEditDiffExpiry(baseDiff)
            return editFollowUps.isCurrent(token) ? resolved : nil
        } catch {
            guard editFollowUps.isCurrent(token) else { return nil }
            editResult = makeEditFailureResult(
                error: error,
                failedStep: "Resolve expiry",
                totalOperations: baseDiff.totalOperations
            )
            return nil
        }
    }

    @MainActor
    private func logMultiSignerEdit(
        chosenSigners: [any SmartAccountSignerProtocol],
        selectedSigners: [SelectedSignerEntry]
    ) {
        guard !chosenSigners.isEmpty else { return }
        activityLog.info(
            "Editing context rule with multi-signer authorization " +
"(\(pluralize(selectedSigners.count, "signer", "signers")))"
        )
    }

    @MainActor
    private func resolveSelectedSigners(
        flow: ContextRuleFlow,
        chosenSigners: [any SmartAccountSignerProtocol],
        totalsHint: Int,
        token: Int
    ) async -> [SelectedSignerEntry]? {
        if chosenSigners.isEmpty {
            return []
        }
        do {
            let selected = try await flow.buildSelectedSigners(chosenSigners)
            return editFollowUps.isCurrent(token) ? selected : nil
        } catch {
            guard editFollowUps.isCurrent(token) else { return nil }
            // `flow.buildSelectedSigners` already maps unsupported signer shapes
            // to `ContextRuleFlowError.unsupportedSignerKind`, so the error is
            // surfaced as-is.
            editResult = makeEditFailureResult(
                error: error,
                failedStep: "Resolve signers",
                totalOperations: totalsHint
            )
            return nil
        }
    }

    @MainActor
    private func runEditSubmission(
        flow: ContextRuleFlow,
        diff: ContextRuleEditDiff,
        selectedSigners: [SelectedSignerEntry],
        reauthorization: EditReauthorization,
        token: Int
    ) async {
        let ruleId = diff.ruleId
        do {
            let result = try await flow.submitContextRuleEdits(
                diff: diff,
                selectedSigners: selectedSigners,
                reauthorization: reauthorization,
                isCurrent: { editFollowUps.isCurrent(token) },
                onProgress: { message in
                    if editFollowUps.isCurrent(token) { editProgressMessage = message }
                }
            )
            await presentEditResult(result, pendingOfferChecks: [], token: token, flow: flow, ruleId: ruleId)
        } catch let cancelled as ContextRuleEditFollowUpsCancelled {
            activityLog.info("Passkey follow-ups cancelled; the submitted changes are kept.")
            await presentEditResult(
                cancelled.result,
                pendingOfferChecks: cancelled.pendingOfferChecks,
                token: token,
                flow: flow,
                ruleId: ruleId
            )
        } catch where editFollowUps.isCurrent(token) {
            handleEditSubmissionError(error: error, totalOperations: diff.totalOperations)
        } catch {
            // A stale submission writes no result.
        }
    }

    @MainActor
    private func handleEditSubmissionError(error: Error, totalOperations: Int) {
        let message: String
        switch passkeyFailure(error, provider: demoState.webAuthnProvider) {
        case .cancelled:
            message = "Passkey authentication cancelled"
            activityLog.info("Edit cancelled by user")
        case .named(let named):
            message = named
            activityLog.error("Edit failed: \(named)")
        case nil:
            message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Edit failed: \(message)")
        }
        editResult = ContextRuleEditResult(
            success: false,
            completedOperations: 0,
            totalOperations: totalOperations,
            partialDueToAuthGuard: false,
            authGuardMessage: nil,
            error: message,
            failedStep: nil,
            transactionHashes: []
        )
    }

    @MainActor
    private func makeEditFailureResult(
        error: Error,
        failedStep: String,
        totalOperations: Int
    ) -> ContextRuleEditResult {
        let safe = ActivityLogState.redact(actionableMessage(for: error))
        return ContextRuleEditResult(
            success: false,
            completedOperations: 0,
            totalOperations: totalOperations,
            partialDueToAuthGuard: false,
            authGuardMessage: nil,
            error: safe,
            failedStep: failedStep,
            transactionHashes: []
        )
    }

}
