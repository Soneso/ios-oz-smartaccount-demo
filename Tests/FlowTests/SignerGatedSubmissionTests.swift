// SignerGatedSubmissionTests.swift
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
// MARK: - Submit entry points
// ============================================================================

/// A ledger source whose read waits until ``release()``.
final class SuspendedLedgerSource: LatestLedgerSource, @unchecked Sendable {

    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var releaseAt: Int?

    /// True while a read waits.
    var isWaiting: Bool { lock.withLock { !continuations.isEmpty } }

    func latestLedgerSequence() async throws -> UInt32 {
        await withCheckedContinuation { waiting in
            let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
                continuations.append(waiting)
                guard let releaseAt, continuations.count >= releaseAt else { return [] }
                defer { continuations = [] }
                return continuations
            }
            ready.forEach { $0.resume() }
        }
        return 100
    }

    /// Lets every waiting read return.
    func release() {
        let waiting = lock.withLock {
            defer { continuations = [] }
            return continuations
        }
        waiting.forEach { $0.resume() }
    }

    /// Lets every read return as soon as `count` reads wait.
    func release(whenWaiting count: Int) {
        lock.withLock { releaseAt = count }
    }
}

@Suite("Submit entry points: signer load")
@MainActor
struct SignerGatedSubmissionTests {

    private static func failingLedger() -> MockLatestLedgerSource {
        let ledger = MockLatestLedgerSource()
        ledger.error = MockTransferNetworkError(detail: "ledger down")
        return ledger
    }

    /// Waits until `ledger` holds a read; records an issue when it never does.
    private func untilWaiting(_ ledger: SuspendedLedgerSource) async {
        #expect(await eventually { ledger.isWaiting }, "the submission waits for the ledger read")
    }

    @Test("Transfer: nothing is submitted while the load is pending; the transfer follows the load")
    func transfer_pendingLoad() async throws {
        let txOps = MockTransactionOperations()
        txOps.result = TransferFixtures.successResult()
        let ledger = SuspendedLedgerSource()
        let made = TransferFixtures.makeFlow(txOps: txOps, ledgerSource: ledger)

        let transfer = Task {
            try await made.flow.authorizeAndTransfer(
                tokenContract: RequirementFixtures.token,
                recipient: TransferFixtures.recipientG,
                amount: "1",
                tokenLabel: "XLM"
            ) { _ in nil }
        }
        await untilWaiting(ledger)
        #expect(txOps.callCount == 0)
        ledger.release()
        let outcome = try await transfer.value

        guard case .submitted = outcome else {
            Issue.record("Expected a submitted transfer, got \(outcome)")
            return
        }
        #expect(txOps.callCount == 1)
    }

    @Test("Transfer: a failed load submits nothing and carries the message")
    func transfer_failedLoad() async throws {
        let txOps = MockTransactionOperations()
        txOps.result = TransferFixtures.successResult()
        let multiOps = MockMultiSignerManager()
        let made = TransferFixtures.makeFlow(txOps: txOps, multiOps: multiOps, ledgerSource: Self.failingLedger())

        let outcome = try await made.flow.authorizeAndTransfer(
            tokenContract: RequirementFixtures.token,
            recipient: TransferFixtures.recipientG,
            amount: "1",
            tokenLabel: "XLM"
        ) { _ in nil }

        guard case .failed(let message) = outcome else {
            Issue.record("Expected a failed load, got \(outcome)")
            return
        }
        #expect(message.contains("ledger down"))
        #expect(txOps.callCount == 0)
        #expect(multiOps.callCount == 0)
    }

    @Test("Transfer: the picker gets the fresh requirement; a dismissed picker submits nothing")
    func transfer_pickerGetsRequirement() async throws {
        let ctxOps = MockContextRuleManager()
        let signers = [RequirementFixtures.connectedPasskey, RequirementFixtures.delegated]
        ctxOps.result = [RequirementFixtures.rule(id: 0, signers: signers)]
        let txOps = MockTransactionOperations()
        let made = TransferFixtures.makeFlow(txOps: txOps, ctxOps: ctxOps)
        let offered = Box<SignerLoad?>(nil)

        let outcome = try await made.flow.authorizeAndTransfer(
            tokenContract: RequirementFixtures.token,
            recipient: TransferFixtures.recipientG,
            amount: "1",
            tokenLabel: "XLM"
        ) { load in
            offered.value = load
            return nil
        }

        guard case .cancelled = outcome else {
            Issue.record("Expected a cancelled transfer, got \(outcome)")
            return
        }
        #expect(RequirementFixtures.keys(offered.value?.requirement) == signers.map(\.signer.uniqueKey))
        #expect(txOps.callCount == 0)
    }

