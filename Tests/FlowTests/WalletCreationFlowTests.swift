// WalletCreationFlowTests.swift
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
// MARK: - WalletCreationFlowTests: Username Validation
// ============================================================================

@Suite("WalletCreationFlow: Username Validation")
struct WalletCreationFlowUsernameTests {

    @Test("Throws invalidUsername for empty string — SDK never called")
    @MainActor
    func emptyUsernameThrows() async throws {
        let ops = MockWalletOperations()
        let flow = WalletCreationFixtures.makeFlow(walletOps: ops)

        await #expect(throws: WalletCreationError.self) {
            _ = try await flow.createWallet(username: "", autoSubmit: true)
        }
        #expect(ops.callCount == 0)
    }

    @Test("Throws invalidUsername for whitespace-only string — SDK never called")
    @MainActor
    func whitespaceOnlyUsernameThrows() async throws {
        let ops = MockWalletOperations()
        let flow = WalletCreationFixtures.makeFlow(walletOps: ops)

        await #expect(throws: WalletCreationError.self) {
            _ = try await flow.createWallet(username: "   ", autoSubmit: true)
        }
        #expect(ops.callCount == 0)
    }

    @Test("Trims whitespace from username before passing to SDK")
    @MainActor
    func usernameIsTrimmedBeforeSdkCall() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        let flow = WalletCreationFixtures.makeFlow(walletOps: ops)

        _ = try await flow.createWallet(username: "  Alice  ", autoSubmit: true)

        #expect(ops.lastUserName == "Alice")
    }
}

// ============================================================================
// MARK: - WalletCreationFlowTests: Happy Path
// ============================================================================

@Suite("WalletCreationFlow: Happy Path")
struct WalletCreationFlowHappyPathTests {

    @Test("autoSubmit=true: DemoState mirrors the new connection, result deployed, autoFund derived true")
    @MainActor
    func happyPathAutoSubmit() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(deployed: true)
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let result = try await deps.flow.createWallet(username: "TestUser", autoSubmit: true)

        #expect(result.outcome == .deployed)
        #expect(result.contractAddress == WalletCreationFixtures.defaultContractId)
        #expect(result.credentialId == WalletCreationFixtures.defaultCredentialId)
        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
        #expect(deps.state.credentialId == WalletCreationFixtures.defaultCredentialId)
        #expect(ops.lastAutoSubmit == true)
        // autoFund is derived from autoSubmit — when autoSubmit=true, autoFund=true.
        #expect(ops.lastAutoFund == true)
        #expect(ops.lastNativeTokenContract == DemoConfig.nativeTokenContract)
        #expect(deps.log.entries.contains { $0.level == .success && $0.message.contains("deployed") })
    }

    @Test("autoSubmit=false while disconnected: stays disconnected, pending result, autoFund derived false")
    @MainActor
    func autoSubmitFalseCreatesPendingState() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(deployed: false)
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let result = try await deps.flow.createWallet(username: "Pending User", autoSubmit: false)

        #expect(result.outcome == .pending)
        #expect(result.contractAddress == WalletCreationFixtures.defaultContractId)
        #expect(result.xlmBalance == nil)
        #expect(result.demoTokenBalance == nil)
        #expect(!deps.state.isConnected)
        #expect(deps.balances.reads.isEmpty)
        // autoFund is derived from autoSubmit — when autoSubmit=false, autoFund=false.
        #expect(ops.lastAutoFund == false)
        #expect(ops.lastNativeTokenContract == nil)
    }

    @Test("autoSubmit=true: transactionHash populated in result when SDK returns one")
    @MainActor
    func transactionHashPopulatedWhenSdkReturnsOne() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(deployed: true)
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let result = try await deps.flow.createWallet(username: "Alice", autoSubmit: true)

        #expect(result.transactionHash == "abc123txhash")
    }

    @Test("autoSubmit=false: transactionHash is nil")
    @MainActor
    func transactionHashNilWhenNotDeployed() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(deployed: false)
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let result = try await deps.flow.createWallet(username: "Bob", autoSubmit: false)

        #expect(result.transactionHash == nil)
    }

    @Test("A deployed creation replaces the previous wallet's balances with the new wallet's")
    @MainActor
    func balancesResetOnCreation() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let balances = FakeBalanceFetcher()
        balances.balances[DemoConfig.nativeTokenContract] = 2_500_000_000
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops, balances: balances)
        WalletCreationFixtures.connectPreviousWallet(ops: ops, state: deps.state)

        _ = try await deps.flow.createWallet(username: "Karl", autoSubmit: true)

        #expect(deps.state.xlmBalance == "250.0")
        #expect(deps.state.demoTokenBalance == nil)
        #expect(deps.state.pendingRequestCount == 0)
        #expect(balances.reads.map(\.account) == [WalletCreationFixtures.defaultContractId])
    }

    @Test("xlmBalance and demoTokenBalance in result reflect DemoState after refresh")
    @MainActor
    func resultBalancesReflectDemoState() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let result = try await deps.flow.createWallet(username: "Eve", autoSubmit: true)

        #expect(result.xlmBalance == "100.0")
        #expect(result.xlmBalance == deps.state.xlmBalance)
        // No DEMO token service, so no DEMO contract and no DEMO balance.
        #expect(result.demoTokenBalance == nil)
    }

    @Test("A failed balance refresh after a deployed creation is logged and not fatal")
    @MainActor
    func balanceRefreshFailureIsNonFatal() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let balances = FakeBalanceFetcher()
        balances.errors[DemoConfig.nativeTokenContract] = ReferenceError("rpc unavailable")
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let deps = WalletCreationFixtures.makeFlowWithDeps(
            walletOps: ops,
            tokenService: tokenSvc,
            balances: balances
        )

        let result = try await deps.flow.createWallet(username: "Olga", autoSubmit: true)

        #expect(result.outcome == .deployed)
        #expect(result.xlmBalance == nil)
        #expect(tokenSvc.callCount == 1)
        #expect(deps.log.entries.contains {
            $0.level == .error && $0.message == "Failed to refresh balance: rpc unavailable"
        })
    }
}

