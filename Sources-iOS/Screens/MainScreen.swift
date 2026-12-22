// MainScreen.swift (iOS)
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import SwiftUI

// ============================================================================
// MARK: - MainScreen (iOS)
// ============================================================================

/// Main dashboard screen for iOS.
///
/// Renders one of two state branches driven by `DemoState`, which mirrors the
/// kit's connection. The kit connects only to deployed wallets that run an
/// accepted build; pending wallets are deployed from the creation result or
/// from Pending Deployments on the Connect Wallet screen.
///
/// - **Not Connected:** Shows a "No wallet connected" placeholder with
///   "Create Wallet" and "Connect Wallet" primary call-to-action buttons,
///   disabled while the saved session is restored, and the activity log. The
///   balance and the feature navigation grid are hidden. While the app holds a
///   wallet from an earlier version, `EarlierWalletView` takes the place of
///   "Create Wallet".
///
/// - **Connected:** Shows `WalletStatusCard` with contract address,
///   credential ID, balance row, feature navigation grid, and the "Disconnect"
///   button. Also shows the `ActivityLogCard`.
///
/// All SDK interactions are delegated to `MainScreenFlow`, and the connect of
/// `EarlierWalletView` to `WalletConnectionFlow`; this view reads only from
/// observable state objects (`DemoState`, `ActivityLogState`).
///
/// Kit initialisation:
/// `RootView` starts the kit and the saved-session restore through
/// `MainScreenFlow.start()`; this screen refreshes the balances once the kit
/// exists.
///
/// Snackbar:
/// A single `SnackbarMessage?` state drives a `.snackbar()` overlay on the
/// root list. Child components (`WalletStatusCard`, `ActivityLogCard`) write
/// into the same binding so all toasts surface at screen level.
///
/// Container:
/// The screen body is a native `List` with the inset-grouped style so each
/// content surface (status card, activity log card, navigation rows) reads as
/// a distinct grouped section while keeping platform-managed row chrome.
/// `WalletStatusCard` and `ActivityLogCard` are rich content presentations and
/// remain card-shaped surfaces hosted as full-width list rows with edge-to-edge
/// insets so they continue to read as cards rather than form fields.
///
/// App bar:
/// `AppBar` is placed in the top safe-area inset and the platform navigation
/// bar is hidden via `.toolbar(.hidden, for: .navigationBar)`. The bar's
/// brand-primary background extends through the status bar so the status-bar
/// glyphs render on top of the brand colour, giving the main screen the
/// canonical two-line app-bar moment.
struct MainScreen: View {

    // -------------------------------------------------------------------------
    // MARK: - Dependencies
    // -------------------------------------------------------------------------

    @EnvironmentObject private var demoState: DemoState
    @EnvironmentObject private var activityLog: ActivityLogState

    /// Navigation stack owned by `RootView`. Mutated here so primary CTAs
    /// can push destinations the parent `NavigationStack` will then render
    /// via its `.navigationDestination(for: Route.self)` modifier.
    @Binding var navigationPath: NavigationPath

    @State private var flow: MainScreenFlow?

    // -------------------------------------------------------------------------
    // MARK: - Toast state
    // -------------------------------------------------------------------------

    @State private var snackbarMessage: SnackbarMessage?

    // -------------------------------------------------------------------------
    // MARK: - Body
    // -------------------------------------------------------------------------

