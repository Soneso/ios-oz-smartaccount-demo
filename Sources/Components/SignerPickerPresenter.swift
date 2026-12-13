// SignerPickerPresenter.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Combine
import SwiftUI

// ============================================================================
// MARK: - SignerPickerRequest
// ============================================================================

/// One opening of the signer picker: the signers and requirement it shows.
///
/// A screen presents the picker with `.sheet(item:)` on this request and
/// builds the sheet from the closure's parameter, so the sheet always shows
/// the load it was opened for. A load kept in screen `@State` and read by a
/// `.sheet(isPresented:)` closure reaches the sheet only from its second
/// opening on.
public struct SignerPickerRequest: Identifiable, Sendable {
    public let id = UUID()
    public let load: SignerLoad
}

// ============================================================================
// MARK: - SignerPickerPresenter
// ============================================================================

/// Opens the signer picker for a load and suspends the operation until the
/// user confirms or dismisses it, the operation's task is cancelled, or the
/// screen goes away.
///
/// A screen opens the presenter when it appears and closes it when it
/// disappears, so an operation still loading its signers or waiting for a
/// choice when the user leaves ends as dismissed instead of waiting forever.
@MainActor
public final class SignerPickerPresenter: ObservableObject {

    /// The open picker's request; non-nil presents the sheet.
    @Published public fileprivate(set) var request: SignerPickerRequest?

    private var pending: (id: UUID, continuation: CheckedContinuation<PickedSigners?, Never>)?
    private var isClosed = false

    public init() {}

    /// Opens the picker for `load` and returns the chosen signers, or `nil`
    /// when the user dismissed it, the task was cancelled or the presenter
    /// is closed. A picker still open ends as dismissed.
    public func present(_ load: SignerLoad) async -> PickedSigners? {
        // A cancelled caller or a closed presenter leaves an open picker alone.
        guard !isClosed, !Task.isCancelled else { return nil }
        if let pending { finish(pending.id, with: nil) }
        let next = SignerPickerRequest(load: load)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = (next.id, continuation)
                request = next
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(next.id, with: nil) }
        }
    }

    /// Closes request `id` and resumes its operation with `picked`; `nil`
    /// means dismissed. Ignores a request that is no longer pending, so a
    /// late dismissal of a replaced sheet does not end the current one.
    public func finish(_ id: UUID, with picked: PickedSigners?) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        if request?.id == id { request = nil }
        pending.continuation.resume(returning: picked)
    }

    /// Lets the presenter open pickers; called when the screen appears.
    public func open() {
        isClosed = false
    }

    /// Ends a pending request as dismissed and makes every `present` return
    /// `nil` at once until `open()`; called when the screen disappears.
    public func close() {
        isClosed = true
        if let pending { finish(pending.id, with: nil) }
    }
}

// ============================================================================
// MARK: - View.signerPicker
// ============================================================================

extension View {

    /// Presents the signer picker of `presenter` with the sheet `sheet` builds
    /// from the request it was opened for. The sheet's disappearance ends only
    /// its own request; the presenter is open while this view is on screen.
    func signerPicker<Sheet: View>(
        _ presenter: SignerPickerPresenter,
        sheet: @escaping (SignerPickerRequest) -> Sheet
    ) -> some View {
        self
            .sheet(item: Binding(get: { presenter.request }, set: { presenter.request = $0 })) { request in
                sheet(request).onDisappear { presenter.finish(request.id, with: nil) }
            }
            .onAppear { presenter.open() }
            .onDisappear { presenter.close() }
    }
}
