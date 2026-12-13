// DemoTokenService.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// MARK: - DemoTokenServiceType

/// Abstraction over `DemoTokenService` used by the demo flows.
///
/// Exists as a protocol so unit tests can inject a mock without running real
/// network operations. The production implementation is `DemoTokenService`
/// itself via the conformance declared below.
public protocol DemoTokenServiceType: Sendable {

    /// Ensures the DEMO token contract is deployed and mints DEMO tokens to the
    /// recipient contract.
    func ensureTokenAndMint(recipientContractId: String) async throws -> DemoTokenResult
}

// MARK: - DemoTokenService

/// Manages the deterministic DEMO token for the Smart Account Demo.
///
/// The contract address is fully deterministic from the deployer keypair and salt.
/// Deploy is idempotent; mint is additive. Refuses to operate on non-testnet networks.
public final class DemoTokenService: Sendable {

    // MARK: - Configuration

    let rpcURL: String
    let networkPassphrase: String
    private let network: DemoTokenNetwork

    // MARK: - Init

    /// Creates a `DemoTokenService`.
    /// - Throws: `DemoTokenServiceError.notTestnet` when the passphrase does not match testnet.
    public convenience init(rpcURL: String, networkPassphrase: String) throws {
        try self.init(rpcURL: rpcURL, networkPassphrase: networkPassphrase, network: .live)
    }

    /// Creates a `DemoTokenService` that reaches the network through `network`.
    /// - Throws: `DemoTokenServiceError.notTestnet` when the passphrase does not match testnet.
    init(rpcURL: String, networkPassphrase: String, network: DemoTokenNetwork) throws {
        guard networkPassphrase == "Test SDF Network ; September 2015" else {
            throw DemoTokenServiceError.notTestnet
        }
        self.rpcURL = rpcURL
        self.networkPassphrase = networkPassphrase
        self.network = network
    }

    // MARK: - Public API

    /// Ensures the DEMO token contract is deployed and mints DEMO to the recipient contract.
    /// Deploy is idempotent; mint is additive. Throws `DemoTokenServiceError` on failure.
    public func ensureTokenAndMint(recipientContractId: String) async throws -> DemoTokenResult {

        let adminKeyPair = try deriveAdminKeyPair()
        let salt = deriveSalt()
        let server = network.makeRPC(rpcURL)
        let tokenContractId = try deriveContractAddress(
            deployerPublicKey: adminKeyPair.accountId,
            salt: salt
        )
        try await fundAdminIfNeeded(adminId: adminKeyPair.accountId, server: server)
        let alreadyExisted = try await contractExists(contractId: tokenContractId, server: server)
        if !alreadyExisted {
            try await uploadWasm(adminKeyPair: adminKeyPair, server: server)
            try await deployContract(
                adminKeyPair: adminKeyPair,
                salt: salt,
                expectedAddress: tokenContractId,
                server: server
            )
        }
        try await mintTokens(
            to: recipientContractId,
            adminKeyPair: adminKeyPair,
            tokenContractId: tokenContractId,
            server: server
        )

        return DemoTokenResult(
            tokenContractId: tokenContractId,
            amountMinted: DemoConfig.demoTokenMintAmount,
            alreadyExisted: alreadyExisted
        )
    }

    // MARK: - Deterministic derivation (public for tests)

