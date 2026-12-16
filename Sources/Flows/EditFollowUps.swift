// EditFollowUps.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - EditFollowUps
// ============================================================================

/// Presents the result of a submitted edit and runs its follow-ups: the
/// registration offers, the removal offer checks a cancellation left, and the
/// reload of the rule.
///
/// The follow-ups run in a task this object owns, so the cancellation of a
/// submission does not reach them. A submission takes ``token`` when the user
/// submits and runs through ``startSubmission(_:)``; ``invalidate()``, called
/// when the screen disappears or edits another rule, cancels the submission,
/// ends the follow-ups and makes every earlier token stale, so a late
/// submission sends, shows and loads nothing.
@MainActor
public final class EditFollowUps {

    /// The token of the submissions started since the last ``invalidate()``.
    public private(set) var token = 0

    private var task: Task<Void, Never>?
    private var submission: Task<Void, Never>?

    public init() {}

    /// Runs a submission in a task that ``invalidate()`` cancels.
    @discardableResult
    public func startSubmission(_ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let started = Task { @MainActor in await body() }
        submission = started
        return started
    }

    /// Whether `submissionToken` was taken since the last ``invalidate()``; a
    /// submission checks it after each await before it continues or writes.
    public func isCurrent(_ submissionToken: Int) -> Bool {
        submissionToken == token
    }

    /// Cancels the submission and ends the follow-ups in progress, and makes
    /// every earlier token stale.
    public func invalidate() {
        token &+= 1
        submission?.cancel()
        submission = nil
        task?.cancel()
        task = nil
    }

    // swiftlint:disable function_parameter_count
    /// Shows `result` with the removal offers it carries, then finds the
    /// registration offers and the offers of `pendingOfferChecks`, adds them,
    /// and runs `reload` unless every change was applied. Does nothing while
    /// `submissionToken` is stale, and stops once it turns stale. Returns when
    /// the follow-ups end.
    ///
    /// - Parameters:
    ///   - result: The result of the submitted edit.
    ///   - pendingOfferChecks: Deleted passkeys whose offer check a
    ///     cancellation left (``ContextRuleEditFollowUpsCancelled/pendingOfferChecks``).
    ///   - submissionToken: The ``token`` taken before the submission.
    ///   - flow: The flow that submitted the edit.
    ///   - ruleId: The edited rule.
    ///   - show: Shows the result and replaces the offers.
    ///   - addOffers: Adds offers found later to the ones shown.
    ///   - reload: Reloads the rule into the form.
    public func present(
        _ result: ContextRuleEditResult,
        pendingOfferChecks: [OZExternalSigner] = [],
        token submissionToken: Int,
        flow: ContextRuleFlow,
        ruleId: UInt32,
        show: @escaping @MainActor (ContextRuleEditResult, [PasskeyConfirmationOffer]) -> Void,
        addOffers: @escaping @MainActor ([PasskeyConfirmationOffer]) -> Void,
        reload: @escaping @MainActor () async -> Void
    ) async {
        guard isCurrent(submissionToken) else { return }
        show(result, result.removalOffers)
        let work = Task { @MainActor in
            let registered = (try? await flow.registrationOffers(for: result.registeredPasskeys)) ?? []
            guard self.isCurrent(submissionToken) else { return }
            let removed = (try? await flow.removalOffers(
                forDeleted: pendingOfferChecks, editedRuleId: ruleId
            )) ?? []
            guard self.isCurrent(submissionToken) else { return }
            addOffers(registered + removed)
            if !(result.success && !result.partialDueToAuthGuard) {
                await reload()
            }
        }
        task = work
        await work.value
        if task == work { task = nil }
    }
    // swiftlint:enable function_parameter_count
}
