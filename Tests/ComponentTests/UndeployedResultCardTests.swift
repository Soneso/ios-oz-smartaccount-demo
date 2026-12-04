// UndeployedResultCardTests.swift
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
// MARK: - UndeployedResultCardTests
// ============================================================================

/// Verifies the text and actions `UndeployedResultCard` derives from a creation
/// result, and how it applies a deployment result.
@Suite("UndeployedResultCard: presentation and deployment outcome")
struct UndeployedResultCardTests {

    private static let contract = "CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC"
    private static let credential = "Y3JlZGVudGlhbC15"
    private static let confirmedMessage = "Deployment confirmed. A later step failed: Simulation failed: timeout"

    private static let pendingResult = WalletCreationResult(
        contractAddress: contract,
        credentialId: credential,
        isDeployed: false,
        xlmBalance: nil,
        demoTokenBalance: nil,
        transactionHash: nil
    )

    private static let confirmedResult = WalletCreationResult(
        contractAddress: contract,
        credentialId: credential,
        isDeployed: false,
        xlmBalance: nil,
        demoTokenBalance: nil,
        transactionHash: nil,
        laterStepError: confirmedMessage
    )

    // -------------------------------------------------------------------------
    // MARK: - Presentation
    // -------------------------------------------------------------------------

    @Test("A pending result offers Deploy Now under the pending warning")
    func pendingPresentation() {
        let presentation = UndeployedResultPresentation(result: Self.pendingResult)
        let warning = "The wallet contract has not been deployed to the network yet. " +
            "Deploy it now or later from the Connect Wallet screen."
        #expect(presentation.heading == "Passkey Registered")
        #expect(presentation.addressLabel == "Contract Address (derived)")
        #expect(presentation.warning == warning)
        #expect(presentation.warningAccessibilityLabel == "Warning: \(warning)")
        #expect(presentation.offersDeploy)
    }

    @Test("A confirmed result shows the later-step error verbatim and offers no Deploy action")
    func confirmedPresentation() {
        let presentation = UndeployedResultPresentation(result: Self.confirmedResult)
        #expect(presentation.heading == "Deployment Confirmed")
        #expect(presentation.addressLabel == "Contract Address")
        #expect(presentation.warning == Self.confirmedMessage)
        #expect(presentation.warningAccessibilityLabel == Self.confirmedMessage)
        #expect(!presentation.offersDeploy)
    }

    // -------------------------------------------------------------------------
    // MARK: - Deployment outcome
    // -------------------------------------------------------------------------

    @Test("A successful deployment updates the result to deployed with the deployment values")
    func successfulDeployment() {
        let deployment = DeploymentResult(
            success: true,
            deploymentConfirmed: true,
            xlmBalance: "100.0",
            demoTokenBalance: "10000.0",
            transactionHash: "deploy-hash",
            error: nil
        )
        let outcome = UndeployedDeployOutcome(deployment: deployment, result: Self.pendingResult)
        let expected = WalletCreationResult(
            contractAddress: Self.contract,
            credentialId: Self.credential,
            isDeployed: true,
            xlmBalance: "100.0",
            demoTokenBalance: "10000.0",
            transactionHash: "deploy-hash"
        )
        #expect(outcome == .resultChanged(expected))
        #expect(expected.outcome == .deployed)
    }

    @Test("A confirmed deployment with a later failure updates the result to its confirmed variant")
    func confirmedDeploymentWithLaterFailure() {
        let deployment = DeploymentResult(
            success: false,
            deploymentConfirmed: true,
            xlmBalance: "0.0",
            demoTokenBalance: nil,
            transactionHash: nil,
            error: Self.confirmedMessage
        )
        let outcome = UndeployedDeployOutcome(deployment: deployment, result: Self.pendingResult)
        #expect(outcome == .resultChanged(Self.confirmedResult))
        #expect(Self.confirmedResult.outcome == .confirmedWithLaterFailure(message: Self.confirmedMessage))
    }

    @Test("An unconfirmed deployment keeps the result and reports the error")
    func unconfirmedDeployment() {
        let deployment = DeploymentResult(
            success: false,
            deploymentConfirmed: false,
            xlmBalance: "0.0",
            demoTokenBalance: nil,
            transactionHash: nil,
            error: "Network unreachable: connection timed out."
        )
        let outcome = UndeployedDeployOutcome(deployment: deployment, result: Self.pendingResult)
        #expect(outcome == .notConfirmed(message: "Network unreachable: connection timed out."))
        #expect(UndeployedResultPresentation(result: Self.pendingResult).offersDeploy)
    }
}
