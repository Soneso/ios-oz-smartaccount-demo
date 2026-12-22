// EarlierWalletView.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import SwiftUI

/// The wallet from an earlier version of the app and the button that connects
/// it, shown on the disconnected dashboard of both platforms.
struct EarlierWalletView: View {

    let wallet: EarlierWallet

    @EnvironmentObject private var demoState: DemoState
    @EnvironmentObject private var activityLog: ActivityLogState

    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: Tokens.insetPadding) {
            Text(truncateContractAddress(wallet.contractId))
                .font(Typography.metadata.monospaced())
                .lineLimit(1)

            Text("This device has a wallet from an earlier version of the app. Connect to it.")
                .font(Typography.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            LoadingButton("Connect to Your Wallet", loadingLabel: "Connecting...") {
                try await connect()
            } onError: { error in
                handleConnectionError(error, activityLog: activityLog) { errorMessage = $0 }
            }

            if let errorMessage {
                InlineErrorBanner(message: errorMessage)
            }
        }
    }

    @MainActor
    private func connect() async throws {
        errorMessage = nil
        let flow = DemoFlowFactory.makeWalletConnectionFlow(demoState: demoState, activityLog: activityLog)
        if try await flow.connectEarlierWallet() == nil {
            errorMessage = "Could not connect to your wallet"
        }
    }
}