    /// Derives the deterministic DEMO token contract C-address.
    ///
    /// Pure computation — no network call. Identical inputs always produce the
    /// same output on every platform.
    public static func deriveContractAddress() throws -> String {
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )
        let adminKeyPair = try service.deriveAdminKeyPair()
        let salt = service.deriveSalt()
        return try service.deriveContractAddress(
            deployerPublicKey: adminKeyPair.accountId,
            salt: salt
        )
    }

    /// Derives the DEMO token admin keypair via SHA-256(`DemoConfig.demoTokenAdminSeed`).
    public func deriveAdminKeyPair() throws -> KeyPair {
        let seedData = Data(DemoConfig.demoTokenAdminSeed.utf8)
        let hashBytes = seedData.sha256Hash
        do {
            return try KeyPair(seed: Seed(bytes: [UInt8](hashBytes)))
        } catch {
            throw DemoTokenServiceError.adminKeyDerivationFailed(
                reason: error.localizedDescription
            )
        }
    }

    /// Returns the 32-byte deployment salt: SHA-256(`DemoConfig.demoTokenSaltSeed`).
    public func deriveSalt() -> Data {
        let saltData = Data(DemoConfig.demoTokenSaltSeed.utf8)
        return saltData.sha256Hash
    }

    /// Derives the deterministic Soroban C-address for the given deployer and salt.
    /// Protocol: networkId = SHA-256(passphrase), preimage = ContractID XDR, contractId = SHA-256(preimage).
    public func deriveContractAddress(deployerPublicKey: String, salt: Data) throws -> String {

        let networkIdBytes = Data(networkPassphrase.utf8).sha256Hash
        let deployerAddress: SCAddressXDR
        do {
            deployerAddress = try SCAddressXDR(accountId: deployerPublicKey)
        } catch {
            throw DemoTokenServiceError.adminKeyDerivationFailed(
                reason: "Invalid deployer key \(deployerPublicKey): \(error.localizedDescription)"
            )
        }
        let fromAddress = ContractIDPreimageFromAddressXDR(
            address: deployerAddress,
            salt: Uint256XDR(salt)
        )
        let preimage = HashIDPreimageXDR.contractID(HashIDPreimageContractIDXDR(
            networkID: HashXDR(networkIdBytes),
            contractIDPreimage: ContractIDPreimageXDR.fromAddress(fromAddress)
        ))
        let encodedPreimage: Data
        do {
            encodedPreimage = Data(try XDREncoder.encode(preimage))
        } catch {
            throw DemoTokenServiceError.deployFailed(
                reason: "Failed to XDR-encode contract ID preimage: \(error.localizedDescription)"
            )
        }
        do {
            return try encodedPreimage.sha256Hash.encodeContractId()
        } catch {
            throw DemoTokenServiceError.deployFailed(
                reason: "Failed to StrKey-encode contract ID: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Private helpers

    /// Funds the admin via FriendBot if it does not exist on testnet.
    ///
    /// - Throws: `CancellationError` only; a failed funding leaves the later
    ///   steps to report the missing account.
    private func fundAdminIfNeeded(adminId: String, server: any DemoTokenRPC) async throws {
        let accountResponse = await server.getAccount(accountId: adminId)
        try Task.checkCancellation()
        guard case .failure = accountResponse else { return }
        let funded = try await friendbotFund(accountId: adminId)
        if funded {
            try await network.sleep(5_000_000_000)
        }
    }

    /// Returns `true` if FriendBot responded with a 2xx status.
    ///
    /// - Throws: `CancellationError` only; every other failure returns `false`.
    private func friendbotFund(accountId: String) async throws -> Bool {
        guard let escaped = accountId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://friendbot.stellar.org/?addr=\(escaped)") else {
            return false
        }
        do {
            let (_, response) = try await network.load(url)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<300).contains(http.statusCode)
        } catch {
            // URLSession reports a cancelled task as URLError.cancelled.
            try Task.checkCancellation()
            return false
        }
    }

    /// Returns true if the contract instance ledger entry exists on-chain.
    ///
    /// - Throws: `CancellationError` only.
    private func contractExists(contractId: String, server: any DemoTokenRPC) async throws -> Bool {
        let result = await server.getContractData(
            contractId: contractId,
            key: .ledgerKeyContractInstance,
            durability: .persistent
        )
        try Task.checkCancellation()
        switch result {
        case .success:
            return true
        case .failure:
            return false
        }
    }

    /// Uploads the token WASM binary to the network (install step). Idempotent.
    private func uploadWasm(adminKeyPair: KeyPair, server: any DemoTokenRPC) async throws {
        let wasmBytes: Data
        do {
            wasmBytes = try WasmResource.load(named: "soroban_token_contract")
        } catch {
            throw DemoTokenServiceError.deployFailed(
                reason: "Could not load soroban_token_contract.wasm from bundle: \(error.localizedDescription)"
            )
        }
        let uploadOp: InvokeHostFunctionOperation
        do {
            uploadOp = try InvokeHostFunctionOperation.forUploadingContractWasm(contractCode: wasmBytes)
        } catch {
            throw DemoTokenServiceError.deployFailed(
                reason: "Failed to build WASM upload operation: \(error.localizedDescription)"
            )
        }
        try await simulateSignSubmit(
            operation: uploadOp,
            adminKeyPair: adminKeyPair,
            server: server,
            errorContext: "WASM upload"
        )
    }

    /// Deploys the token contract via `CreateContractV2` with SEP-41 constructor args.
    private func deployContract(
        adminKeyPair: KeyPair,
        salt: Data,
        expectedAddress: String,
        server: any DemoTokenRPC
    ) async throws {
        let wasmBytes = try WasmResource.load(named: "soroban_token_contract")
        let wasmIdHex = wasmBytes.sha256Hash.map { String(format: "%02x", $0) }.joined()
        let adminAddress = try SCAddressXDR(accountId: adminKeyPair.accountId)
        let constructorArgs: [SCValXDR] = [
            .address(adminAddress),
            .u32(UInt32(DemoConfig.demoTokenDecimals)),
            .string(DemoConfig.demoTokenName),
            .string(DemoConfig.demoTokenSymbol)
        ]
        let deployOp: InvokeHostFunctionOperation
        do {
            deployOp = try InvokeHostFunctionOperation.forCreatingContractWithConstructor(
                wasmId: wasmIdHex,
                address: adminAddress,
                constructorArguments: constructorArgs,
                salt: WrappedData32(salt)
            )
        } catch {
            throw DemoTokenServiceError.deployFailed(
                reason: "Failed to build deploy operation: \(error.localizedDescription)"
            )
        }
        try await simulateSignSubmit(
            operation: deployOp,
            adminKeyPair: adminKeyPair,
            server: server,
            errorContext: "contract deploy"
        )
    }

    /// Mints DEMO tokens to the given recipient contract via SEP-41 `mint(to, amount)`.
    ///
    /// Submits a second, newly built and simulated mint once when the first
    /// confirmed result is `insufficient_refundable_fee`. Every other failure,
    /// a timeout included, is thrown without a second submission.
    private func mintTokens(
        to recipientContractId: String,
        adminKeyPair: KeyPair,
        tokenContractId: String,
        server: any DemoTokenRPC
    ) async throws {
        let mintOp = try mintOperation(to: recipientContractId, tokenContractId: tokenContractId)
        do {
            try await simulateSignSubmit(
                operation: mintOp,
                adminKeyPair: adminKeyPair,
                server: server,
                errorContext: "mint"
            )
        } catch DemoTokenServiceError.insufficientRefundableFee {
            // why: every demo user shares the admin account and the token, so the
            // state the simulation measured can change before the mint applies.
            try await simulateSignSubmit(
                operation: mintOp,
                adminKeyPair: adminKeyPair,
                server: server,
                errorContext: "mint"
            )
        }
    }

    /// Builds the SEP-41 `mint(to, amount)` invocation for the recipient contract.
    private func mintOperation(
        to recipientContractId: String,
        tokenContractId: String
    ) throws -> InvokeHostFunctionOperation {
        let toAddress: SCAddressXDR
        do {
            toAddress = try SCAddressXDR(contractId: recipientContractId)
        } catch {
            throw DemoTokenServiceError.mintFailed(
                reason: "Invalid recipient contract address \(recipientContractId): \(error.localizedDescription)"
            )
        }
        let mintArgs: [SCValXDR] = [
            .address(toAddress),
            .i128(Int128PartsXDR(hi: 0, lo: UInt64(DemoConfig.demoTokenMintAmount)))
        ]
        do {
            return try InvokeHostFunctionOperation.forInvokingContract(
                contractId: tokenContractId,
                functionName: "mint",
                functionArguments: mintArgs
            )
        } catch {
            throw DemoTokenServiceError.mintFailed(
                reason: "Failed to build mint operation: \(error.localizedDescription)"
            )
        }
    }

}

