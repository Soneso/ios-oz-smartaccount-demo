// SignerPickerModel+Wallet.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation

// ============================================================================
// MARK: - SignerPickerModel: row transitions (wallet)
// ============================================================================

extension SignerPickerModel {

    /// Drives the wallet pairing flow for the row at `index`.
    ///
    /// Transitions: `.none` → `.walletConnecting` → `.walletConnected`,
    /// `.walletError`, or back to `.none` on a silent cancel.
    func connectWallet(at index: Int) async {
        guard rows.indices.contains(index) else { return }
        guard let connector = walletConnector else { return }
        guard let expectedAddress = rows[index].delegatedAddress else { return }

        rows[index].auth = .walletConnecting

        do {
            try await connector.connect()
        } catch let error as WalletConnectorError {
            rows[index].auth = .walletError(error.errorDescription ?? "Wallet connection failed.")
            return
        } catch {
            rows[index].auth = .walletError(error.localizedDescription)
            return
        }

        guard let connectedAddress = connector.connectedAddress else {
            // No session surfaced — treat as a silent cancellation.
            rows[index].auth = .none
            return
        }

        guard connectedAddress == expectedAddress else {
            await connector.disconnect()
            rows[index].auth = .walletError(
                "Connected wallet address does not match this signer. Disconnected."
            )
            return
        }

        rows[index].auth = .walletConnected
        rows[index].isSelected = true
    }

    /// Tears down the active wallet session and returns the row to `.none`.
    func disconnectWallet(at index: Int) async {
        guard rows.indices.contains(index) else { return }
        await walletConnector?.disconnect()
        rows[index].auth = .none
        rows[index].isSelected = false
    }
}
