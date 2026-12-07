// WalletCreationTestSupport.swift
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
import Testing

// ============================================================================
// MARK: - Mock: MockWalletOperations
// ============================================================================

/// Configurable mock for `WalletOperationsType` that also plays the kit.
///
/// The call returns `result` or throws `error`. `connection` is the fake kit's
/// connection, set independently of the return value: the call changes it only
/// through `connectionAfterCall`. Records the parameters it was called with so
/// tests can assert on them.
final class MockWalletOperations: WalletOperationsType, @unchecked Sendable {

    var result: OZCreateWalletResult?
    var error: Error?
    var connection: KitConnection = .disconnected
    var connectionAfterCall: KitConnection?
    /// Suspends the next call after it changed the connection, until released;
    /// a call cancelled meanwhile then throws `CancellationError`.
    var suspension: TestSuspension?
    private(set) var lastUserName: String?
    private(set) var lastAutoSubmit: Bool?
    private(set) var lastAutoFund: Bool?
    private(set) var lastNativeTokenContract: String?
    private(set) var callCount: Int = 0

    func createWallet(
        userName: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> OZCreateWalletResult {
        callCount += 1
        lastUserName = userName
        lastAutoSubmit = autoSubmit
        lastAutoFund = autoFund
        lastNativeTokenContract = nativeTokenContract
        if let connectionAfterCall { connection = connectionAfterCall }
        if let suspension {
            self.suspension = nil
            await suspension.suspend()
            try Task.checkCancellation()
        }
        if let error { throw error }
        guard let result else {
            preconditionFailure("MockWalletOperations: neither result nor error configured")
        }
        return result
    }
}

// ============================================================================
// MARK: - Mock: MockDemoTokenService
// ============================================================================

/// Configurable mock for `DemoTokenServiceType`.
final class MockDemoTokenService: DemoTokenServiceType, @unchecked Sendable {

    var result: DemoTokenResult?
    var error: Error?
    /// Suspends the next mint until released; a mint cancelled meanwhile then
    /// throws `CancellationError`.
    var suspension: TestSuspension?
    private(set) var lastRecipientContractId: String?
    private(set) var callCount: Int = 0

    func ensureTokenAndMint(recipientContractId: String) async throws -> DemoTokenResult {
        callCount += 1
        lastRecipientContractId = recipientContractId
        if let suspension {
            self.suspension = nil
            await suspension.suspend()
            try Task.checkCancellation()
        }
        if let error { throw error }
        guard let result else {
            preconditionFailure("MockDemoTokenService: neither result nor error configured")
        }
        return result
    }
}

// ============================================================================
// MARK: - Mock: MockSlowWalletOperations
// ============================================================================

/// A wallet operations mock that suspends for `delay` seconds before returning.
///
/// Used to verify re-entrancy guard behaviour: a second `createWallet(...)` call
/// issued while the first is suspended must receive `.creationFailed` immediately
/// without waiting for the slow mock to complete.
final class MockSlowWalletOperations: WalletOperationsType, @unchecked Sendable {

    var result: OZCreateWalletResult?
    var error: Error?
    private let delay: TimeInterval

    init(delay: TimeInterval) {
        self.delay = delay
    }

    func createWallet(
        userName: String,
        autoSubmit: Bool,
        autoFund: Bool,
        nativeTokenContract: String?
    ) async throws -> OZCreateWalletResult {
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        if let error { throw error }
        guard let result else {
            preconditionFailure("MockSlowWalletOperations: neither result nor error configured")
        }
        return result
    }
}

// ============================================================================
// MARK: - Test Error Stubs
// ============================================================================

struct MockCancelledError: Error, LocalizedError {
    var errorDescription: String? { "The operation was cancelled by the user." }
}

struct MockNetworkError: Error, LocalizedError {
    var errorDescription: String? { "Network unreachable: connection timeout." }
}

/// An error compared by identity, so a test can prove that a flow rethrows the
/// original instance.
final class ReferenceError: LocalizedError, Sendable {

    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

// ============================================================================
// MARK: - WalletCreationFixtures
// ============================================================================

/// Shared test-fixture builders for wallet creation tests.
@MainActor
enum WalletCreationFixtures {

    static let defaultContractId = "CABC1234567890123456789012345678901234567890123456789012"
    static let defaultCredentialId = "dGVzdC1jcmVkZW50aWFsLWlkLWZpeHR1cmU"
    static let tokenContractId = "CDEMOTOKEN123456789012345678901234567890123456789012345"

    /// A valid 65-byte secp256r1 uncompressed key (0x04 prefix + 64 zero bytes).
    static var validPublicKey: Data {
        var key = Data(count: 65)
        key[0] = 0x04
        return key
    }

    /// The kit connection to the wallet the default fixtures create.
    static let createdConnection = KitConnection(contractId: defaultContractId, credentialId: defaultCredentialId)