// MARK: - DemoTokenService transaction helpers

private extension DemoTokenService {

    /// Fetches account, builds transaction, simulates, applies, signs, and submits.
    func simulateSignSubmit(
        operation: stellarsdk.Operation,
        adminKeyPair: KeyPair,
        server: any DemoTokenRPC,
        errorContext: String
    ) async throws {
        let account = try await fetchAccount(adminKeyPair.accountId, server: server)
        let transaction = try buildTransaction(sourceAccount: account, operation: operation)
        let simulation = try await simulate(transaction: transaction, server: server)
        try applySimulation(simulation, to: transaction)
        try transaction.sign(keyPair: adminKeyPair, network: .custom(passphrase: networkPassphrase))
        try await submitAndWait(transaction: transaction, server: server, errorContext: errorContext)
    }

    func fetchAccount(_ accountId: String, server: any DemoTokenRPC) async throws -> Account {
        let result = await server.getAccount(accountId: accountId)
        try Task.checkCancellation()
        switch result {
        case .success(let account):
            return account
        case .failure(let error):
            throw DemoTokenServiceError.deployFailed(
                reason: "Could not fetch account \(accountId): \(rpcFailureMessage(error))"
            )
        }
    }

    func buildTransaction(
        sourceAccount: Account,
        operation: stellarsdk.Operation
    ) throws -> Transaction {
        do {
            return try Transaction(
                sourceAccount: sourceAccount,
                operations: [operation],
                memo: Memo.none,
                maxOperationFee: StellarProtocolConstants.MIN_BASE_FEE
            )
        } catch {
            throw DemoTokenServiceError.deployFailed(
                reason: "Failed to build transaction: \(error.localizedDescription)"
            )
        }
    }

