// SignerRequirementTests.swift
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
// MARK: - Fixtures
// ============================================================================

extension SignerLoadResult {

    /// The loaded signers and requirement, or `nil` after a failure.
    var load: SignerLoad? {
        if case .loaded(let load) = self { return load }
        return nil
    }

    /// The failure message, or `nil` after a load.
    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

/// A mutable value a main-actor closure updates.
@MainActor
final class Box<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// Yields until `condition` holds, at most 10,000 times; returns whether it held.
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<10_000 where !condition() {
        await Task.yield()
    }
    return condition()
}

/// Rules and signers for the requirement tests.
@MainActor
enum RequirementFixtures {

    static let token = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
    static let otherContract = "CAW2Z46INPO5VIJEILMYSSEOLBVJIIII5GOE3TN5EUURSRM2FJCF7AJ6"
    static let secondCredentialId = "c2Vjb25kLXBhc3NrZXk"
    static let policy = "CC3CEYQAP6NPNFIYSWL5MVZRCPJZGWX4XO7WDEJOUVGO2FZX5OONYPA5"

    static var connectedPasskey: TransferSignerInfo { TransferFixtures.webAuthnSignerInfo() }
    static var secondPasskey: TransferSignerInfo {
        TransferFixtures.webAuthnSignerInfo(credentialId: secondCredentialId)
    }
    static var delegated: TransferSignerInfo {
        TransferFixtures.delegatedSignerInfo(address: DemoExternalSignersTestSupport.delegatedAddress)
    }

    static func rule(
        id: UInt32,
        context: OZContextRuleType = .defaultRule,
        signers: [TransferSignerInfo],
        policies: [String] = [],
        validUntil: UInt32? = nil
    ) -> OZParsedContextRule {
        OZParsedContextRule(
            id: id,
            contextType: context,
            name: "rule-\(id)",
            signers: signers.map(\.signer),
            signerIds: signers.indices.map(UInt32.init),
            policies: policies,
            policyIds: policies.indices.map(UInt32.init),
            validUntil: validUntil
        )
    }

    static func keys(_ requirement: SignerRequirement?) -> [String]? {
        requirement?.signers.map(\.signer.uniqueKey)
    }
}

// ============================================================================
// MARK: - Authorizing rule resolution
// ============================================================================

@Suite("SignerRequirements: authorizing rule")
@MainActor
struct SignerRequirementResolutionTests {

    private let available = [RequirementFixtures.connectedPasskey, RequirementFixtures.delegated]

    @Test("The only matching rule without policies requires every one of its signers")
    func singlePolicyFreeRule_requiresAllSigners() {
        let rule = RequirementFixtures.rule(id: 0, signers: available)

        let requirement = SignerRequirements.requirement(
            rules: [rule],
            context: .callContract(contractAddress: RequirementFixtures.token),
            availableSigners: available,
            latestLedger: nil
        )

        #expect(requirement?.ruleName == "rule-0")
        #expect(RequirementFixtures.keys(requirement) == available.map(\.signer.uniqueKey))
    }

    @Test("A rule with policies, several matching rules, or none give no requirement")
    func policiesOrAmbiguity_noRequirement() {
        let context = OZContextRuleType.callContract(contractAddress: RequirementFixtures.token)
        let withPolicy = RequirementFixtures.rule(id: 0, signers: available, policies: [RequirementFixtures.policy])
        let defaultRule = RequirementFixtures.rule(id: 0, signers: available)
        let tokenRule = RequirementFixtures.rule(
            id: 1, context: context, signers: [RequirementFixtures.connectedPasskey]
        )
        let otherRule = RequirementFixtures.rule(
            id: 2, context: .callContract(contractAddress: RequirementFixtures.otherContract), signers: available
        )

        for rules in [[withPolicy], [defaultRule, tokenRule], [otherRule]] {
            #expect(SignerRequirements.requirement(
                rules: rules, context: context, availableSigners: available, latestLedger: nil
            ) == nil)
        }
    }

    @Test("A rule that expired before the latest ledger is no candidate")
    func expiredRule_dropped() {
        let context = OZContextRuleType.callContract(contractAddress: RequirementFixtures.token)
        let defaultRule = RequirementFixtures.rule(id: 0, signers: available)
        let expired = RequirementFixtures.rule(
            id: 1, context: context, signers: [RequirementFixtures.connectedPasskey], validUntil: 99
        )

        let atLedger100 = SignerRequirements.requirement(
            rules: [defaultRule, expired], context: context, availableSigners: available, latestLedger: 100
        )
        let atLedger99 = SignerRequirements.requirement(
            rules: [defaultRule, expired], context: context, availableSigners: available, latestLedger: 99
        )

        #expect(atLedger100?.ruleName == "rule-0")
        #expect(atLedger99 == nil)
    }
}

// ============================================================================
// MARK: - Load
// ============================================================================

@Suite("SignerRequirements: load")
@MainActor
struct SignerRequirementLoadTests {