    /// The funding error the SDK returns in `fundResult` off testnet.
    static let fundingError = SmartAccountTransactionException.submissionFailed(
        reason: "fundWallet only works on testnet"
    )

    /// The confirmed-deployment message for ``fundingError``.
    static let fundingFailedMessage =
        "Deployment confirmed. A later step failed: Transaction submission failed: fundWallet only works on testnet"

    /// Returns a `OZCreateWalletResult` with a valid secp256r1 public key.
    static func validSdkResult(
        contractId: String = defaultContractId,
        credentialId: String = defaultCredentialId,
        deployed: Bool = true,
        fundResult: OZFundWalletResult? = nil
    ) -> OZCreateWalletResult {
        OZCreateWalletResult(
            credentialId: credentialId,
            contractId: contractId,
            publicKey: validPublicKey,
            signedTransactionXdr: "placeholder_xdr",
            fundResult: fundResult,
            transactionHash: deployed ? "abc123txhash" : nil
        )
    }

    /// Returns a `OZCreateWalletResult` whose 32-byte key fails the secp256r1 check.
    static func invalidKeyResult(deployed: Bool = false) -> OZCreateWalletResult {
        OZCreateWalletResult(
            credentialId: defaultCredentialId,
            contractId: defaultContractId,
            publicKey: Data(count: 32),
            signedTransactionXdr: "placeholder_xdr",
            transactionHash: deployed ? "abc123txhash" : nil
        )
    }

    /// Returns a `OZCreateWalletResult` with a 65-byte key starting with 0x02.
    static func wrongPrefixKeyResult() -> OZCreateWalletResult {
        var badKey = Data(count: 65)
        badKey[0] = 0x02
        return OZCreateWalletResult(
            credentialId: defaultCredentialId,
            contractId: defaultContractId,
            publicKey: badKey,
            signedTransactionXdr: "placeholder_xdr",
            transactionHash: nil
        )
    }

    /// The wallet the app is connected to before a creation.
    static let previousConnection = KitConnection(
        contractId: "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC",
        credentialId: "cHJldmlvdXMtY3JlZGVudGlhbA"
    )

    /// A DEMO mint result for ``tokenContractId``.
    static func mintedToken() -> DemoTokenResult {
        DemoTokenResult(
            tokenContractId: tokenContractId,
            amountMinted: DemoConfig.demoTokenMintAmount,
            alreadyExisted: false
        )
    }

    /// Connects the fake kit and `state` to ``previousConnection`` with
    /// balances and a pending-request badge.
    static func connectPreviousWallet(ops: MockWalletOperations, state: DemoState) {
        ops.connection = previousConnection
        state.applyConnection(previousConnection)
        state.setXlmBalance("12.0")
        state.setDemoTokenBalance("34.0")
        state.setPendingRequestCount(5)
    }

    /// Expects `state` to still show ``previousConnection`` with the values
    /// ``connectPreviousWallet(ops:state:)`` set.
    static func expectPreviousWallet(_ state: DemoState) {
        #expect(state.contractId == previousConnection.contractId)
        #expect(state.credentialId == previousConnection.credentialId)
        #expect(state.xlmBalance == "12.0")
        #expect(state.demoTokenBalance == "34.0")
        #expect(state.pendingRequestCount == 5)
    }

    /// Builds a `WalletCreationFlow` (without associated state/log references).
    static func makeFlow(
        walletOps: MockWalletOperations,
        tokenService: MockDemoTokenService? = nil
    ) -> WalletCreationFlow {
        makeFlowWithDeps(walletOps: walletOps, tokenService: tokenService).flow
    }

    /// Builds a flow along with its DemoState and ActivityLogState for inspection.
    ///
    /// The flow reads the mock's fake kit connection and refreshes balances
    /// through a `MainScreenFlow` backed by a `FakeBalanceFetcher`, so no call
    /// reaches the network.
    static func makeFlowWithDeps(
        walletOps: MockWalletOperations,
        tokenService: MockDemoTokenService? = nil,
        balances: FakeBalanceFetcher? = nil
    ) -> FlowTestDeps {
        let state = DemoState()
        let log = ActivityLogState()
        let fetcher = balances ?? FakeBalanceFetcher()
        let mainFlow = MainScreenFlow(demoState: state, activityLog: log, fetchBalance: fetcher.fetch)
        let flow = WalletCreationFlow(
            demoState: state,
            activityLog: log,
            walletOperations: walletOps,
            demoTokenService: tokenService,
            mainScreenFlow: mainFlow
        ) { walletOps.connection }
        return FlowTestDeps(flow: flow, state: state, log: log, balances: fetcher)
    }
}

/// Dependencies returned by `WalletCreationFixtures.makeFlowWithDeps`.
struct FlowTestDeps {
    let flow: WalletCreationFlow
    let state: DemoState
    let log: ActivityLogState
    let balances: FakeBalanceFetcher
}
