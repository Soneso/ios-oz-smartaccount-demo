// SorobanLatestLedgerSourceTests.swift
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
// MARK: - SorobanLatestLedgerSourceTests
// ============================================================================

/// Verifies the failure handling of `SorobanLatestLedgerSource` through a fake
/// `getLatestLedger` call, without network access.
@Suite("SorobanLatestLedgerSource")
struct SorobanLatestLedgerSourceTests {

    @Test("An RPC failure throws latestLedgerFetchFailed with the RPC message")
    func rpcFailureCarriesTheRPCMessage() async throws {
        let source = SorobanLatestLedgerSource {
            .failure(error: .requestFailed(message: "connection reset"))
        }

        let error = await #expect(throws: ContextRuleFlowError.self) {
            _ = try await source.latestLedgerSequence()
        }

        guard case .latestLedgerFetchFailed(let reason) = try #require(error) else {
            Issue.record("Expected latestLedgerFetchFailed, got \(String(describing: error))")
            return
        }
        #expect(reason == "connection reset")
        #expect(error?.errorDescription == "Failed to fetch the current ledger: connection reset.")
    }
}
