// UndeployedResultCard.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// ============================================================================
// MARK: - UndeployedResultCard
// ============================================================================

/// Result card shown in-place on `WalletCreationScreen` for a pending
/// deployment and for a confirmed deployment whose later step failed.
///
/// Layout (see ``UndeployedResultPresentation`` for the text of each outcome):
/// - "Passkey Registered" or "Deployment Confirmed" title.
/// - `ResultField` rows: Credential ID, Contract Address.
/// - Warning banner: the pending state, or the later-step error verbatim.
/// - Pending only: progress text "Deploying contract..." while deployment is
///   in flight, and a "Deploy Now" / "Deploying..." `LoadingButton` that calls
///   `MainScreenFlow.deployPendingAndProvision(credentialId:onProgress:)`.
/// - Inline monospace error card when a deployment was not confirmed; Deploy
///   Now stays available.
/// - After a deployment: calls `onResultChanged` with the updated result, so
///   the parent shows a `DeployedResultCard` or this card's confirmed variant.
/// - "Go to Main Screen" button at the bottom.
///
/// Snackbar:
/// The parent (`WalletCreationScreen`) owns the `.snackbar()` overlay. This
/// card writes `SnackbarMessage` values into the provided binding so toasts
/// appear at the screen level, not within the card's own bounds.
///
/// Shared between iOS and macOS. SwiftUI primitives only — no UIKit or AppKit
/// conditionals in the view body.
public struct UndeployedResultCard: View {

    // -------------------------------------------------------------------------
    // MARK: - Environment
    // -------------------------------------------------------------------------

    @EnvironmentObject private var demoState: DemoState
    @EnvironmentObject private var activityLog: ActivityLogState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // -------------------------------------------------------------------------
    // MARK: - Configuration
    // -------------------------------------------------------------------------

    /// The creation result: pending, or confirmed with a later failure.
    private let result: WalletCreationResult

    /// Binding to the screen-level snackbar message; set when a field is copied.
    @Binding private var snackbarMessage: SnackbarMessage?

    /// Called with the updated result after a deployment that the network
    /// confirmed, whether or not its later steps succeeded.
    private let onResultChanged: (WalletCreationResult) -> Void

    /// Called when "Go to Main Screen" is tapped (without deploying). The
    /// parent handles the platform-appropriate navigation.
    private let onGoToMain: () -> Void

    // -------------------------------------------------------------------------
    // MARK: - Deploy State
    // -------------------------------------------------------------------------

    /// `true` while `deployPendingAndProvision(credentialId:onProgress:)` is running.
    @State private var isDeploying: Bool = false

    /// Inline error message shown when a deployment was not confirmed.
    @State private var deployError: String?

    /// The text and actions for `result`.
    private var presentation: UndeployedResultPresentation {
        UndeployedResultPresentation(result: result)
    }

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    /// Creates an `UndeployedResultCard`.
    ///
    /// - Parameters:
    ///   - result: The creation result, pending or confirmed with a later failure.
    ///   - snackbarMessage: Screen-level snackbar binding for copy confirmations.
    ///   - onResultChanged: Called with the updated result after a confirmed deployment.
    ///   - onGoToMain: Called when the user taps "Go to Main Screen".
    public init(
        result: WalletCreationResult,
        snackbarMessage: Binding<SnackbarMessage?>,
        onResultChanged: @escaping (WalletCreationResult) -> Void,
        onGoToMain: @escaping () -> Void
    ) {
        self.result = result
        self._snackbarMessage = snackbarMessage
        self.onResultChanged = onResultChanged
        self.onGoToMain = onGoToMain
    }

