// ContextRuleBuilderCore+Picker.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import SwiftUI

// ============================================================================
// MARK: - ContextRuleBuilderCore: signer picker presentation
// ============================================================================

extension ContextRuleBuilderCore {

    @ViewBuilder
    internal func signerPickerSheet(_ request: SignerPickerRequest) -> some View {
        SignerPickerSheet(
            availableSigners: request.load.signers,
            connectedCredentialId: demoState.credentialId,
            walletConnector: demoState.walletConnector,
            ed25519Available: demoState.isEd25519Available,
            requirement: request.load.requirement,
            storedCredentialIds: request.load.storedCredentialIds,
            description: "Choose which signers co-authorize creating this context rule. " +
                         "Enter a secret key or connect a wallet to enable signing for a Stellar account signer.",
            confirmLabel: "Confirm Create",
            onCancel: { createPicker.finish(request.id, with: nil) },
            onConfirm: { chosenSigners, delegatedSecrets, ed25519Secrets in
                createPicker.finish(request.id, with: PickedSigners(
                    chosen: chosenSigners,
                    delegatedSecrets: delegatedSecrets,
                    ed25519Secrets: ed25519Secrets
                ))
            }
        )
    }

    /// Shows the create or the edit signer picker for `load` and returns the
    /// chosen signers, or `nil` when the user dismissed it.
    @MainActor
    internal func presentSignerPicker(_ load: SignerLoad, editing: Bool) async -> PickedSigners? {
        await (editing ? editPicker : createPicker).present(load)
    }

    /// Lets the user choose the signers again when a step of the edit changed
    /// the requirement of the authorizing rule. The new secrets are registered
    /// inside the edit's registration scope, which clears them when it ends.
    @MainActor
    internal func editReauthorization(flow: ContextRuleFlow, requirement: SignerRequirement?) -> EditReauthorization {
        EditReauthorization(requirement: requirement) { load in
            // The connected passkey alone signs without a choice.
            guard SignerRequirements.needsPicker(load) else { return [] }
            guard let picked = await presentSignerPicker(load, editing: true) else { return nil }
            let collapsed = MultiSignerRegistration.collapseForSinglePasskey(
                chosenSigners: picked.chosen,
                delegatedSecrets: picked.delegatedSecrets,
                ed25519Secrets: picked.ed25519Secrets,
                connectedCredentialId: demoState.credentialId
            )
            try await MultiSignerRegistration.registerDelegatedKeypairs(
                collapsed.delegatedSecrets,
                manager: flow.demoState.externalSigners
            )
            try await MultiSignerRegistration.registerEd25519Keypairs(
                collapsed.ed25519Secrets,
                manager: flow.demoState.externalSigners
            )
            return collapsed.chosen.isEmpty ? [] : try await flow.buildSelectedSigners(collapsed.chosen)
        }
    }
}
