// DemoTokenCancellationTests.swift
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
// MARK: - DemoTokenCancellationTests
// ============================================================================

/// One cancelled network step of `ensureTokenAndMint`.
struct TokenCancellationCase: Sendable, CustomTestStringConvertible {
    let adminFunded: Bool
    let cancelAt: Int
    let testDescription: String

    /// Every network step, each by its index in ``FakeTokenNetwork/fullRun(adminFunded:)``.
    static let all: [Self] = [
        Self(adminFunded: true, cancelAt: 0, testDescription: "admin account lookup"),
        Self(adminFunded: false, cancelAt: 1, testDescription: "Friendbot funding"),
        Self(adminFunded: false, cancelAt: 2, testDescription: "wait after funding"),
        Self(adminFunded: true, cancelAt: 1, testDescription: "contract lookup"),
        Self(adminFunded: true, cancelAt: 2, testDescription: "source account fetch"),
        Self(adminFunded: true, cancelAt: 3, testDescription: "simulation"),
        Self(adminFunded: true, cancelAt: 4, testDescription: "submission"),
        Self(adminFunded: true, cancelAt: 5, testDescription: "wait before a status poll"),
        Self(adminFunded: true, cancelAt: 6, testDescription: "status poll")
    ]
}

/// Verifies that a cancelled task ends `DemoTokenService.ensureTokenAndMint`
/// with `CancellationError` at the step it was cancelled in, without a later
/// network call and without converting it into a service failure.
@Suite("DemoTokenService: Cancellation")
struct DemoTokenCancellationTests {

    private func makeService(_ fake: FakeTokenNetwork) throws -> DemoTokenService {
        try DemoTokenService(
            rpcURL: DemoConfig.rpcURL,
            networkPassphrase: DemoConfig.networkPassphrase,
            network: fake.network
        )
    }

    @Test("Without cancellation the fakes run the whole mint", arguments: [true, false])
    func completeRun(adminFunded: Bool) async throws {
        let fake = try FakeTokenNetwork(adminFunded: adminFunded)
        let service = try makeService(fake)

        let result = try await service.ensureTokenAndMint(recipientContractId: FakeTokenNetwork.recipient)

        let tokenContractId = try DemoTokenService.deriveContractAddress()
        #expect(result.tokenContractId == tokenContractId)
        #expect(result.amountMinted == DemoConfig.demoTokenMintAmount)
        #expect(result.alreadyExisted)
        #expect(fake.calls == FakeTokenNetwork.fullRun(adminFunded: adminFunded))
    }

    @Test(
        "Cancellation ends the mint at the cancelled step with CancellationError",
        arguments: TokenCancellationCase.all
    )
    func cancellationEndsTheRun(_ testCase: TokenCancellationCase) async throws {
        let fake = try FakeTokenNetwork(adminFunded: testCase.adminFunded, cancelAt: testCase.cancelAt)
        let service = try makeService(fake)
        let run = Task {
            try await service.ensureTokenAndMint(recipientContractId: FakeTokenNetwork.recipient)
        }

        await #expect(throws: CancellationError.self) {
            _ = try await run.value
        }

        let expected = FakeTokenNetwork.fullRun(adminFunded: testCase.adminFunded).prefix(testCase.cancelAt + 1)
        #expect(fake.calls == Array(expected))
    }
}