    // -------------------------------------------------------------------------
    // MARK: - Body
    // -------------------------------------------------------------------------

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            Divider()
                .padding(.bottom, Self.headerDividerBottomPadding)
            fieldsSection
            warningBanner
            if presentation.offersDeploy {
                if isDeploying {
                    deployingProgressText
                }
                if let errorText = deployError {
                    deployErrorCard(errorText)
                    retryGuidanceText
                }
                deployButton
            }
            Divider()
                .padding(.vertical, Self.dividerVerticalPadding)
            goToMainButton
        }
        .sectionCard()
        .onChange(of: isDeploying) { _, deploying in
            if deploying {
                postAccessibilityAnnouncement("Deploying contract")
            }
        }
        .onChange(of: deployError) { _, errorText in
            if let errorText {
                let redacted = ActivityLogState.redact(errorText)
                postAccessibilityAnnouncement("Deploy failed: \(redacted)")
            }
        }
        .onChange(of: result.laterStepError) { _, laterStepError in
            if let laterStepError {
                postAccessibilityAnnouncement(laterStepError)
            }
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Subviews
    // -------------------------------------------------------------------------

    private var headerRow: some View {
        HStack(spacing: Self.headerIconLabelSpacing) {
            Image(systemName: "key.fill")
                .foregroundStyle(Color.onWarningContainer)
                .font(.title2)
                .symbolEffect(.pulse, options: .repeat(2), value: reduceMotion ? nil : result.credentialId)
                .accessibilityHidden(true)

            Text(presentation.heading)
                .font(Typography.sectionHeader)
        }
        .padding(.bottom, Self.headerBottomPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.heading)
        .accessibilityAddTraits(.isHeader)
    }

    private var fieldsSection: some View {
        VStack(alignment: .leading, spacing: Self.fieldsSpacing) {
            ResultField(label: "Credential ID", value: result.credentialId) {
                snackbarMessage = SnackbarMessage("Copied")
            }

            Divider()

            ResultField(label: presentation.addressLabel, value: result.contractAddress) {
                snackbarMessage = SnackbarMessage("Copied")
            }
        }
        .padding(.bottom, Self.fieldsBottomPadding)
    }

    private var warningBanner: some View {
        HStack(alignment: .top, spacing: Self.bannerIconSpacing) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.onWarningContainer)
                .font(Typography.metadata)
                .accessibilityHidden(true)

            Text(presentation.warning)
                .font(Typography.metadata)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.insetPadding)
        .background(Color.warningContainer)
        .clipShape(RoundedRectangle(cornerRadius: Self.bannerCornerRadius))
        .padding(.bottom, Self.bannerBottomPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.warningAccessibilityLabel)
    }

    private var deployingProgressText: some View {
        Text("Deploying contract...")
            .font(Typography.metadata)
            .foregroundStyle(.secondary)
            .padding(.bottom, Self.statusBottomPadding)
            .accessibilityLabel("Deploying contract, please wait.")
    }

    private var deployButton: some View {
        LoadingButton("Deploy Now", loadingLabel: "Deploying...") {
            await handleDeployNow()
        }
        .padding(.bottom, Self.statusBottomPadding)
        .accessibilityLabel(isDeploying ? "Deploying..." : "Deploy Now")
        .accessibilityHint("Deploys the smart account contract to the Stellar network.")
    }

    private var goToMainButton: some View {
        LoadingButton("Go to Main Screen", style: .outlined) { @MainActor in
            onGoToMain()
        }
        .accessibilityHint("Returns to the main dashboard without deploying.")
    }

    @ViewBuilder
    private func deployErrorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: Self.bannerIconSpacing) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(Color.semanticError)
                .font(Typography.metadata)
                .accessibilityHidden(true)

            Text(message)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Color.onErrorContainer)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.insetPadding)
        .background(Color.errorContainer)
        .clipShape(RoundedRectangle(cornerRadius: Self.bannerCornerRadius))
        .padding(.bottom, Self.errorCardBottomPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Deploy error: \(message)")
    }

    /// Guidance text shown below the deploy error card naming both recovery
    /// paths. Visible only when `deployError` is set.
    private var retryGuidanceText: some View {
        Text(Self.retryGuidance)
            .font(Typography.metadata)
            .foregroundStyle(.secondary)
            .padding(.bottom, Self.statusBottomPadding)
            .accessibilityLabel(Self.retryGuidance)
    }

    /// Recovery guidance after a deployment that was not confirmed.
    private static let retryGuidance = "Deploy again now or later from the Connect Wallet screen."

    // -------------------------------------------------------------------------
    // MARK: - Local layout constants
    // -------------------------------------------------------------------------

    /// Bottom padding applied to the divider below the card header so the
    /// field group breathes from the title.
    private static let headerDividerBottomPadding: CGFloat = 16

    /// Vertical padding wrapped around the divider that separates the deploy
    /// action stack from the bottom "Go to Main Screen" button.
    private static let dividerVerticalPadding: CGFloat = 12

    /// Horizontal spacing between the leading title icon and the title text
    /// inside the card header row.
    private static let headerIconLabelSpacing: CGFloat = 10

    /// Bottom padding applied beneath the header row before the divider line
    /// renders.
    private static let headerBottomPadding: CGFloat = 12

    /// Vertical spacing between successive result fields inside the fields
    /// section.
    private static let fieldsSpacing: CGFloat = 12

    /// Bottom padding applied beneath the fields section before the warning
    /// banner renders.
    private static let fieldsBottomPadding: CGFloat = 16

    /// Horizontal spacing between the leading icon and the message inside
    /// the warning / error banner rows.
    private static let bannerIconSpacing: CGFloat = 10

    /// Corner radius applied to the warning and error banner surfaces.
    /// References `Tokens.bannerRadius` so any future per-surface adjustment
    /// touches a single location.
    private static let bannerCornerRadius: CGFloat = Tokens.bannerRadius

    /// Bottom padding applied below the warning banner before the next
    /// element renders.
    private static let bannerBottomPadding: CGFloat = 12

    /// Bottom padding applied below transient status / button rows so they
    /// breathe from the next element in the deploy stack.
    private static let statusBottomPadding: CGFloat = 8

    /// Bottom padding applied below the deploy error card before the retry
    /// guidance text renders.
    private static let errorCardBottomPadding: CGFloat = 4

    // -------------------------------------------------------------------------
    // MARK: - Deploy Action
    // -------------------------------------------------------------------------

    /// Calls `MainScreenFlow.deployPendingAndProvision(credentialId:onProgress:)`
    /// and applies its outcome through ``UndeployedDeployOutcome``.
    ///
    /// The loading state lasts until the whole deployment, provisioning
    /// included, has finished. A cancelled deployment ends silently;
    /// `DemoState` is already reconciled.
    @MainActor
    private func handleDeployNow() async {
        deployError = nil
        isDeploying = true
        defer { isDeploying = false }

        let mainFlow = MainScreenFlow(
            demoState: demoState,
            activityLog: activityLog,
            demoTokenService: makeDemoTokenService(activityLog: activityLog)
        )
        do {
            let deployment = try await mainFlow.deployPendingAndProvision(credentialId: result.credentialId)
            switch UndeployedDeployOutcome(deployment: deployment, result: result) {
            case .resultChanged(let updated):
                onResultChanged(updated)
            case .notConfirmed(let message):
                deployError = message
            }
        } catch is CancellationError {
            return
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Deploy failed: \(message)")
            deployError = message
        }
    }
}

