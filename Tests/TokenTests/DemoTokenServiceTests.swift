// DemoTokenServiceTests.swift
// SmartAccountDemoTests
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
#if canImport(UIKit)
@testable import SmartAccountDemoLib
#else
@testable import SmartAccountDemoMacLib
#endif
import Testing

// ============================================================================
// MARK: - DemoTokenServiceTests
// ============================================================================

/// Unit tests for `DemoTokenService` covering:
/// - Admin keypair derivation stability (deterministic across runs).
/// - Salt derivation stability (deterministic across runs).
/// - Network passphrase guard (mainnet and futurenet are rejected at init).
/// - Testnet passphrase is accepted.
/// - An RPC failure during the mint ends it with the RPC message.
///
/// These tests are purely local — no network calls, no on-chain operations.
@Suite("DemoTokenService")
struct DemoTokenServiceTests {

    // -------------------------------------------------------------------------
    // MARK: - Test 1: Admin keypair derivation is stable
    // -------------------------------------------------------------------------

    @Test("Admin keypair derivation produces the same G-address on every call")
    func adminKeyDerivationIsStable() throws {
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )

        // Call twice and compare.
        let keypair1 = try service.deriveAdminKeyPair()
        let keypair2 = try service.deriveAdminKeyPair()

        #expect(keypair1.accountId == keypair2.accountId)
        // The derived address must be a valid G-address (56 characters).
        #expect(keypair1.accountId.count == 56)
        #expect(keypair1.accountId.hasPrefix("G"))
    }

    @Test("Admin keypair G-address matches expected fixed value derived from seed")
    func adminKeyDerivationKnownGAddress() throws {
        // This test pins the exact G-address derived from DemoConfig.demoTokenAdminSeed.
        // If this assertion fails, the seed or derivation logic changed — confirm the
        // change is intentional and update the expected value.
        //
        // Expected value computed from SHA-256("soneso smart account demo token admin v1")
        // interpreted as an Ed25519 seed, then StrKey-encoded as a G-address.
        let expectedGAddress = "GAH74V64RW4Y6VJWSWP754O3TFCCXX6L6CYBNOS7SW4P4OL2NQMLIAXU"

        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )
        let keypair = try service.deriveAdminKeyPair()
        #expect(keypair.accountId == expectedGAddress)
    }

    // -------------------------------------------------------------------------
    // MARK: - Test 2: Salt derivation is stable
    // -------------------------------------------------------------------------

    @Test("Salt derivation produces the same 32-byte value on every call")
    func saltDerivationIsStable() throws {
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )

        let salt1 = service.deriveSalt()
        let salt2 = service.deriveSalt()

        #expect(salt1 == salt2)
        #expect(salt1.count == 32)
    }

    @Test("Salt differs from the admin keypair seed bytes")
    func saltDiffersFromAdminSeed() throws {
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )

        let salt = service.deriveSalt()
        let adminKeypair = try service.deriveAdminKeyPair()

        // The salt's raw bytes should not equal the admin keypair's public key bytes.
        // This is a sanity check that the two seeds are truly distinct derivations.
        let adminPubKeyBytes = Data(adminKeypair.publicKey.bytes)
        #expect(salt != adminPubKeyBytes)
    }

    // -------------------------------------------------------------------------
    // MARK: - Test 3: Mainnet passphrase → throws notTestnet
    // -------------------------------------------------------------------------

    @Test("Init with mainnet passphrase throws notTestnet")
    func initWithMainnetPassphrase() {
        let mainnetPassphrase = "Public Global Stellar Network ; September 2015"
        do {
            _ = try DemoTokenService(rpcURL: "https://horizon.stellar.org", networkPassphrase: mainnetPassphrase)
            Issue.record("Expected DemoTokenServiceError.notTestnet to be thrown for mainnet passphrase")
        } catch let error as DemoTokenServiceError {
            if case .notTestnet = error {
                // Expected.
            } else {
                Issue.record("Expected .notTestnet, got: \(error)")
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Test 4: Futurenet passphrase → throws notTestnet
    // -------------------------------------------------------------------------

    @Test("Init with futurenet passphrase throws notTestnet")
    func initWithFuturenetPassphrase() {
        let futurenetPassphrase = "Test SDF Future Network ; October 2022"
        do {
            _ = try DemoTokenService(rpcURL: "https://rpc-futurenet.stellar.org", networkPassphrase: futurenetPassphrase)
            Issue.record("Expected DemoTokenServiceError.notTestnet to be thrown for futurenet passphrase")
        } catch let error as DemoTokenServiceError {
            if case .notTestnet = error {
                // Expected.
            } else {
                Issue.record("Expected .notTestnet, got: \(error)")
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Test 5: Testnet passphrase → succeeds
    // -------------------------------------------------------------------------

    @Test("Init with testnet passphrase succeeds")
    func initWithTestnetPassphrase() throws {
        // Must not throw.
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )
        // Verify that public methods are callable post-init.
        let salt = service.deriveSalt()
        #expect(salt.count == 32)
    }

    // -------------------------------------------------------------------------
    // MARK: - Test 6: Contract address derivation is deterministic
    // -------------------------------------------------------------------------

    @Test("deriveContractAddress produces the same C-address for the same inputs")
    func contractAddressDerministic() throws {
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )
        let keypair = try service.deriveAdminKeyPair()
        let salt = service.deriveSalt()

        let address1 = try service.deriveContractAddress(deployerPublicKey: keypair.accountId, salt: salt)
        let address2 = try service.deriveContractAddress(deployerPublicKey: keypair.accountId, salt: salt)

        #expect(address1 == address2)
        // C-addresses start with "C" and are 56 characters.
        #expect(address1.hasPrefix("C"))
        #expect(address1.count == 56)
    }

    @Test("deriveContractAddress differs when salt changes")
    func contractAddressDiffersWithDifferentSalt() throws {
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase
        )
        let keypair = try service.deriveAdminKeyPair()

        let salt1 = service.deriveSalt()
        let salt2 = Data(repeating: 0xFF, count: 32)

        let address1 = try service.deriveContractAddress(deployerPublicKey: keypair.accountId, salt: salt1)
        let address2 = try service.deriveContractAddress(deployerPublicKey: keypair.accountId, salt: salt2)

        #expect(address1 != address2)
    }

    // -------------------------------------------------------------------------
    // MARK: - Test 7: DemoTokenServiceError descriptions
    // -------------------------------------------------------------------------

    @Test("notTestnet error has non-empty localised description")
    func notTestnetErrorDescription() {
        let error = DemoTokenServiceError.notTestnet
        #expect(error.errorDescription?.isEmpty == false)
        #expect(error.errorDescription?.contains("testnet") == true)
    }

    @Test("deployFailed error carries the reason")
    func deployFailedErrorDescription() {
        let error = DemoTokenServiceError.deployFailed(reason: "RPC timeout")
        #expect(error.errorDescription?.contains("RPC timeout") == true)
    }

    @Test("mintFailed error carries the reason")
    func mintFailedErrorDescription() {
        let error = DemoTokenServiceError.mintFailed(reason: "insufficient balance")
        #expect(error.errorDescription?.contains("insufficient balance") == true)
    }

    // -------------------------------------------------------------------------
    // MARK: - Test 8: RPC failures carry the RPC message
    // -------------------------------------------------------------------------

    @Test("An RPC failure ends the mint with the RPC message", arguments: MintRPCFailure.allCases)
    func rpcFailureCarriesTheRPCMessage(step: MintRPCFailure) async throws {
        let fake = try FakeTokenNetwork(adminFunded: true, failAt: step.callIndex)
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase,
            network: fake.network
        )
        let adminId = try service.deriveAdminKeyPair().accountId

        let error = await #expect(throws: DemoTokenServiceError.self) {
            _ = try await service.ensureTokenAndMint(recipientContractId: FakeTokenNetwork.recipient)
        }

        guard case .deployFailed(let reason) = try #require(error) else {
            Issue.record("Expected deployFailed, got \(String(describing: error))")
            return
        }
        #expect(reason == step.expectedReason(adminId: adminId))
        let expectedCalls = FakeTokenNetwork.fullRun(adminFunded: true).prefix(step.callIndex + 1)
        #expect(fake.calls == Array(expectedCalls))
    }
}