    /// A transfer flow connected to its wallet without a passkey, whose rule
    /// holds `signers`; both submission paths succeed.
    private static func headlessTransfer(
        signers: [TransferSignerInfo],
        txOps: MockTransactionOperations,
        multiOps: MockMultiSignerManager
    ) -> MadeFlow {
        let ctxOps = MockContextRuleManager()
        ctxOps.result = signers.isEmpty ? [] : [RequirementFixtures.rule(id: 0, signers: signers)]
        txOps.result = TransferFixtures.successResult()
        multiOps.result = TransferFixtures.successResult()
        let state = DemoState()
        state.applyConnection(contractId: TransferFixtures.contractId, credentialId: nil)
        return TransferFixtures.makeFlow(txOps: txOps, multiOps: multiOps, ctxOps: ctxOps, state: state)
    }

    private static func transfer(
        _ flow: TransferFlow,
        pick: (SignerLoad) async -> PickedSigners?
    ) async throws -> AuthorizedSubmission<TransferResult> {
        try await flow.authorizeAndTransfer(
            tokenContract: RequirementFixtures.token,
            recipient: TransferFixtures.recipientG,
            amount: "1",
            tokenLabel: "XLM",
            pick: pick
        )
    }

    @Test(
        "Without a connected passkey the picker opens for one and for several signers; the choice signs",
        arguments: [1, 2]
    )
    func headless_pickerForEverySigner(signerCount: Int) async throws {
        let signers = Array([RequirementFixtures.connectedPasskey, RequirementFixtures.delegated].prefix(signerCount))
        let txOps = MockTransactionOperations()
        let multiOps = MockMultiSignerManager()
        let made = Self.headlessTransfer(signers: signers, txOps: txOps, multiOps: multiOps)
        let offered = Box<[String]>([])
        let passkey = RequirementFixtures.connectedPasskey.signer

        let outcome = try await Self.transfer(made.flow) { load in
            offered.value = load.signers.map(\.signer.uniqueKey)
            return PickedSigners(chosen: [passkey])
        }

        guard case .submitted = outcome else {
            Issue.record("Expected a submitted transfer, got \(outcome)")
            return
        }
        #expect(offered.value == signers.map(\.signer.uniqueKey))
        #expect(txOps.callCount == 0)
        #expect(multiOps.callCount == 1)
    }

    @Test("Without a connected passkey an empty signer list ends the transfer without submitting")
    func headless_emptySigners() async throws {
        let txOps = MockTransactionOperations()
        let multiOps = MockMultiSignerManager()
        let made = Self.headlessTransfer(signers: [], txOps: txOps, multiOps: multiOps)
        let picks = Box(0)

        let outcome = try await Self.transfer(made.flow) { _ in
            picks.value += 1
            return nil
        }

        guard case .needsPasskey(let message) = outcome else {
            Issue.record("Expected needsPasskey, got \(outcome)")
            return
        }
        #expect(message == "Transferring needs a connection with a passkey.")
        #expect(picks.value == 0)
        #expect(txOps.callCount == 0)
        #expect(multiOps.callCount == 0)
    }

    @Test("Approve: a failed load submits nothing and resolves no expiration")
    func approve_failedLoad() async throws {
        let made = ApproveFixtures.makeFlow(ledgerSource: Self.failingLedger())
        made.contractOps.result = ApproveFixtures.successResult()
        let expirationReads = Box(0)

        let outcome = try await made.flow.authorizeAndApprove(
            tokenContract: ApproveFixtures.demoTokenContract,
            spenderAddress: ApproveFixtures.spenderG,
            amount: "1",
            expirationLedger: { expirationReads.value += 1; return 1_000 },
            pick: { _ in nil }
        )

        guard case .failed = outcome else {
            Issue.record("Expected a failed load, got \(outcome)")
            return
        }
        #expect(made.contractOps.callCount == 0)
        #expect(expirationReads.value == 0)
    }