// ============================================================================
// MARK: - WalletCreationFlowTests: DEMO Token Mint
// ============================================================================

@Suite("WalletCreationFlow: DEMO Token Mint")
struct WalletCreationFlowMintTests {

    @Test("autoSubmit=true with token service: service is called, demoTokenContractId set")
    @MainActor
    func autoSubmitTrueCallsTokenService() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let deps = WalletCreationFixtures.makeFlowWithDeps(
            walletOps: ops,
            tokenService: tokenSvc
        )

        _ = try await deps.flow.createWallet(username: "Carol", autoSubmit: true)

        #expect(tokenSvc.callCount == 1)
        #expect(tokenSvc.lastRecipientContractId == WalletCreationFixtures.defaultContractId)
        #expect(deps.state.demoTokenContractId == WalletCreationFixtures.tokenContractId)
    }

    @Test("autoSubmit=false: token service is NOT called even when injected")
    @MainActor
    func autoSubmitFalseSkipsTokenService() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(deployed: false)
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let flow = WalletCreationFixtures.makeFlow(walletOps: ops, tokenService: tokenSvc)

        _ = try await flow.createWallet(username: "Dave", autoSubmit: false)

        #expect(tokenSvc.callCount == 0)
    }

    @Test("Mint failure is non-fatal: wallet stays connected, result returned, log has error")
    @MainActor
    func mintFailureIsNonFatal() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let tokenSvc = MockDemoTokenService()
        tokenSvc.error = DemoTokenServiceError.mintFailed(reason: "simulated failure")
        let deps = WalletCreationFixtures.makeFlowWithDeps(
            walletOps: ops,
            tokenService: tokenSvc
        )

        let result = try await deps.flow.createWallet(username: "Eve", autoSubmit: true)

        #expect(result.outcome == .deployed)
        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
        #expect(deps.log.entries.contains { $0.level == .error && $0.message.contains("mint") })
    }
}

// ============================================================================
// MARK: - WalletCreationFlowTests: Error Paths
// ============================================================================

@Suite("WalletCreationFlow: Error Paths")
struct WalletCreationFlowErrorTests {

    @Test("User cancels passkey: the original error propagates with a neutral log entry")
    @MainActor
    func userCancellationPropagatesUnchanged() async throws {
        let cancellation = ReferenceError("The operation was cancelled by the user.")
        let ops = MockWalletOperations()
        ops.error = cancellation
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let thrown = await #expect(throws: ReferenceError.self) {
            _ = try await deps.flow.createWallet(username: "Frank", autoSubmit: true)
        }

