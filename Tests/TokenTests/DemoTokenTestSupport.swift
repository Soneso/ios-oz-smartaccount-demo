// DemoTokenTestSupport.swift
// SmartAccountDemoTests
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
#if canImport(UIKit)
@testable import SmartAccountDemoLib
#else
@testable import SmartAccountDemoMacLib
#endif
import stellarsdk

// ============================================================================
// MARK: - FakeTokenNetwork
// ============================================================================

/// Serves the network calls of `DemoTokenService` from memory and records them
/// in order.
///
/// The call at index `cancelAt` cancels the running task and then answers the
/// way a cancelled request does: an RPC failure, `URLError.cancelled` for
/// Friendbot, `CancellationError` for a wait. The call at index `failAt`
/// fails without a cancellation: an RPC call returns ``rpcFailure``, Friendbot
/// cannot be reached, and a wait, which fails only through cancellation, ends
/// normally.
final class FakeTokenNetwork: DemoTokenRPC, @unchecked Sendable {

    enum Call: Sendable {
        case getAccount, friendbot, wait, getContractData, simulate, send, getTransaction
    }

    /// The failure the RPC call at `failAt` returns; its message is "Internal RPC error".
    static let rpcFailure = SorobanRpcRequestError.errorResponse(
        error: SorobanRpcError(code: -32603, message: "Internal RPC error")
    )

    /// The smart account the tests mint to.
    static let recipient = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"

    private let adminFunded: Bool
    private let cancelAt: Int?
    private let failAt: Int?
    private let contractEntry: LedgerEntry
    private let simulation: SimulateTransactionResponse
    private let submission: SendTransactionResponse
    private var confirmations: [GetTransactionResponse]
    private(set) var calls: [Call] = []

    /// The sequence number of every submitted transaction, in order.
    private(set) var submittedSequences: [Int64] = []

    /// - Parameters:
    ///   - adminFunded: Whether the token admin account exists, so no Friendbot funding runs.
    ///   - cancelAt: The index of the call that cancels the task, or `nil`.
    ///   - failAt: The index of the call that fails, or `nil`.
    ///   - confirmations: The `getTransaction` answers in order; the last one
    ///     repeats. Defaults to one `SUCCESS`.
    init(
        adminFunded: Bool,
        cancelAt: Int? = nil,
        failAt: Int? = nil,
        confirmations: [String] = [FakeTokenNetwork.successConfirmation]
    ) throws {
        self.adminFunded = adminFunded
        self.cancelAt = cancelAt
        self.failAt = failAt
        contractEntry = try Self.decode(#"{"key":"","xdr":"","lastModifiedLedgerSeq":1}"#)
        simulation = try Self.decode(#"{"latestLedger":1}"#)
        submission = try Self.decode(
            #"{"hash":"fake-hash","status":"PENDING","latestLedger":1,"latestLedgerCloseTime":"0"}"#
        )
        self.confirmations = try confirmations.map { try Self.decode($0) }
    }

    static let successConfirmation =
        #"{"status":"SUCCESS","latestLedger":1,"latestLedgerCloseTime":"0","oldestLedger":1}"#

    static let pendingConfirmation =
        #"{"status":"NOT_FOUND","latestLedger":1,"latestLedgerCloseTime":"0","oldestLedger":1}"#

    /// A `FAILED` confirmation whose result XDR is `resultXdr`.
    static func failedConfirmation(resultXdr: String) -> String {
        #"{"status":"FAILED","resultXdr":""# + resultXdr +
            #"","latestLedger":1,"latestLedgerCloseTime":"0","oldestLedger":1}"#
    }

    /// The base64 result of a failed transaction whose one host function
    /// failed with `result`.
    static func failedHostFunctionResult(_ result: InvokeHostFunctionResultXDR) throws -> String {
        let transactionResult = TransactionResultXDR(
            feeCharged: 100,
            result: .failed([.tr(.invokeHostFunctionResult(result))])
        )
        return Data(try XDREncoder.encode(transactionResult)).base64EncodedString()
    }

    /// Every call of one `ensureTokenAndMint` run against an existing token contract.
    static func fullRun(adminFunded: Bool) -> [Call] {
        let funding: [Call] = adminFunded ? [.getAccount] : [.getAccount, .friendbot, .wait]
        return funding + [.getContractData, .getAccount, .simulate, .send, .wait, .getTransaction]
    }

    /// The network to inject into `DemoTokenService`.
    var network: DemoTokenNetwork {
        DemoTokenNetwork(
            makeRPC: { _ in self },
            load: { url in try self.load(url) },
            sleep: { _ in try self.wait() }
        )
    }

    func getAccount(accountId: String) async -> GetAccountResponseEnum {
        let isMissingAdmin = !adminFunded && !calls.contains(.getAccount)
        if let failure = record(.getAccount) {
            return .failure(error: failure)
        }
        // Every read returns the next sequence number, as after a submission.
        let sequence = Int64(calls.filter { $0 == .getAccount }.count)
        guard !isMissingAdmin, let account = try? Account(accountId: accountId, sequenceNumber: sequence) else {
            return .failure(error: Self.accountNotFound)
        }
        return .success(response: account)
    }

    func getContractData(
        contractId: String,
        key: SCValXDR,
        durability: ContractDataDurability
    ) async -> GetContractDataResponseEnum {
        if let failure = record(.getContractData) {
            return .failure(error: failure)
        }
        return .success(response: contractEntry)
    }

    func simulateTransaction(simulateTxRequest: SimulateTransactionRequest) async -> SimulateTransactionResponseEnum {
        if let failure = record(.simulate) {
            return .failure(error: failure)
        }
        return .success(response: simulation)
    }

    func sendTransaction(transaction: Transaction) async -> SendTransactionResponseEnum {
        if let failure = record(.send) {
            return .failure(error: failure)
        }
        submittedSequences.append(transaction.transactionXDR.seqNum)
        return .success(response: submission)
    }

    func getTransaction(transactionHash: String) async -> GetTransactionResponseEnum {
        if let failure = record(.getTransaction) {
            return .failure(error: failure)
        }
        let confirmation = confirmations[0]
        if confirmations.count > 1 { confirmations.removeFirst() }
        return .success(response: confirmation)
    }

    private func load(_ url: URL) throws -> (Data, URLResponse) {
        if record(.friendbot) != nil {
            throw URLError(Task.isCancelled ? .cancelled : .cannotConnectToHost)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            throw URLError(.badServerResponse)
        }
        return (Data(), response)
    }

    private func wait() throws {
        if record(.wait) != nil {
            try Task.checkCancellation()
        }
    }

    /// Records `call` and returns the failure it answers with, or `nil`; at
    /// index `cancelAt` it cancels the running task first.
    private func record(_ call: Call) -> SorobanRpcRequestError? {
        calls.append(call)
        let index = calls.count - 1
        if index == cancelAt {
            withUnsafeCurrentTask { $0?.cancel() }
            return Self.cancelledRequest
        }
        return index == failAt ? Self.rpcFailure : nil
    }

    private static let cancelledRequest = SorobanRpcRequestError.requestFailed(message: "The request was cancelled.")

    private static let accountNotFound = SorobanRpcRequestError.requestFailed(message: "Account not found.")

    private static func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