    var body: some View {
        List {
            if demoState.isConnected {
                connectedSections
            } else {
                notConnectedSections
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.brandScaffold.ignoresSafeArea())
        .refreshable {
            if demoState.isConnected {
                await resolvedFlow().refreshBalances()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            AppBar(title: "Stellar Smart Account Demo", subtitle: "Testnet") {
                HStack(spacing: Tokens.cardPadding) {
                    InboxBellButton(navigationPath: $navigationPath)
                    ThemeModeToggle()
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: demoState.contractId) {
            await InboxBadgePoller(demoState: demoState, activityLog: activityLog).run()
        }
        .onChange(of: demoState.kit != nil) { _, hasKit in
            if hasKit {
                Task { await resolvedFlow().refreshBalances() }
            }
        }
        .snackbar($snackbarMessage)
    }

    // -------------------------------------------------------------------------
    // MARK: - Not Connected sections
    // -------------------------------------------------------------------------

    @ViewBuilder
    private var notConnectedSections: some View {
        emptyPlaceholderSection
        createWalletSection
        connectWalletSection
        activityLogSection
    }

    private var emptyPlaceholderSection: some View {
        Section {
            ContentUnavailableView(
                "No Wallet Connected",
                systemImage: "wallet.bifold",
                description: demoState.earlierWallet == nil
                    ? Text("Create a new wallet or connect an existing smart account to get started.")
                    : nil
            )
            .symbolRenderingMode(.hierarchical)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets())
    }

    /// Create Wallet, or in its place the wallet from an earlier version.
    private var createWalletSection: some View {
        Section {
            Group {
                if let wallet = demoState.earlierWallet {
                    EarlierWalletView(wallet: wallet)
                } else {
                    navigationButton(
                        title: "Create Wallet",
                        hint: "Register a passkey and deploy a smart account",
                        style: .primary,
                        route: .walletCreation
                    )
                    .disabled(demoState.isRestoringSession)
                }
            }
            .listRowInsets(Self.fullBleedRowInsets)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var connectWalletSection: some View {
        Section {
            navigationButton(
                title: "Connect Wallet",
                hint: "Reconnect to an existing smart account",
                style: .outlinedNeutral,
                route: .walletConnection
            )
            .disabled(demoState.isRestoringSession)
            .listRowInsets(Self.fullBleedRowInsets)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Connected sections
    // -------------------------------------------------------------------------

    @ViewBuilder
    private var connectedSections: some View {
        walletStatusSection
        activityLogSection
    }

    private var walletStatusSection: some View {
        Section {
            WalletStatusCard(
                onRefresh: refreshBalances,
                onDisconnect: disconnect,
                snackbarMessage: $snackbarMessage
            ) {
                navigationGrid.padding(.top, Self.navigationGridTopPadding)
            }
            .listRowInsets(Self.fullBleedRowInsets)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Activity log section
    // -------------------------------------------------------------------------

    private var activityLogSection: some View {
        Section {
            ActivityLogCard(snackbarMessage: $snackbarMessage)
                .listRowInsets(Self.fullBleedRowInsets)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Navigation Grid (injected into WalletStatusCard)
    // -------------------------------------------------------------------------

    private var navigationGrid: some View {
        VStack(spacing: Tokens.insetPadding) {
            HStack(spacing: Tokens.insetPadding) {
                navigationButton(
                    title: "Context Rules",
                    hint: "View and manage signing rules",
                    style: .primary,
                    route: .contextRules
                )

                navigationButton(
                    title: "Transfer",
                    hint: "Send XLM or DEMO tokens",
                    style: .primary,
                    route: .transfer
                )
            }

            HStack(spacing: Tokens.insetPadding) {
                navigationButton(
                    title: "Approve",
                    hint: "Set a token spending allowance",
                    style: .primary,
                    route: .approve
                )

                navigationButton(
                    title: "Account Signers",
                    hint: "View all signing credentials",
                    style: .primary,
                    route: .accountSigners
                )
            }
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Navigation Button Builder
    // -------------------------------------------------------------------------

    /// Builds a full-width navigation button that appends `route` to the
    /// parent navigation path when tapped.
    ///
    /// Delegates to ``LoadingButton`` so the visual treatment (filled primary,
    /// outlined neutral, single-line shrink-to-fit label) stays consistent
    /// with every other button in the demo.
    private func navigationButton(
        title: String,
        hint: String,
        style: LoadingButton.ButtonStyle,
        route: Route
    ) -> some View {
        LoadingButton(title, style: style) {
            await MainActor.run {
                navigationPath.append(route)
            }
        }
        .accessibilityHint(hint)
    }

    // -------------------------------------------------------------------------
    // MARK: - Flow actions
    // -------------------------------------------------------------------------

    private func refreshBalances() async {
        await resolvedFlow().refreshBalances()
    }

    private func disconnect() async {
        // disconnect() throws only CancellationError; a cancelled disconnect ends silently.
        try? await resolvedFlow().disconnect()
    }

    // -------------------------------------------------------------------------
    // MARK: - Flow Resolution
    // -------------------------------------------------------------------------

    /// Returns the existing flow or creates one bound to the current environment.
    @MainActor
    private func resolvedFlow() -> MainScreenFlow {
        if let existing = flow {
            return existing
        }
        let newFlow = MainScreenFlow(
            demoState: demoState,
            activityLog: activityLog,
            demoTokenService: makeDemoTokenService(activityLog: activityLog)
        )
        flow = newFlow
        return newFlow
    }

    // -------------------------------------------------------------------------
    // MARK: - Local layout constants
    // -------------------------------------------------------------------------

    /// Edge insets applied to list rows that host full-bleed content surfaces
    /// (the status card, the activity log card, the primary CTA buttons in the
    /// not-connected branch). The horizontal inset matches the inset-grouped
    /// list section's natural content margin; the vertical inset gives each
    /// surface breathing room without adding the row's default separator gutter.
    private static let fullBleedRowInsets = EdgeInsets(
        top: 8,
        leading: 16,
        bottom: 8,
        trailing: 16
    )

    /// Top padding applied between the wallet-status content and the
    /// navigation grid that the iOS shell injects into the status card.
    private static let navigationGridTopPadding: CGFloat = 8
}
