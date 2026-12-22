// EarlierWalletStore.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation

/// The app's own copy of a wallet from an earlier version of the app. It
/// outlives the SDK's session, which a connect the SDK refuses removes.
protocol EarlierWalletStoreType {

    func load() -> EarlierWallet?
    func save(_ wallet: EarlierWallet)
    func remove()
}

/// Keeps the wallet in `UserDefaults` as one value, so both identifiers are
/// written and removed together. Both are public; no key material is stored.
struct UserDefaultsEarlierWalletStore: EarlierWalletStoreType {

    private static let key = "earlier_wallet"
    private static let credentialIdField = "credentialId"
    private static let contractIdField = "contractId"

    func load() -> EarlierWallet? {
        guard let value = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String],
              let credentialId = value[Self.credentialIdField], !credentialId.isEmpty,
              let contractId = value[Self.contractIdField], !contractId.isEmpty else { return nil }
        return EarlierWallet(credentialId: credentialId, contractId: contractId)
    }

    func save(_ wallet: EarlierWallet) {
        UserDefaults.standard.set(
            [Self.credentialIdField: wallet.credentialId, Self.contractIdField: wallet.contractId],
            forKey: Self.key
        )
    }

    func remove() {
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}