// ============================================================================
// MARK: - UndeployedResultPresentation
// ============================================================================

/// The text and actions `UndeployedResultCard` shows for a creation result.
struct UndeployedResultPresentation {

    /// The card title.
    let heading: String

    /// The label of the contract address field.
    let addressLabel: String

    /// The warning banner text.
    let warning: String

    /// The accessibility label of the warning banner.
    let warningAccessibilityLabel: String

    /// `true` when the card offers Deploy Now; a confirmed deployment never does.
    let offersDeploy: Bool

    init(result: WalletCreationResult) {
        if let laterStepError = result.laterStepError {
            heading = "Deployment Confirmed"
            addressLabel = "Contract Address"
            warning = laterStepError
            warningAccessibilityLabel = laterStepError
            offersDeploy = false
        } else {
            heading = "Passkey Registered"
            addressLabel = "Contract Address (derived)"
            warning = Self.pendingWarning
            warningAccessibilityLabel = "Warning: \(Self.pendingWarning)"
            offersDeploy = true
        }
    }

    private static let pendingWarning =
        "The wallet contract has not been deployed to the network yet. " +
        "Deploy it now or later from the Connect Wallet screen."
}

// ============================================================================
// MARK: - UndeployedDeployOutcome
// ============================================================================

/// How `UndeployedResultCard` applies a deployment result.
enum UndeployedDeployOutcome: Equatable {

    /// The network confirmed the deployment; the parent shows the updated result.
    case resultChanged(WalletCreationResult)

    /// The deployment was not confirmed; the card shows the message and keeps
    /// Deploy Now available.
    case notConfirmed(message: String)

    init(deployment: DeploymentResult, result: WalletCreationResult) {
        if deployment.success {
            self = .resultChanged(WalletCreationResult(
                contractAddress: result.contractAddress,
                credentialId: result.credentialId,
                isDeployed: true,
                xlmBalance: deployment.xlmBalance,
                demoTokenBalance: deployment.demoTokenBalance,
                demoMintError: deployment.demoMintError,
                transactionHash: deployment.transactionHash
            ))
        } else if deployment.deploymentConfirmed {
            self = .resultChanged(WalletCreationResult(
                contractAddress: result.contractAddress,
                credentialId: result.credentialId,
                isDeployed: false,
                xlmBalance: result.xlmBalance,
                demoTokenBalance: result.demoTokenBalance,
                transactionHash: result.transactionHash,
                laterStepError: deployment.error ?? "Deployment confirmed. A later step failed."
            ))
        } else {
            self = .notConfirmed(message: deployment.error ?? "Deployment failed.")
        }
    }
}
