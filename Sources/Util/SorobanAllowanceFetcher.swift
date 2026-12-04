// SorobanAllowanceFetcher.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - SorobanAllowanceFetcher
// ============================================================================

/// Production `AllowanceFetcherType` backed by `SorobanServer.simulateTransaction`.
///
/// Calls SEP-41 `allowance(from, spender)` against the supplied token contract
/// using a deterministic well-known testnet source account as the simulation
/// envelope source. The on-chain entry returns an `i128`; the result is
/// formatted as a decimal string via ``formatSmallestUnitsAsDecimal(_:)`` —
/// a token-agnostic alias used here so the formatting call reads correctly
/// at the DEMO-token call site (the allowance is expressed in the token's
/// smallest unit, not in XLM). Simulation failures are caught by
/// `fetchAllowance`, which returns `nil`.
///
/// A short-lived `SorobanServer` is created from `DemoConfig.rpcURL` for each
/// call and discarded after the simulation completes.
public struct SorobanAllowanceFetcher: AllowanceFetcherType, Sendable {

    private let simulateCall: SACBalanceFetcher.SimulationCall

    /// Creates a fetcher. RPC calls target `DemoConfig.rpcURL`.
    public init() {
        self.init { request in
            await SorobanServer(endpoint: DemoConfig.rpcURL).simulateTransaction(simulateTxRequest: request)
        }
    }

    /// Creates a fetcher that sends its simulations through `simulate`.
    init(simulate: @escaping SACBalanceFetcher.SimulationCall) {
        simulateCall = simulate
    }

    public func fetchAllowance(
        tokenContract: String,
        smartAccountContractId: String,
        spenderAddress: String
    ) async -> String? {
        let baseUnits: Int128
        do {
            baseUnits = try await simulate(
                tokenContract: tokenContract,
                smartAccountContractId: smartAccountContractId,
                spenderAddress: spenderAddress
            )
        } catch {
            return nil
        }
        return formatSmallestUnitsAsDecimal(baseUnits)
    }

    // -------------------------------------------------------------------------
    // MARK: - Simulation
    // -------------------------------------------------------------------------

    /// Simulates `allowance(from, spender)` and returns the allowance in the
    /// token's smallest unit.
    ///
    /// - Throws: `BalanceFetchError.simulationFailed` with the RPC or contract
    ///   message; `StellarSDKError` variants for malformed addresses.
    func simulate(
        tokenContract: String,
        smartAccountContractId: String,
        spenderAddress: String
    ) async throws -> Int128 {
        let transaction = try buildSimulationTransaction(
            tokenContract: tokenContract,
            smartAccountContractId: smartAccountContractId,
            spenderAddress: spenderAddress
        )
        let simResponse = await simulateCall(SimulateTransactionRequest(transaction: transaction))
        switch simResponse {
        case .failure(let rpcError):
            throw BalanceFetchError.simulationFailed(reason: rpcFailureMessage(rpcError))
        case .success(let simulation):
            if let simError = simulation.error {
                throw BalanceFetchError.simulationFailed(reason: simError)
            }
            guard let firstResult = simulation.results?.first, let scVal = firstResult.value else {
                return 0
            }
            return try SACBalanceFetcher.extractI128AsInt128(from: scVal)
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Private
    // -------------------------------------------------------------------------

    private func buildSimulationTransaction(
        tokenContract: String,
        smartAccountContractId: String,
        spenderAddress: String
    ) throws -> Transaction {
        let trimmedSpender = spenderAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let spenderAddr: SCAddressXDR = try trimmedSpender.isValidEd25519PublicKey()
            ? SCAddressXDR(accountId: trimmedSpender)
            : SCAddressXDR(contractId: trimmedSpender)
        let fromAddr = try SCAddressXDR(contractId: smartAccountContractId)
        let invokeArgs = InvokeContractArgsXDR(
            contractAddress: try SCAddressXDR(contractId: tokenContract),
            functionName: "allowance",
            args: [.address(fromAddr), .address(spenderAddr)]
        )
        let invokeOp = InvokeHostFunctionOperation(
            hostFunction: HostFunctionXDR.invokeContract(invokeArgs),
            auth: []
        )
        let sourceAccount = try Account(
            accountId: SACBalanceFetcher.simulationSourceAddress,
            sequenceNumber: 0
        )
        return try Transaction(
            sourceAccount: sourceAccount,
            operations: [invokeOp],
            memo: Memo.none
        )
    }

}
