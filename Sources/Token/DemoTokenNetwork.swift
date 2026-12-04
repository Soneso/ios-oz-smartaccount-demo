// DemoTokenNetwork.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - DemoTokenRPC
// ============================================================================

/// The Soroban RPC calls `DemoTokenService` makes. `SorobanServer` conforms.
protocol DemoTokenRPC: Sendable {
    func getAccount(accountId: String) async -> GetAccountResponseEnum
    func getContractData(
        contractId: String,
        key: SCValXDR,
        durability: ContractDataDurability
    ) async -> GetContractDataResponseEnum
    func simulateTransaction(simulateTxRequest: SimulateTransactionRequest) async -> SimulateTransactionResponseEnum
    func sendTransaction(transaction: Transaction) async -> SendTransactionResponseEnum
    func getTransaction(transactionHash: String) async -> GetTransactionResponseEnum
}

extension SorobanServer: DemoTokenRPC {}

// ============================================================================
// MARK: - DemoTokenNetwork
// ============================================================================

/// The network access and waiting of `DemoTokenService`.
struct DemoTokenNetwork: Sendable {

    /// Creates the RPC client for an endpoint URL.
    let makeRPC: @Sendable (_ rpcURL: String) -> any DemoTokenRPC

    /// Loads a URL; used for the Friendbot funding request.
    let load: @Sendable (_ url: URL) async throws -> (Data, URLResponse)

    /// Waits for the given nanoseconds; throws `CancellationError` when the task is cancelled.
    let sleep: @Sendable (_ nanoseconds: UInt64) async throws -> Void

    /// Testnet RPC through `SorobanServer`, Friendbot through `URLSession`, waits through `Task.sleep`.
    static let live = Self(
        makeRPC: { SorobanServer(endpoint: $0) },
        load: { try await URLSession.shared.data(from: $0) },
        sleep: { try await Task.sleep(nanoseconds: $0) }
    )
}
