// WalletCreationFlowMintTests.swift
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
        let shown = "DEMO mint failed: DEMO token mint failed: simulated failure"
        #expect(result.demoMintError == shown)
        #expect(result.demoTokenBalance == nil)
        #expect(deps.log.entries.contains { $0.level == .error && $0.message == shown })
    }
}