    func simulate(
        transaction: Transaction,
        server: any DemoTokenRPC
    ) async throws -> SimulateTransactionResponse {
        // This direct-RPC path submits with the admin keypair as source and never
        // goes through the relayer, so it keeps the SDK's upgraded-auth default.
        let request = SimulateTransactionRequest(transaction: transaction)
        let result = await server.simulateTransaction(simulateTxRequest: request)
        try Task.checkCancellation()
        switch result {
        case .success(let response):
            if let simError = response.error {
                throw DemoTokenServiceError.deployFailed(reason: "Simulation error: \(simError)")
            }
            return response
        case .failure(let error):
            throw DemoTokenServiceError.deployFailed(
                reason: "Simulation failed: \(rpcFailureMessage(error))"
            )
        }
    }

    /// Applies simulation results to a transaction: footprint, auth entries, resource fee.
    func applySimulation(
        _ simulation: SimulateTransactionResponse,
        to transaction: Transaction
    ) throws {
        if let data = simulation.transactionData {
            transaction.setSorobanTransactionData(data: data)
        }
        transaction.setSorobanAuth(auth: simulation.sorobanAuth ?? [])
        if let minResourceFee = simulation.minResourceFee {
            transaction.addResourceFee(resourceFee: minResourceFee)
        }
    }

    /// Submits a signed transaction and polls until confirmed or failed.
    func submitAndWait(
        transaction: Transaction,
        server: any DemoTokenRPC,
        errorContext: String
    ) async throws {
        let txHash = try await sendTransaction(transaction, server: server, errorContext: errorContext)
        try await pollForConfirmation(txHash: txHash, server: server, errorContext: errorContext)
    }

