// PasskeyConfirmationOffersView.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import SwiftUI

// ============================================================================
// MARK: - PasskeyOfferState
// ============================================================================

/// A result card's offer to let a passkey connect on this device, with the
/// outcome of the last attempt.
public struct PasskeyOfferState: Identifiable, Equatable {

    public let offer: PasskeyConfirmationOffer

    /// The outcome of the last attempt; `nil` before the first tap.
    public var outcome: PasskeyConfirmationOutcome?

    public var id: String { offer.id }

    public init(offer: PasskeyConfirmationOffer, outcome: PasskeyConfirmationOutcome? = nil) {
        self.offer = offer
        self.outcome = outcome
    }
}

public extension Array where Element == PasskeyOfferState {

    /// The rows with each offer of `offers` appended that no row holds yet.
    func addingNew(_ offers: [PasskeyConfirmationOffer]) -> [PasskeyOfferState] {
        var rows = self
        for offer in offers where !rows.contains(where: { $0.id == offer.id }) {
            rows.append(PasskeyOfferState(offer: offer))
        }
        return rows
    }
}

// ============================================================================
// MARK: - PasskeyConfirmationOffersView
// ============================================================================

/// The rows of a result card that offer to let a passkey connect on this
/// device. A tap calls `confirm`; a confirmed passkey's row disappears, any
/// other outcome stays below its button.
struct PasskeyConfirmationOffersView: View {

    @Binding var offers: [PasskeyOfferState]

    /// Confirms the passkey with the given credential ID.
    let confirm: @MainActor (String) async -> PasskeyConfirmationOutcome

    var body: some View {
        ForEach(offers) { state in
            offerRow(state)
        }
    }

    private func offerRow(_ state: PasskeyOfferState) -> some View {
        let display = ActivityLogState.redactCredentialId(state.offer.credentialId)
        return VStack(alignment: .leading, spacing: Self.rowSpacing) {
            Text("Passkey \(display)")
                .font(Typography.mono)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(explanation(for: state.offer))
                .font(Typography.metadata)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            LoadingButton(
                "Let this passkey connect on this device",
                loadingLabel: "Waiting for the passkey...",
                style: .outlined
            ) { @MainActor in
                await run(state.offer)
            }
            .accessibilityLabel("Let passkey \(display) connect on this device")
            if let text = outcomeText(state.outcome) {
                Text(text)
                    .font(Typography.metadata)
                    .foregroundStyle(Color.semanticError)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(AccessibilityAnnouncementModifier(text: text))
            }
        }
        .padding(.vertical, Self.rowVerticalPadding)
    }

    private func explanation(for offer: PasskeyConfirmationOffer) -> String {
        if let ruleId = offer.remainingRuleId {
            return "This passkey is still a signer of rule #\(ruleId). Let it connect on this device."
        }
        return "This asks for the new passkey once."
    }

    private func outcomeText(_ outcome: PasskeyConfirmationOutcome?) -> String? {
        switch outcome {
        case .cancelled:
            return "Passkey prompt cancelled."
        case .failed(let message):
            return "Could not confirm the passkey: \(message)"
        case .confirmed, nil:
            return nil
        }
    }

    @MainActor
    private func run(_ offer: PasskeyConfirmationOffer) async {
        let outcome = await confirm(offer.credentialId)
        if case .confirmed = outcome {
            offers.removeAll { $0.id == offer.id }
            postAccessibilityAnnouncement("The passkey can now connect on this device.")
        } else if let index = offers.firstIndex(where: { $0.id == offer.id }) {
            offers[index].outcome = outcome
        }
    }

    /// Vertical spacing between the lines of an offer row.
    private static let rowSpacing: CGFloat = 6

    /// Vertical padding of an offer row inside its section.
    private static let rowVerticalPadding: CGFloat = 4
}