/// An RPC call of the mint that fails, by its index in
/// ``FakeTokenNetwork/fullRun(adminFunded:)`` with a funded admin.
enum MintRPCFailure: CaseIterable, Sendable {
    case sourceAccount, simulation, submission

    var callIndex: Int {
        switch self {
        case .sourceAccount: 2
        case .simulation: 3
        case .submission: 4
        }
    }

    /// The reason `ensureTokenAndMint` reports, with the message of ``FakeTokenNetwork/rpcFailure``.
    func expectedReason(adminId: String) -> String {
        switch self {
        case .sourceAccount: "Could not fetch account \(adminId): Internal RPC error"
        case .simulation: "Simulation failed: Internal RPC error"
        case .submission: "mint submission failed: Internal RPC error"
        }
    }
}

// ============================================================================
// MARK: - Mint retry after insufficient_refundable_fee
// ============================================================================

@Suite("DemoTokenService: mint retry")
struct DemoTokenMintRetryTests {

    private func run(_ fake: FakeTokenNetwork) async throws -> Result<DemoTokenResult, Error> {
        let service = try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase,
            network: fake.network
        )
        do {
            return .success(try await service.ensureTokenAndMint(recipientContractId: FakeTokenNetwork.recipient))
        } catch {
            return .failure(error)
        }
    }

    private static var refundableFeeFailure: String {
        get throws {
            FakeTokenNetwork.failedConfirmation(
                resultXdr: try FakeTokenNetwork.failedHostFunctionResult(.insufficientRefundableFee)
            )
        }
    }

    @Test("insufficient_refundable_fee rebuilds the mint once with a fresh account sequence")
    func refundableFeeFailureIsRetriedOnce() async throws {
        let fake = try FakeTokenNetwork(
            adminFunded: true,
            confirmations: [try Self.refundableFeeFailure, FakeTokenNetwork.successConfirmation]
        )

        let result = try await run(fake)

        #expect(throws: Never.self) { try result.get() }
        #expect(fake.calls.filter { $0 == .simulate }.count == 2)
        #expect(fake.calls.filter { $0 == .send }.count == 2)
        #expect(fake.calls.filter { $0 == .getAccount }.count == 3)
        #expect(fake.submittedSequences == [3, 4])
    }

    @Test("A second insufficient_refundable_fee ends the mint after two submissions")
    func secondRefundableFeeFailureIsThrown() async throws {
        let fake = try FakeTokenNetwork(adminFunded: true, confirmations: [try Self.refundableFeeFailure])

        let result = try await run(fake)

        guard case .failure(let error) = result,
              case .insufficientRefundableFee(let operation, _) = error as? DemoTokenServiceError else {
            Issue.record("Expected insufficientRefundableFee, got \(result)")
            return
        }
        #expect(operation == "mint")
        #expect(fake.calls.filter { $0 == .simulate }.count == 2)
        #expect(fake.calls.filter { $0 == .send }.count == 2)
    }

    @Test(
        "A timeout, a malformed result or another failure code ends the mint without a second submission",
        arguments: [NoRetryConfirmation.timeout, .malformedResult, .trapped]
    )
    func otherFailuresAreNotRetried(confirmation: NoRetryConfirmation) async throws {
        let fake = try FakeTokenNetwork(adminFunded: true, confirmations: [try confirmation.json])

        let result = try await run(fake)

        guard case .failure(let error) = result, case .deployFailed = error as? DemoTokenServiceError else {
            Issue.record("Expected deployFailed, got \(result)")
            return
        }
        #expect(fake.calls.filter { $0 == .simulate }.count == 1)
        #expect(fake.calls.filter { $0 == .send }.count == 1)
    }
}

/// A mint confirmation that must not lead to a second submission.
enum NoRetryConfirmation: Sendable {
    case timeout, malformedResult, trapped

    var json: String {
        get throws {
            switch self {
            case .timeout:
                return FakeTokenNetwork.pendingConfirmation
            case .malformedResult:
                return FakeTokenNetwork.failedConfirmation(resultXdr: "AAAA")
            case .trapped:
                return FakeTokenNetwork.failedConfirmation(
                    resultXdr: try FakeTokenNetwork.failedHostFunctionResult(.trapped)
                )
            }
        }
    }
}