    /// Sends a transaction and returns the transaction hash on success.
    func sendTransaction(
        _ transaction: Transaction,
        server: any DemoTokenRPC,
        errorContext: String
    ) async throws -> String {
        let sendResult = await server.sendTransaction(transaction: transaction)
        try Task.checkCancellation()
        switch sendResult {
        case .success(let response):
            if let errorXdr = response.errorResultXdr {
                throw DemoTokenServiceError.deployFailed(
                    reason: "\(errorContext) rejected by network: \(errorXdr)"
                )
            }
            return response.transactionId
        case .failure(let error):
            throw DemoTokenServiceError.deployFailed(
                reason: "\(errorContext) submission failed: \(rpcFailureMessage(error))"
            )
        }
    }

    /// Polls every 2 seconds for up to 30 attempts until the transaction is confirmed.
    func pollForConfirmation(
        txHash: String,
        server: any DemoTokenRPC,
        errorContext: String
    ) async throws {
        let maxAttempts = 30
        for _ in 0..<maxAttempts {
            try await network.sleep(2_000_000_000)
            let txResult = await server.getTransaction(transactionHash: txHash)
            try Task.checkCancellation()
            guard case .success(let status) = txResult else { continue }
            switch status.status {
            case GetTransactionResponse.STATUS_SUCCESS:
                return
            case GetTransactionResponse.STATUS_FAILED:
                if Self.isInsufficientRefundableFee(status.resultXdr) {
                    throw DemoTokenServiceError.insufficientRefundableFee(operation: errorContext, hash: txHash)
                }
                throw DemoTokenServiceError.deployFailed(
                    reason: "\(errorContext) failed on-chain: \(status.resultXdr ?? "no detail")"
                )
            default:
                continue
            }
        }
        throw DemoTokenServiceError.deployFailed(
            reason: "\(errorContext) confirmation timed out after \(maxAttempts * 2) seconds"
        )
    }

    /// Returns `true` when `resultXdr` decodes to a failed transaction whose one
    /// host function failed with `insufficient_refundable_fee`.
    static func isInsufficientRefundableFee(_ resultXdr: String?) -> Bool {
        guard let resultXdr,
              let result = try? TransactionResultXDR.fromXdr(base64: resultXdr),
              case .failed(let operations) = result.result,
              operations.count == 1,
              case .tr(.invokeHostFunctionResult(.insufficientRefundableFee)) = operations[0] else {
            return false
        }
        return true
    }
}

// MARK: - DemoTokenService + DemoTokenServiceType conformance

extension DemoTokenService: DemoTokenServiceType {}

// ============================================================================
// MARK: - Shared service factory
// ============================================================================

/// Builds a `DemoTokenServiceType` from `DemoConfig`.
///
/// Used at every `MainScreenFlow(...)` and `WalletCreationFlow(...)`
/// construction site so all three deploy entry points (auto-deploy creation
/// path, Deploy Now on the creation result, Retry Deploy under Pending
/// Deployments) operate on a single `DemoTokenService` configuration. Returns `nil` when the configured network
/// passphrase is not Stellar testnet — the service refuses to instantiate
/// outside testnet to keep the publicly-derivable admin keypair from being
/// used on a network with real value. A non-fatal info entry is appended to
/// `activityLog` when the service cannot be built, so the demo screens fall
/// back to the deploy-only path without surfacing an error banner.
///
/// - Parameter activityLog: Log to receive the non-fatal info entry when the
///   service cannot be constructed. Pass the screen's shared `ActivityLogState`.
/// - Returns: A `DemoTokenServiceType` on success, or `nil` when the service
///   cannot be built (non-testnet or other configuration failure).
@MainActor
public func makeDemoTokenService(activityLog: ActivityLogState) -> (any DemoTokenServiceType)? {
    do {
        return try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )
    } catch {
        activityLog.info("Demo token service unavailable: \(ActivityLogState.redact(actionableMessage(for: error)))")
        return nil
    }
}

// ============================================================================
// MARK: - provisionDemoTokens
// ============================================================================