    @Test("Required passkeys stored on this device are reported as stored")
    func storedPasskeys_reported() async throws {
        let ctxOps = MockContextRuleManager()
        let signers = [RequirementFixtures.connectedPasskey, RequirementFixtures.secondPasskey]
        ctxOps.result = [RequirementFixtures.rule(id: 0, signers: signers)]
        let made = TransferFixtures.makeFlow(ctxOps: ctxOps)
        let storage = OZInMemoryStorageAdapter()
        try await storage.save(credential: OZStoredCredential(
            credentialId: RequirementFixtures.secondCredentialId, publicKey: Data(count: 65)
        ))
        made.state.setStorage(storage)

        let load = try #require(await made.flow.loadSigners(tokenContract: RequirementFixtures.token).load)

        #expect(load.storedCredentialIds == [RequirementFixtures.secondCredentialId])
        #expect(RequirementFixtures.keys(load.requirement) == signers.map(\.signer.uniqueKey))
    }

    @Test("Each load reads the rules again, so signer rows and requirement follow a change together")
    func reload_followsRuleChange() async throws {
        let manager = MockContextRuleManagerFull()
        manager.listResult = [RequirementFixtures.rule(id: 0, signers: [RequirementFixtures.connectedPasskey])]
        let made = ContextRuleFixtures.makeFlow(
            manager: manager,
            state: ContextRuleFixtures.connectedState(credentialId: TransferFixtures.credentialId)
        )

        let before = try #require(await made.flow.loadSigners().load)
        // A partial edit added a signer to the authorizing rule.
        let signers = [RequirementFixtures.connectedPasskey, RequirementFixtures.delegated]
        manager.listResult = [RequirementFixtures.rule(id: 0, signers: signers)]
        let after = try #require(await made.flow.loadSigners().load)

        #expect(before.signers.count == 1)
        #expect(RequirementFixtures.keys(before.requirement) == [RequirementFixtures.connectedPasskey.signer.uniqueKey])
        #expect(after.signers.map(\.signer.uniqueKey) == signers.map(\.signer.uniqueKey))
        #expect(RequirementFixtures.keys(after.requirement) == signers.map(\.signer.uniqueKey))
    }
}

// ============================================================================
// MARK: - Signer picker
// ============================================================================

@Suite("SignerPickerModel: requirement")
@MainActor
struct SignerPickerRequirementTests {

    private func requirement(_ signers: [TransferSignerInfo]) -> SignerRequirement {
        SignerRequirement(ruleName: "Default", signers: signers)
    }

    @Test("Required stored passkeys and the open wallet start selected; confirm is available")
    func requiredSignersPreselected() async throws {
        let signers = [
            RequirementFixtures.connectedPasskey, RequirementFixtures.secondPasskey, RequirementFixtures.delegated
        ]
        let wallet = PickerMockWalletConnector(returnAddress: DemoExternalSignersTestSupport.delegatedAddress)
        try await wallet.connect()
        let model = SignerPickerModel(
            availableSigners: signers,
            connectedCredentialId: TransferFixtures.credentialId,
            walletConnector: wallet,
            requirement: requirement(signers),
            storedCredentialIds: [RequirementFixtures.secondCredentialId]
        )

        #expect(model.rows.map(\.isSelected) == [true, true, true])
        #expect(model.missingRequiredRows.isEmpty)
        #expect(model.canConfirm)
    }

    @Test("A required signer that is not selected is listed and blocks confirm")
    func missingRequiredSigner_blocksConfirm() {
        let signers = [RequirementFixtures.connectedPasskey, RequirementFixtures.delegated]
        let model = SignerPickerModel(
            availableSigners: signers,
            connectedCredentialId: TransferFixtures.credentialId,
            walletConnector: nil,
            requirement: requirement(signers)
        )

        #expect(model.missingRequiredRows.map(\.id) == [RequirementFixtures.delegated.signer.uniqueKey])
        #expect(!model.canConfirm)
        #expect(model.confirmSelection() == nil)
    }

    @Test("Without a requirement only the connected passkey starts selected")
    func noRequirement_connectedPasskeyOnly() {
        let signers = [RequirementFixtures.connectedPasskey, RequirementFixtures.secondPasskey]
        let model = SignerPickerModel(
            availableSigners: signers,
            connectedCredentialId: TransferFixtures.credentialId,
            walletConnector: nil,
            storedCredentialIds: [RequirementFixtures.secondCredentialId]
        )

        #expect(model.rows.map(\.isSelected) == [true, false])
        #expect(model.canConfirm)
    }

    @Test("A wallet session open before the picker stays open when it is dismissed")
    func walletOpenBefore_staysOpen() async throws {
        let wallet = PickerMockWalletConnector(returnAddress: DemoExternalSignersTestSupport.delegatedAddress)
        try await wallet.connect()
        let model = SignerPickerModel(
            availableSigners: [RequirementFixtures.delegated],
            connectedCredentialId: nil,
            walletConnector: wallet,
            requirement: requirement([RequirementFixtures.delegated])
        )

        await model.performDismissCleanup()

        #expect(wallet.disconnectCount == 0)
        #expect(wallet.connectedAddress == DemoExternalSignersTestSupport.delegatedAddress)
    }
}

