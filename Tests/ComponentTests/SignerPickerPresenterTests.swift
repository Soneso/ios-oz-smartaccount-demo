// SignerPickerPresenterTests.swift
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

@Suite("SignerPickerPresenter")
@MainActor
struct SignerPickerPresenterTests {

    private static let one = load([RequirementFixtures.connectedPasskey])
    private static let two = load([RequirementFixtures.connectedPasskey, RequirementFixtures.delegated])

    private static func load(_ signers: [TransferSignerInfo]) -> SignerLoad {
        SignerLoad(signers: signers, requirement: nil, storedCredentialIds: [])
    }

    private static func keys(_ load: SignerLoad?) -> [String]? {
        load?.signers.map { $0.signer.uniqueKey }
    }

    /// Opens `load` in a task and waits until its request is published.
    private func open(
        _ presenter: SignerPickerPresenter,
        _ load: SignerLoad
    ) async -> (Task<PickedSigners?, Never>, UUID?) {
        let before = presenter.request?.id
        let task = Task { await presenter.present(load) }
        _ = await eventually { presenter.request != nil && presenter.request?.id != before }
        return (task, presenter.request?.id)
    }

    /// The task's result within 5 s: `.some` with the result, `.none` when it
    /// is still suspended (a task group would wait for the suspended task).
    private func outcome(_ task: Task<PickedSigners?, Never>) async -> PickedSigners?? {
        let result = Box<PickedSigners??>(.none)
        Task { result.value = .some(await task.value) }
        for _ in 0..<50 {
            if case .some = result.value { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return result.value
    }

    /// Whether `result` is an operation that ended as dismissed.
    private func dismissed(_ result: PickedSigners??) -> Bool {
        if case .some(.none) = result { return true }
        return false
    }

    @Test("The request carries its load; confirming resumes once, the sheet's later dismissal is ignored")
    func confirm_resumesOnce() async throws {
        let presenter = SignerPickerPresenter()
        let (picking, id) = await open(presenter, Self.two)
        let request = try #require(id)
        #expect(Self.keys(presenter.request?.load) == Self.keys(Self.two))

        presenter.finish(request, with: PickedSigners(chosen: [RequirementFixtures.delegated.signer]))
        presenter.finish(request, with: nil)
        let picked = await outcome(picking)

        #expect(picked??.chosen.map { $0.uniqueKey } == [RequirementFixtures.delegated.signer.uniqueKey])
        #expect(presenter.request == nil)
    }

    @Test("Opening B ends A as dismissed; a late dismissal of A leaves B open")
    func lateDismissal_leavesNewRequest() async throws {
        let presenter = SignerPickerPresenter()
        let (first, firstId) = await open(presenter, Self.one)
        let (second, secondId) = await open(presenter, Self.two)
        let requestA = try #require(firstId)
        let requestB = try #require(secondId)

        let firstResult = await outcome(first)
        presenter.finish(requestA, with: nil)

        #expect(dismissed(firstResult), "A ends as dismissed")
        #expect(presenter.request?.id == requestB, "B stays open")
        #expect(Self.keys(presenter.request?.load) == Self.keys(Self.two))
        presenter.finish(requestB, with: PickedSigners(chosen: []))
        #expect((await outcome(second))??.chosen.isEmpty == true, "B resumes with its own choice")
    }

    @Test("Closing ends a pending request as dismissed and later presents return nil until opened again")
    func close_endsAndRefuses() async {
        let presenter = SignerPickerPresenter()
        let (pending, _) = await open(presenter, Self.two)

        presenter.close()
        let ended = await outcome(pending)
        let refused = await outcome(Task { await presenter.present(Self.two) })

        #expect(dismissed(ended), "the pending request ends as dismissed")
        #expect(dismissed(refused), "a present while closed returns nil at once")
        #expect(presenter.request == nil, "no sheet opens while closed")
        presenter.open()
        let (reopened, id) = await open(presenter, Self.one)
        #expect(id != nil, "an open presenter shows the picker again")
        presenter.close()
        #expect(dismissed(await outcome(reopened)))
    }

    @Test("A present from an already cancelled task returns nil and leaves the open picker alone")
    func cancelledCaller_leavesOpenPicker() async throws {
        let presenter = SignerPickerPresenter()
        let (first, firstId) = await open(presenter, Self.one)
        let requestA = try #require(firstId)

        let cancelled = Task { await presenter.present(Self.two) }
        cancelled.cancel()

        #expect(dismissed(await outcome(cancelled)), "the cancelled caller gets nil")
        #expect(presenter.request?.id == requestA, "A stays open")
        presenter.finish(requestA, with: PickedSigners(chosen: []))
        #expect((await outcome(first))??.chosen.isEmpty == true, "A resumes with its own choice")
    }

    @Test("Cancelling the operation's task ends its request as dismissed")
    func taskCancellation_endsRequest() async {
        let presenter = SignerPickerPresenter()
        let (pending, _) = await open(presenter, Self.two)

        pending.cancel()

        #expect(dismissed(await outcome(pending)))
        #expect(await eventually { presenter.request == nil }, "the sheet closes")
    }
}