    @Test("Approve: nothing is submitted while the load is pending")
    func approve_pendingLoad() async throws {
        let ledger = SuspendedLedgerSource()
        let made = ApproveFixtures.makeFlow(ledgerSource: ledger)
        made.contractOps.result = ApproveFixtures.successResult()

        let approval = Task {
            try await made.flow.authorizeAndApprove(
                tokenContract: ApproveFixtures.demoTokenContract,
                spenderAddress: ApproveFixtures.spenderG,
                amount: "1",
                expirationLedger: { 1_000 },
                pick: { _ in nil }
            )
        }
        await untilWaiting(ledger)
        #expect(made.contractOps.callCount == 0)
        ledger.release()
        _ = try await approval.value

        #expect(made.contractOps.callCount == 1)
    }

    @Test("Rule change: nothing is removed while the load is pending or after it failed")
    func ruleChange_pendingThenFailedLoad() async throws {
        let manager = MockContextRuleManagerFull()
        manager.listResult = [RequirementFixtures.rule(id: 0, signers: [RequirementFixtures.connectedPasskey])]
        manager.removeResult = OZTransactionResult(success: true, hash: InboxFixtures.txHash, error: nil)
        let pending = SuspendedLedgerSource()
        let made = ContextRuleFixtures.makeFlow(manager: manager, ledgerSource: pending)
        let removal = Task {
            try await made.flow.authorizeRuleChange(
                action: "Removing a rule",
                pick: { _ in nil },
                submit: Self.removeRule(with: made.flow)
            )
        }
        await untilWaiting(pending)
        #expect(manager.removeCallCount == 0)
        pending.release()
        _ = try await removal.value
        let afterPending = manager.removeCallCount

        let failing = ContextRuleFixtures.makeFlow(manager: manager, ledgerSource: Self.failingLedger())
        let outcome = try await failing.flow.authorizeRuleChange(
            action: "Removing a rule",
            pick: { _ in nil },
            submit: Self.removeRule(with: failing.flow)
        )

        #expect(afterPending == 1)
        guard case .failed = outcome else {
            Issue.record("Expected a failed load, got \(outcome)")
            return
        }
        #expect(manager.removeCallCount == 1)
    }

    /// Removes rule 1 with the authorized signers.
    private static func removeRule(with flow: ContextRuleFlow) -> (AuthorizedSigners) async throws -> String {
        { authorized in
            try await flow.removeContextRule(
                ruleId: 1,
                ruleName: "rule-1",
                totalRuleCount: 2,
                selectedSigners: authorized.picked.chosen,
                delegatedSecrets: authorized.picked.delegatedSecrets
            )
        }
    }

    private static let delegation = DelegationRequest(
        agentPublicKey: DelegateFixtures.agentKeyHex,
        tokenContract: DelegateFixtures.tokenContract,
        amount: "100.0",
        periodLedgers: 17_280,
        validUntilOffsetLedgers: 0,
        tokenDecimals: 7
    )

    @Test("Delegation: a failed load submits nothing; chosen signers authorize the new rule")
    func delegation_failedLoadThenPickedSigners() async {
        let manager = MockContextRuleManagerFull()
        manager.listError = MockContextRuleNetworkError(detail: "rpc down")
        manager.addResult = OZTransactionResult(success: true, hash: InboxFixtures.txHash, error: nil)
        let (flow, _) = DelegateFixtures.make(manager: manager)
        func delegate(_ pick: (SignerLoad) async -> PickedSigners?) async -> AuthorizedSubmission<DelegationResult> {
            await flow.authorizeAndDelegate(Self.delegation, pick: pick)
        }

        let failed = await delegate { _ in nil }
        let afterFailure = manager.addCallCount
        manager.listError = nil
        manager.listResult = [RequirementFixtures.rule(
            id: 0, signers: [RequirementFixtures.connectedPasskey, RequirementFixtures.delegated]
        )]
        let submitted = await delegate { _ in PickedSigners(chosen: [RequirementFixtures.delegated.signer]) }

        guard case .failed(let message) = failed, case .submitted(let result) = submitted else {
            Issue.record("Expected a failed then a submitted delegation, got \(failed) and \(submitted)")
            return
        }
        #expect(message.contains("rpc down"))
        #expect(afterFailure == 0)
        #expect(result.success)
        #expect(manager.lastAddSelectedSigners.count == 1)
    }
}
