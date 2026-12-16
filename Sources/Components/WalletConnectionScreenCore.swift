// WalletConnectionScreenCore.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import SwiftUI

// ============================================================================
// MARK: - WalletConnectionScreenCore
// ============================================================================

/// Shared body for the wallet connection screen, hosted by the iOS and macOS shells.
///
/// Contains all form state, connection logic, pending-credential CRUD, and the
/// ambiguous-picker presentation that are identical across platforms.
/// Platform-specific concerns — navigation chrome, dismiss / navigate-to-main
/// behaviour, and row inset styling — are delegated to the hosting shell via
/// `onDismiss`.
///
/// Layout (three grouped sections inside a native `Form`):
/// - Connect with Passkey
/// - Open Wallet by Address (live-validated C... input)
/// - Pending Deployments (conditional; shown when list is non-empty)
///
/// The `ContractPickerSheet` is presented modally when the SDK returns an
/// `.ambiguous` result so the user can select the target contract without
/// re-prompting WebAuthn.
///
/// All SDK interactions are delegated to `WalletConnectionFlow`. This view
/// reads only from observable state objects and calls only into the flow.
public struct WalletConnectionScreenCore: View { // swiftlint:disable:this type_body_length

    // -------------------------------------------------------------------------
    // MARK: - Environment
    // -------------------------------------------------------------------------

    @EnvironmentObject private var demoState: DemoState
    @EnvironmentObject private var activityLog: ActivityLogState

    // -------------------------------------------------------------------------
    // MARK: - Platform callbacks
    // -------------------------------------------------------------------------

    /// Called when a successful connection has been established,
    /// when a pending-credential retry succeeds, or when the platform-specific
    /// "go back / navigate to main" action is required.
    private let onDismiss: () -> Void

    // -------------------------------------------------------------------------
    // MARK: - Flow
    // -------------------------------------------------------------------------

    @State private var flow: WalletConnectionFlow?

    // -------------------------------------------------------------------------
    // MARK: - Connection state
    // -------------------------------------------------------------------------

    /// Which section is currently executing. Nil when idle.
    @State private var activeConnection: ConnectionSection?

    // -------------------------------------------------------------------------
    // MARK: - Inline errors (one per section)
    // -------------------------------------------------------------------------

    @State private var passkeyError: String?
    @State private var addressError: String?

    // -------------------------------------------------------------------------
    // MARK: - Address input
    // -------------------------------------------------------------------------

    @State private var contractAddressInput: String = ""

    // -------------------------------------------------------------------------
    // MARK: - Pending deployments
    // -------------------------------------------------------------------------

    @State private var pendingCredentials: [PendingCredentialInfo] = []

    /// Per-credential inline errors keyed by credential ID.
    @State private var pendingErrors: [String: String] = [:]

    /// The pending-section action in flight, or `nil` when idle.
    @State private var pendingAction: PendingAction?

    /// Progress text of the running retry; `nil` shows the "Deploying..." fallback.
    @State private var retryProgress: String?

    /// `true` while any connect, retry or delete action runs; all of them are
    /// gated together because each one can change the connection or the
    /// pending list.
    private var isAnyActionActive: Bool {
        activeConnection != nil || pendingAction != nil
    }

    // -------------------------------------------------------------------------
    // MARK: - Ambiguous picker
    // -------------------------------------------------------------------------

    @State private var pickerState: WalletConnectionPickerState?

    // -------------------------------------------------------------------------
    // MARK: - Snackbar
    // -------------------------------------------------------------------------

    @State private var snackbarMessage: SnackbarMessage?

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    /// Creates a `WalletConnectionScreenCore`.
    ///
    /// - Parameter onDismiss: Closure invoked when the screen should navigate
    ///   away — on successful connection, successful pending retry, or explicit
    ///   cancel on the hosting shell.
    public init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    // -------------------------------------------------------------------------
    // MARK: - Body
    // -------------------------------------------------------------------------

    public var body: some View {
        formContainer
            .task { await loadPending() }
            .sheet(item: $pickerState) { state in
                pickerSheet(for: state)
            }
            .snackbar($snackbarMessage)
    }

    // -------------------------------------------------------------------------
    // MARK: - Form container
    // -------------------------------------------------------------------------