/// Orchestrates the DEMO-token deploy + mint for `recipientContractId`.
///
/// Shared by all deploy entry points so each one reports identical activity-log
/// lines, writes the same `DemoState` updates, and chains the same balance
/// refresh on success:
/// - Auto-deploy path in `WalletCreationFlow.createWallet(autoSubmit: true)`.
/// - Deploy Now on the creation result, through
///   `MainScreenFlow.deployPendingAndProvision`.
/// - Retry Deploy under Pending Deployments, through
///   `WalletConnectionFlow.retryPendingDeploy`.
///
/// Behaviour:
/// - When `service` is `nil` the function returns an empty provisioning at
///   once. The caller chose not to provision (e.g. service unavailable on a
///   non-testnet build).
/// - On entry an info line `"Minting DEMO tokens..."` is appended.
/// - On success the DEMO token contract id is recorded via
///   `DemoState.setDemoTokenContractId(_:)`, `onRefreshBalances()` is awaited
///   so the DEMO balance label populates immediately, and the post-refresh
///   value of `DemoState.demoTokenBalance` is returned as the balance.
/// - On failure the line `"DEMO mint failed: <detail>"` is appended to the log
///   and returned as the mint error, where `<detail>` is derived from
///   `actionableMessage(for:)` and passed through `ActivityLogState.redact(_:)`.
///   The failure is non-fatal, so the deploy success the caller already
///   reported is preserved.
/// - Task cancellation propagates unchanged, from the mint and from the refresh.
///
/// - Parameters:
///   - service: Optional shared `DemoTokenServiceType`. When `nil` the function
///     is a no-op.
///   - demoState: Shared observable demo state mutated on success.
///   - activityLog: Shared append-only log receiving the entry lines.
///   - onRefreshBalances: Async callback invoked on success after the contract
///     id is written; it throws only `CancellationError`.
///   - recipientContractId: C-address of the freshly deployed smart account
///     that should receive the minted DEMO tokens.
/// - Returns: The DEMO balance after the post-mint refresh, or the mint failure.
/// - Throws: `CancellationError` when the task is cancelled.
@MainActor
@discardableResult
public func provisionDemoTokens(
    service: (any DemoTokenServiceType)?,
    demoState: DemoState,
    activityLog: ActivityLogState,
    onRefreshBalances: () async throws -> Void,
    recipientContractId: String
) async throws -> DemoTokenProvisioning {
    guard let service else { return DemoTokenProvisioning() }

    activityLog.info("Minting DEMO tokens...")
    do {
        let tokenResult = try await service.ensureTokenAndMint(
            recipientContractId: recipientContractId
        )
        demoState.setDemoTokenContractId(tokenResult.tokenContractId)
        let shortAddr = truncateAddress(recipientContractId)
        let shortToken = truncateAddress(tokenResult.tokenContractId)
        activityLog.success(
            "DEMO tokens minted to \(shortAddr). Contract: \(shortToken)"
        )
        try await onRefreshBalances()
        return DemoTokenProvisioning(balance: demoState.demoTokenBalance)
    } catch let error as CancellationError {
        throw error
    } catch {
        let mintError = "DEMO mint failed: \(ActivityLogState.redact(actionableMessage(for: error)))"
        activityLog.error(mintError)
        return DemoTokenProvisioning(mintError: mintError)
    }
}

/// Outcome of ``provisionDemoTokens(service:demoState:activityLog:onRefreshBalances:recipientContractId:)``.
public struct DemoTokenProvisioning: Sendable, Equatable {

    /// DEMO balance after the post-mint refresh; `nil` when no mint ran, the
    /// mint failed, or the balance is unavailable.
    public let balance: String?

    /// The readable mint failure, starting with `DEMO mint failed:`; `nil`
    /// when the mint succeeded or did not run.
    public let mintError: String?

    /// Creates an outcome.
    public init(balance: String? = nil, mintError: String? = nil) {
        self.balance = balance
        self.mintError = mintError
    }
}