// ============================================================================
// MARK: - Messages
// ============================================================================

/// A provider whose authentication always fails with `error`.
final class FailingWebAuthnProvider: WebAuthnProvider, @unchecked Sendable {

    let error: Error

    init(error: Error) {
        self.error = error
    }

    func register(challenge: Data, userId: Data, userName: String) async throws -> WebAuthnRegistrationResult {
        throw error
    }

    func authenticate(
        challenge: Data,
        allowCredentials: [WebAuthnAllowCredential]?
    ) async throws -> WebAuthnAuthenticationResult {
        throw error
    }
}

/// A provider that recorded a failed sign-in of one passkey, and the label
/// failure messages give that passkey. Each named message consumes the record.
func recordedPasskeyFailure() async -> (provider: RecordingWebAuthnProvider, label: String) {
    let credentialId = Data(repeating: 7, count: 20)
    let provider = RecordingWebAuthnProvider(
        FailingWebAuthnProvider(error: WebAuthnException.AuthenticationFailed(message: "failed"))
    )
    _ = try? await provider.authenticate(
        challenge: Data(), allowCredentials: [WebAuthnAllowCredential(id: credentialId)]
    )
    return (provider, truncateAddress(credentialId.base64URLEncodedString(), chars: 6))
}

@Suite("Signer failure messages")
@MainActor
struct SignerFailureMessageTests {

    @Test("A passkey that fails to sign is named")
    func failedPasskey_named() async throws {
        let failure = WebAuthnException.AuthenticationFailed(message: "No matching credential")
        let provider = RecordingWebAuthnProvider(FailingWebAuthnProvider(error: failure))
        let credentialId = Data(repeating: 7, count: 20)

        await #expect(throws: WebAuthnException.self) {
            _ = try await provider.authenticate(
                challenge: Data(), allowCredentials: [WebAuthnAllowCredential(id: credentialId)]
            )
        }

        let label = truncateAddress(credentialId.base64URLEncodedString(), chars: 6)
        #expect(namedPasskeyFailure(failure, provider: provider) ==
            "Passkey \(label) did not sign: No matching credential")
        #expect(namedPasskeyFailure(failure, provider: provider) == nil)
    }

    @Test("A cancelled prompt is a cancellation, not a passkey that failed to sign")
    func cancellation_notNamed() async {
        let recorded = await recordedPasskeyFailure()
        let cancelled = WebAuthnException.Cancelled()
        let failed = WebAuthnException.AuthenticationFailed(message: "No matching credential")

        #expect(passkeyFailure(cancelled, provider: recorded.provider) == .cancelled)
        #expect(passkeyFailure(failed, provider: recorded.provider) ==
            .named("Passkey \(recorded.label) did not sign: No matching credential"))
        #expect(passkeyFailure(MockTransferNetworkError(detail: "rpc down"), provider: recorded.provider) == nil)
    }

    @Test("A cancelled prompt leaves no record: a later failure before any prompt names no passkey")
    func cancellation_notRecorded() async {
        let provider = RecordingWebAuthnProvider(FailingWebAuthnProvider(error: WebAuthnException.Cancelled()))
        _ = try? await provider.authenticate(
            challenge: Data(), allowCredentials: [WebAuthnAllowCredential(id: Data(repeating: 7, count: 20))]
        )

        #expect(passkeyFailure(WebAuthnException.NotSupported(), provider: provider) == nil)
    }

    @Test("A failure that did not name one passkey is not named")
    func unnamedFailure_notNamed() async {
        let failure = WebAuthnException.Cancelled(message: "The user cancelled")
        let provider = RecordingWebAuthnProvider(FailingWebAuthnProvider(error: failure))

        _ = try? await provider.authenticate(challenge: Data(), allowCredentials: nil)

        #expect(namedPasskeyFailure(failure, provider: provider) == nil)
    }

    @Test("UnvalidatedContext (#3002) gets a plain message; another code keeps the SDK message")
    func unvalidatedContext_plainMessage() {
        func simulationFailure(code: UInt32) -> Error {
            SmartAccountTransactionException.SimulationFailed(
                message: "Simulation failed: Error(Contract, #\(code))",
                diagnosticEventsXdr: [],
                reportedContractError: ReportedContractError(code: code, provenance: .hostError, contractId: nil)
            )
        }

        #expect(actionableMessage(for: simulationFailure(code: 3002)) ==
            "The account did not accept the signatures. A rule without policies needs a signature " +
            "from each of its signers, and a rule with policies needs the signatures its policies require.")
        #expect(actionableMessage(for: simulationFailure(code: 3000)) == "Simulation failed: Error(Contract, #3000)")
    }
}