        #expect(thrown === cancellation)
        #expect(deps.log.entries.contains { $0.level == .info && $0.message == "Wallet creation cancelled by user." })
        #expect(!deps.log.entries.contains { $0.level == .error })
    }

    @Test("SDK network error: the original error propagates and is logged once")
    @MainActor
    func sdkErrorPropagatesUnchanged() async throws {
        let failure = ReferenceError("Network unreachable: connection timeout.")
        let ops = MockWalletOperations()
        ops.error = failure
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let thrown = await #expect(throws: ReferenceError.self) {
            _ = try await deps.flow.createWallet(username: "Grace", autoSubmit: true)
        }

        #expect(thrown === failure)
        #expect(!deps.state.isConnected)
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [
            "Wallet creation failed: Network unreachable: connection timeout."
        ])
    }

    @Test("Concurrent createWallet call throws creationFailed immediately")
    @MainActor
    func concurrentCreateWalletThrowsReentrancyError() async throws {
        // The re-entrancy guard in createWallet should reject any call that
        // arrives while isCreating is true. MockSlowWalletOperations suspends
        // for the specified duration so a second call can be issued while the
        // first is in flight.
        let ops = MockSlowWalletOperations(delay: 0.1)
        ops.result = WalletCreationFixtures.validSdkResult()
        let flow = WalletCreationFlow(
            demoState: DemoState(),
            activityLog: ActivityLogState(),
            walletOperations: ops
        )

        var secondCallError: WalletCreationError?

        // Launch first call in an unstructured Task so it suspends at the
        // slow mock's sleep without blocking the test body.
        let firstTask = Task { @MainActor in
            _ = try await flow.createWallet(username: "Alice", autoSubmit: true)
        }

        // Yield once so the first task runs until it hits the first suspension
        // point (Task.sleep inside MockSlowWalletOperations) and sets isCreating=true.
        for _ in 0 ..< 5 { await Task.yield() }

        // Second call must throw creationFailed (re-entrancy guard fires).
        do {
            _ = try await flow.createWallet(username: "Bob", autoSubmit: true)
        } catch let err as WalletCreationError {
            secondCallError = err
        }

        // Wait for first task to finish before the test exits.
        _ = await firstTask.result

        guard case .creationFailed = secondCallError else {
            let desc = String(describing: secondCallError)
            Issue.record("Expected .creationFailed from re-entrancy guard, got \(desc)")
            return
        }
    }
}

// ============================================================================
// MARK: - WalletCreationFlowTests: autoFund Derivation
// ============================================================================

@Suite("WalletCreationFlow: autoFund Derivation")
struct WalletCreationFlowAutoFundTests {

    @Test("autoSubmit=true passes nativeTokenContract to SDK (autoFund derived true)")
    @MainActor
    func autoSubmitTruePassesNativeContract() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        let flow = WalletCreationFixtures.makeFlow(walletOps: ops)

        _ = try await flow.createWallet(username: "Alice", autoSubmit: true)

        #expect(ops.lastAutoFund == true)
        #expect(ops.lastNativeTokenContract == DemoConfig.nativeTokenContract)
    }

    @Test("autoSubmit=false omits nativeTokenContract from SDK call (autoFund derived false)")
    @MainActor
    func autoSubmitFalseOmitsNativeContract() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(deployed: false)
        let flow = WalletCreationFixtures.makeFlow(walletOps: ops)

        _ = try await flow.createWallet(username: "Bob", autoSubmit: false)

        #expect(ops.lastAutoFund == false)
        #expect(ops.lastNativeTokenContract == nil)
    }
}

// ============================================================================
// MARK: - WalletCreationFlowTests: Credential Key Format Verification
// ============================================================================

@Suite("WalletCreationFlow: Credential Key Format Verification")
struct WalletCreationFlowVerificationTests {

    @Test("32-byte publicKey without a new connection throws webAuthnKeyFormatInvalid, logged once")
    @MainActor
    func invalidPublicKeySizeTriggersFailure() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.invalidKeyResult()
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        var thrownError: WalletCreationError?
        do {
            _ = try await deps.flow.createWallet(username: "Heidi", autoSubmit: true)
        } catch let err as WalletCreationError {
            thrownError = err
        }