    @ViewBuilder
    private var formContainer: some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            Form { formSections }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .background(Color.brandScaffold)
                .scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            Form { formSections }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .background(Color.brandScaffold)
        }
        #elseif os(macOS)
        Form { formSections }
            .formStyle(.grouped)
        #else
        Form { formSections }
        #endif
    }

    @ViewBuilder
    private var formSections: some View {
        passkeySection
        addressSection
        if !pendingCredentials.isEmpty {
            pendingSection
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Connect with Passkey
    // -------------------------------------------------------------------------

    private var passkeySection: some View {
        Section {
            Text("Choose a passkey. Opens the wallet it created, or the wallet this device approved it for.")
                .font(Typography.body)
                .foregroundStyle(.secondary)

            LoadingButton("Connect with Passkey", loadingLabel: "Connecting...") {
                try await launchPasskeyConnect()
            } onError: { error in
                handleConnectionError(error) { passkeyError = $0 }
            }
            .disabled(buttonsDisabled(section: .passkey))
            .accessibilityHint(disabledHint(section: .passkey))
            #if os(iOS)
            .listRowInsets(Self.actionRowInsets)
            #endif

            if let error = passkeyError {
                inlineErrorBanner(message: error)
            }
        } header: {
            Text("Connect with Passkey")
                .font(Typography.sectionHeader)
                .accessibilityAddTraits(.isHeader)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Open Wallet by Address
    // -------------------------------------------------------------------------

    /// Live validation message rendered under the C-address input as the user
    /// types. Stays nil while the input is empty so the user is not greeted
    /// with red on first focus; surfaces the format hint once any text has been
    /// entered that does not satisfy the C-address shape.
    private var liveAddressFieldError: String? {
        let trimmed = contractAddressInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isValidContractAddress(trimmed) { return nil }
        return "Must be a valid Stellar contract address (C...)"
    }

    private var addressSection: some View {
        Section {
            Text(
                "Opens a wallet by its address without a passkey. Nothing about the wallet is verified, " +
                "and every action asks which signers sign."
            )
            .font(Typography.body)
            .foregroundStyle(.secondary)

            TextField("C...", text: $contractAddressInput)
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #endif
                .autocorrectionDisabled(true)
                .accessibilityLabel("Contract Address")
                .onChange(of: contractAddressInput) { _ in
                    addressError = nil
                }
                .disabled(isAnyActionActive)

            LoadingButton("Open Wallet by Address", loadingLabel: "Opening...") {
                try await launchOpenByAddress()
            } onError: { error in
                handleConnectionError(error) { addressError = $0 }
            }
            .disabled(buttonsDisabled(section: .address) || !isValidContractAddress(contractAddressInput))
            .accessibilityHint(disabledHint(section: .address))
            #if os(iOS)
            .listRowInsets(Self.actionRowInsets)
            #elseif os(macOS)
            .keyboardShortcut(.defaultAction)
            #endif

            if let error = addressError {
                inlineErrorBanner(message: error)
            }
        } header: {
            Text("Open Wallet by Address")
                .font(Typography.sectionHeader)
                .accessibilityAddTraits(.isHeader)
        } footer: {
            FieldErrorText(error: liveAddressFieldError)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Pending Deployments
    // -------------------------------------------------------------------------

    private var pendingSection: some View {
        Section {
            Text(
                "These credentials were registered but contract deployment " +
                "may not have completed. Retry the deployment or delete the credential."
            )
            .font(Typography.body)
            .foregroundStyle(.secondary)

            ForEach(pendingCredentials, id: \.credentialId) { credential in
                let isRetrying = pendingAction == .retry(credentialId: credential.credentialId)
                PendingCredentialCard(
                    credential: credential,
                    inlineError: pendingErrors[credential.credentialId],
                    isAnyActionActive: isAnyActionActive,
                    showsRetry: PendingCredentialCard.showsRetry(
                        credentialId: credential.credentialId,
                        isOccupied: credential.isOccupied,
                        isRetrying: isRetrying,
                        connectedCredentialId: demoState.credentialId
                    ),
                    retryProgress: isRetrying ? $retryProgress : nil,
                    onRetry: { await handlePendingRetry(credential: credential) },
                    onDelete: { await handlePendingDelete(credential: credential) }
                )
                #if os(iOS)
                .listRowInsets(Self.cardRowInsets)
                .listRowBackground(Color.clear)
                #endif
            }
        } header: {
            Text("Pending Deployments (\(pendingCredentials.count))")
                .font(Typography.sectionHeader)
                .accessibilityAddTraits(.isHeader)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Inline error banner
    // -------------------------------------------------------------------------

    /// Renders an `InlineErrorBanner` with platform-appropriate row insets.
    ///
    /// On iOS the banner row uses explicit insets to align with the grouped
    /// section content area. On macOS the default row chrome is sufficient.
    @ViewBuilder
    private func inlineErrorBanner(message: String) -> some View {
        #if os(iOS)
        InlineErrorBanner(message: message)
            .listRowInsets(Self.bannerRowInsets)
            .listRowBackground(Color.clear)
        #else
        InlineErrorBanner(message: message)
        #endif
    }

    // -------------------------------------------------------------------------
    // MARK: - Picker sheet
    // -------------------------------------------------------------------------

    @ViewBuilder
    private func pickerSheet(for state: WalletConnectionPickerState) -> some View {
        let sheet = ContractPickerSheet(
            candidates: state.candidates,
            onDismiss: {
                pickerState = nil
            },
            onConnect: { chosen in
                pickerState = nil
                launchFinalize(credentialId: state.credentialId, contractAddress: chosen)
            }
        )
        #if os(iOS)
        sheet.presentationDetents([.medium, .large])
        #else
        sheet
        #endif
    }

    // -------------------------------------------------------------------------
    // MARK: - Launch helpers
    // -------------------------------------------------------------------------

    @MainActor
    private func launchPasskeyConnect() async throws {
        guard !isAnyActionActive else { return }
        clearErrors()
        activeConnection = .passkey
        defer { activeConnection = nil }
        let result = try await resolvedFlow().connectWithPasskey()
        handleResult(result, noResultError: "No wallet found for this passkey") { passkeyError = $0 }
    }

    @MainActor
    private func launchOpenByAddress() async throws {
        guard !isAnyActionActive else { return }
        clearErrors()
        activeConnection = .address
        defer { activeConnection = nil }
        _ = try await resolvedFlow().openWalletByAddress(
            contractAddress: contractAddressInput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        onDismiss()
    }

    @MainActor
    private func launchFinalize(credentialId: String, contractAddress: String) {
        guard !isAnyActionActive else { return }
        clearErrors()
        activeConnection = .passkey
        Task {
            defer { activeConnection = nil }
            do {
                let result = try await resolvedFlow().finalizeAmbiguous(
                    credentialId: credentialId,
                    contractAddress: contractAddress
                )
                handleResult(result, noResultError: "Could not connect to the selected wallet") {
                    passkeyError = $0
                }
            } catch {
                handleConnectionError(error) { passkeyError = $0 }
            }
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Pending actions
    // -------------------------------------------------------------------------

    /// Retries the deployment of `credential`.
    ///
    /// A deployment returns to the main screen. A failed result keeps its row
    /// and shows the message the flow logged: a confirmed deployment with a
    /// later failure verbatim, with the row's Retry hidden once the credential
    /// is connected. A cancelled retry ends silently.
    @MainActor
    private func handlePendingRetry(credential: PendingCredentialInfo) async {
        guard !isAnyActionActive else { return }
        pendingAction = .retry(credentialId: credential.credentialId)
        retryProgress = nil
        pendingErrors.removeValue(forKey: credential.credentialId)
        defer {
            pendingAction = nil
            retryProgress = nil
        }
        do {
            let deployment = try await resolvedFlow().retryPendingDeploy(
                credentialId: credential.credentialId
            ) { retryProgress = $0 }
            if deployment.success {
                await loadPending()
                onDismiss()
            } else {
                pendingErrors[credential.credentialId] = deployment.error
            }
        } catch is CancellationError {
            return
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            pendingErrors[credential.credentialId] = message
            activityLog.error("Retry failed: \(message)")
        }
    }

    @MainActor
    private func handlePendingDelete(credential: PendingCredentialInfo) async {
        guard !isAnyActionActive else { return }
        pendingAction = .delete
        pendingErrors.removeValue(forKey: credential.credentialId)
        defer { pendingAction = nil }
        let success = await resolvedFlow().deletePendingCredential(credentialId: credential.credentialId)
        if success {
            await loadPending()
        } else {
            pendingErrors[credential.credentialId] = "Delete failed. Please try again."
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Result handling
    // -------------------------------------------------------------------------

    private func handleResult(
        _ result: ConnectionResult?,
        noResultError: String,
        _ setError: (String) -> Void
    ) {
        switch result {
        case .connected:
            onDismiss()
        case .ambiguous(let credentialId, let candidates):
            pickerState = WalletConnectionPickerState(credentialId: credentialId, candidates: candidates)
        case nil:
            setError(noResultError)
        }
    }

    private func handleConnectionError(_ error: Error, _ setError: (String) -> Void) {
        if error is CancellationError {
            return
        }
        if isUserCancellation(error) {
            activityLog.info("Passkey authentication cancelled")
        } else {
            let redacted = ActivityLogState.redact(actionableMessage(for: error))
            setError(redacted)
            activityLog.error("Connection failed: \(redacted)")
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Pending list loader
    // -------------------------------------------------------------------------

    private func loadPending() async {
        do {
            pendingCredentials = try await resolvedFlow().loadPendingCredentials()
        } catch {
            let message = ActivityLogState.redact(actionableMessage(for: error))
            activityLog.error("Failed to load pending credentials: \(message)")
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Guards
    // -------------------------------------------------------------------------

    private func buttonsDisabled(section: ConnectionSection) -> Bool {
        guard demoState.kit != nil, !demoState.isRestoringSession else { return true }
        guard pendingAction == nil else { return true }
        return activeConnection.map { $0 != section } ?? false
    }

    private func clearErrors() {
        passkeyError = nil
        addressError = nil
    }

    // -------------------------------------------------------------------------
    // MARK: - Accessibility hints
    // -------------------------------------------------------------------------

    private func disabledHint(section: ConnectionSection) -> String {
        guard demoState.kit != nil else { return "Kit not initialized yet." }
        guard !demoState.isRestoringSession else { return "Disabled while the saved session is restored." }
        guard buttonsDisabled(section: section) else { return "" }
        return "Disabled, another action in progress."
    }

    // -------------------------------------------------------------------------
    // MARK: - Flow resolution
    // -------------------------------------------------------------------------

    @MainActor
    private func resolvedFlow() -> WalletConnectionFlow {
        if let existing = flow { return existing }
        let newFlow = DemoFlowFactory.makeWalletConnectionFlow(
            demoState: demoState,
            activityLog: activityLog
        )
        flow = newFlow
        return newFlow
    }

    // -------------------------------------------------------------------------
    // MARK: - iOS row-inset constants
    // -------------------------------------------------------------------------

    #if os(iOS)
    /// Row insets applied to the primary CTA inside each connection section so
    /// the button's filled background reaches the grouped section's content
    /// inset without being clipped by the default row separator gutter.
    private static let actionRowInsets: EdgeInsets = EdgeInsets(
        top: Self.actionRowVerticalPadding,
        leading: Self.actionRowHorizontalPadding,
        bottom: Self.actionRowVerticalPadding,
        trailing: Self.actionRowHorizontalPadding
    )

    /// Row insets applied to inline error banners so the rounded banner fills
    /// the section width consistently with the action row above.
    private static let bannerRowInsets: EdgeInsets = EdgeInsets(
        top: Self.bannerRowVerticalPadding,
        leading: Self.actionRowHorizontalPadding,
        bottom: Self.bannerRowVerticalPadding,
        trailing: Self.actionRowHorizontalPadding
    )

    /// Row insets applied to pending-credential cards so each card draws its
    /// own rounded surface flush with the grouped section content area.
    private static let cardRowInsets: EdgeInsets = EdgeInsets(
        top: Self.cardRowVerticalPadding,
        leading: Self.actionRowHorizontalPadding,
        bottom: Self.cardRowVerticalPadding,
        trailing: Self.actionRowHorizontalPadding
    )

    private static let actionRowVerticalPadding: CGFloat = 8
    private static let actionRowHorizontalPadding: CGFloat = 16
    private static let bannerRowVerticalPadding: CGFloat = 4
    private static let cardRowVerticalPadding: CGFloat = 6
    #endif
}

// ============================================================================
// MARK: - PendingAction
// ============================================================================

/// A pending-section action in flight; a retry names its credential so only
/// that row shows deployment progress.
enum PendingAction: Equatable {
    case retry(credentialId: String)
    case delete
}

// ============================================================================
// MARK: - WalletConnectionPickerState
// ============================================================================

/// Drives the `ContractPickerSheet` presentation from `WalletConnectionScreenCore`.
///
/// `Identifiable` so it can be used with `.sheet(item:)` directly.
public struct WalletConnectionPickerState: Identifiable {
    public let id: UUID = UUID()
    let credentialId: String
    let candidates: [String]
}
