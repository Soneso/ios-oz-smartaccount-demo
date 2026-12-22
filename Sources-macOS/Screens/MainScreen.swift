// MainScreen.swift (macOS)
// SmartAccountDemoMac
//
// Copyright (c) 2026 Soneso. All rights reserved.

import SwiftUI

// ============================================================================
// MARK: - MainScreen (macOS)
// ============================================================================

/// Main dashboard detail view for macOS.
///
/// Displayed in the `NavigationSplitView` detail pane when "Dashboard" is
/// selected in the sidebar.
///
/// Renders one of two state branches driven by `DemoState`, which mirrors the
/// kit's connection. The kit connects only to deployed wallets that run an
/// accepted build; pending wallets are deployed from the creation result or
/// from Pending Deployments on the Connect Wallet screen.
///
/// - **Not Connected:** Shows a "No wallet connected" placeholder. The macOS
///   sidebar already exposes "Create Wallet" and "Connect Wallet" so no
///   additional CTAs are shown in the detail pane. While the app holds a wallet
///   from an earlier version and none is connected, the pane shows
///   `EarlierWalletView` and the sidebar leaves out "Create Wallet".
///
/// - **Connected:** Shows `WalletStatusCard` with contract address,
///   credential ID, balance, and "Disconnect". Navigation on macOS lives in the
///   sidebar, so no navigation grid is injected into `WalletStatusCard`.
///   Also shows the `ActivityLogCard`.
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
/// root list. Child components write into the same binding.
///
/// macOS layout notes:
/// - Uses a native `List` in the detail pane (sidebar navigation is handled
///   by `RootView`'s `NavigationSplitView`; this pane shows status content).
/// - The list is capped at `Tokens.cardMaxContentWidth` via `macOSContentPane()`
///   so the content column stays readable on wide windows.
/// - `WalletStatusCard` and `ActivityLogCard` are rich content presentations
///   and stay card-shaped surfaces hosted as full-width list rows with edge-to-edge
///   insets so they continue to read as cards rather than form fields.
struct MainScreen: View {

    // -------------------------------------------------------------------------
    // MARK: - Dependencies
    // -------------------------------------------------------------------------

    @EnvironmentObject private var demoState: DemoState
    @EnvironmentObject private var activityLog: ActivityLogState

    /// Invoked by the toolbar inbox bell to navigate to the approval inbox.
    /// `nil` when the screen is constructed without a navigation host (e.g.
    /// previews); the bell is then hidden.
    var onOpenInbox: (() -> Void)?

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
                notConnectedSection
            }
        }
        .listStyle(.automatic)
        .macOSContentPane()
        .frame(minWidth: Self.minDetailPaneWidth)
        .navigationTitle("Stellar Smart Account Demo")
        .navigationSubtitle("Testnet")
        .toolbar {
            if let onOpenInbox {
                ToolbarItem(placement: .primaryAction) {
                    InboxBellButton(onOpen: onOpenInbox)
                }
            }
        }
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
    // MARK: - Not Connected section
    // -------------------------------------------------------------------------

    private var notConnectedSection: some View {
        Section {
            ContentUnavailableView(
                "No Wallet Connected",
                systemImage: "wallet.bifold",
                description: demoState.earlierWallet == nil
                    ? Text("Use the sidebar to create a new wallet or connect an existing smart account.")
                    : nil
            )
            .symbolRenderingMode(.hierarchical)
            if let wallet = demoState.earlierWallet {
                EarlierWalletView(wallet: wallet)
            }
        }
        .listRowBackground(Color.clear)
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
            // macOS: no navigation grid — the sidebar handles navigation.
            WalletStatusCard(
                onRefresh: refreshBalances,
                onDisconnect: disconnect,
                snackbarMessage: $snackbarMessage
            ) {
                EmptyView()
            }
        }
    }

    private var activityLogSection: some View {
        Section {
            ActivityLogCard(snackbarMessage: $snackbarMessage)
        }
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

    /// Minimum width of the dashboard detail pane in the macOS split view.
    /// Below this width the content column would no longer accommodate the
    /// status card's address rows without truncating mid-identifier.
    private static let minDetailPaneWidth: CGFloat = 480
}
