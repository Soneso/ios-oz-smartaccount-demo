// SorobanAllowanceFetcherTests.swift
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
// MARK: - SorobanAllowanceFetcherTests
// ============================================================================

/// Verifies the failure handling of `SorobanAllowanceFetcher` through a fake
/// simulation call, without network access.
@Suite("SorobanAllowanceFetcher")
struct SorobanAllowanceFetcherTests {

    /// A smart account address whose allowance the tests read.
    private static let accountContract = "CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC"

    @Test("An RPC failure throws simulationFailed with the RPC message")
    func rpcFailureCarriesTheRPCMessage() async throws {
        let fetcher = SorobanAllowanceFetcher { _ in
            .failure(error: .errorResponse(error: SorobanRpcError(code: -32603, message: "Internal RPC error")))
        }

        let error = await #expect(throws: BalanceFetchError.self) {
            _ = try await fetcher.simulate(
                tokenContract: DemoConfig.nativeTokenContract,
                smartAccountContractId: Self.accountContract,
                spenderAddress: ApproveFixtures.spenderG
            )
        }

        guard case .simulationFailed(let reason) = try #require(error) else {
            Issue.record("Expected simulationFailed, got \(String(describing: error))")
            return
        }
        #expect(reason == "Internal RPC error")
    }
}