        guard case .webAuthnKeyFormatInvalid(let reason) = thrownError else {
            Issue.record("Expected .webAuthnKeyFormatInvalid, got \(String(describing: thrownError))")
            return
        }
        #expect(!reason.isEmpty)
        #expect(!deps.state.isConnected)
        let errors = deps.log.entries.filter { $0.level == .error }
        #expect(errors.count == 1)
        #expect(errors.first?.message.hasPrefix("Credential key format check failed:") == true)
    }

    @Test("32-byte publicKey after the kit connected the new wallet returns the confirmed outcome, logged once")
    @MainActor
    func invalidPublicKeyAfterConnectionIsConfirmed() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.invalidKeyResult(deployed: true)
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let tokenSvc = MockDemoTokenService()
        tokenSvc.result = WalletCreationFixtures.mintedToken()
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops, tokenService: tokenSvc)

        let result = try await deps.flow.createWallet(username: "Heidi", autoSubmit: true)

        let message = try #require(result.laterStepError)
        #expect(message.hasPrefix("Deployment confirmed. A later step failed: Passkey key format invalid:"))
        #expect(result.contractAddress == WalletCreationFixtures.defaultContractId)
        #expect(result.transactionHash == nil)
        #expect(deps.state.contractId == WalletCreationFixtures.defaultContractId)
        #expect(deps.log.entries.filter { $0.level == .error }.map(\.message) == [message])
        #expect(tokenSvc.callCount == 0)
    }

    @Test("Valid 65-byte publicKey (0x04) passes verification")
    @MainActor
    func validPublicKeyPassesVerification() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult()
        ops.connectionAfterCall = WalletCreationFixtures.createdConnection
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        let result = try await deps.flow.createWallet(username: "Ivan", autoSubmit: true)

        #expect(result.outcome == .deployed)
        #expect(!deps.log.entries.contains { $0.level == .error })
    }

    @Test("65-byte key with 0x02 prefix (compressed) triggers webAuthnKeyFormatInvalid")
    @MainActor
    func compressedKeyPrefixTriggersFailure() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.wrongPrefixKeyResult()
        let deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops)

        var thrownError: WalletCreationError?
        do {
            _ = try await deps.flow.createWallet(username: "Judy", autoSubmit: false)
        } catch let err as WalletCreationError {
            thrownError = err
        }

        guard case .webAuthnKeyFormatInvalid = thrownError else {
            Issue.record("Expected .webAuthnKeyFormatInvalid, got \(String(describing: thrownError))")
            return
        }
        #expect(!deps.state.isConnected)
    }
}

// ============================================================================
// MARK: - WalletCreationFlowTests: WalletCreationResult fields
// ============================================================================

@Suite("WalletCreationFlow: WalletCreationResult fields")
struct WalletCreationFlowResultFieldTests {

    @Test("Result contractAddress and credentialId match SDK output")
    @MainActor
    func resultIdentityFieldsMatchSDK() async throws {
        let ops = MockWalletOperations()
        ops.result = WalletCreationFixtures.validSdkResult(
            contractId: WalletCreationFixtures.defaultContractId,
            credentialId: WalletCreationFixtures.defaultCredentialId
        )
        let flow = WalletCreationFixtures.makeFlow(walletOps: ops)

        let result = try await flow.createWallet(username: "Alice", autoSubmit: true)

        #expect(result.contractAddress == WalletCreationFixtures.defaultContractId)
        #expect(result.credentialId == WalletCreationFixtures.defaultCredentialId)
    }

    @Test("outcome: a later-step error takes precedence over isDeployed")
    @MainActor
    func outcomeFollowsLaterStepErrorFirst() {
        func result(isDeployed: Bool, laterStepError: String?) -> WalletCreationResult {
            WalletCreationResult(
                contractAddress: WalletCreationFixtures.defaultContractId,
                credentialId: WalletCreationFixtures.defaultCredentialId,
                isDeployed: isDeployed,
                xlmBalance: nil,
                demoTokenBalance: nil,
                transactionHash: nil,
                laterStepError: laterStepError
            )
        }

        #expect(result(isDeployed: true, laterStepError: nil).outcome == .deployed)
        #expect(result(isDeployed: false, laterStepError: nil).outcome == .pending)
        let confirmed = WalletCreationOutcome.confirmedWithLaterFailure(message: "failed")
        #expect(result(isDeployed: false, laterStepError: "failed").outcome == confirmed)
        #expect(result(isDeployed: true, laterStepError: "failed").outcome == confirmed)
    }

    @Test("WalletCreationError cases are exhaustively enumerable without a default branch")
    func walletCreationErrorCasesAreExhaustive() {
        // An exhaustive switch over WalletCreationError with no `default:` branch
        // will produce a compile error if any case is added or removed. This is
        // stronger than a runtime count check.
        let sample: WalletCreationError = .invalidUsername(reason: "empty")
        switch sample {
        case .invalidUsername:
            break
        case .webAuthnKeyFormatInvalid:
            break
        case .creationFailed:
            break
        }
        // Reaching here means the compiler accepted all three cases; without a
        // default branch any future case addition is a compile error in this test.
        #expect(Bool(true))
    }
}
