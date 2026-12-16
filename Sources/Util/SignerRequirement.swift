// SignerRequirement.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - SignerRequirement
// ============================================================================

/// The signers an operation must carry because the rule that authorizes it
/// has no policies.
///
/// A rule without policies authorizes only when every one of its signers
/// signs.
public struct SignerRequirement: Sendable {

    /// Name of the authorizing rule.
    public let ruleName: String

    /// Every signer of the authorizing rule, as entries of the signer list the
    /// requirement was built from.
    public let signers: [TransferSignerInfo]
}

// ============================================================================
// MARK: - SignerLoad
// ============================================================================

/// The signers of the connected account and the requirement of the rule that
/// authorizes one operation, from one read of the context rules.
public struct SignerLoad: Sendable {

    /// The unique signers across every context rule.
    public let signers: [TransferSignerInfo]

    /// The signers the operation must carry, or `nil` when no such requirement
    /// is known.
    public let requirement: SignerRequirement?

    /// Credential ids of the passkeys in `requirement` that this device has
    /// stored.
    public let storedCredentialIds: Set<String>

    /// No signers and no requirement: the account is not connected.
    public static let empty = Self(signers: [], requirement: nil, storedCredentialIds: [])
}

/// Outcome of loading the signers before an operation is submitted.
public enum SignerLoadResult: Sendable {

    /// The rules and, when rule expiry matters, the latest ledger loaded.
    case loaded(SignerLoad)

    /// The load failed; `message` is safe to display. Nothing was submitted.
    case failed(message: String)
}

// ============================================================================
// MARK: - SignerRequirements
// ============================================================================

/// Resolves the rule that authorizes an operation the way the SDK does, and
/// loads the signers an operation must carry.
@MainActor
public enum SignerRequirements {

    /// Returns the signers that an operation in `context` must carry, or `nil`
    /// when the authorizing rule is not known before the signers are chosen or
    /// has policies.
    ///
    /// The SDK authorizes with the only rule that matches `context` whatever
    /// signers are selected, so that rule is the authorizing rule. A rule
    /// matches when it is a Default rule or its context equals `context`;
    /// rules whose `validUntil` lies before `latestLedger` do not match.
    /// `availableSigners` is the signer list extracted from the same `rules`.
    public static func requirement(
        rules: [OZParsedContextRule],
        context: OZContextRuleType,
        availableSigners: [TransferSignerInfo],
        latestLedger: UInt32?
    ) -> SignerRequirement? {
        let candidates = rules.filter { rule in
            if let latestLedger, let validUntil = rule.validUntil, validUntil < latestLedger {
                return false
            }
            return rule.contextType == .defaultRule || rule.contextType == context
        }
        guard candidates.count == 1, let rule = candidates.first,
              rule.policies.isEmpty, !rule.signers.isEmpty else {
            return nil
        }
        let ruleKeys = Set(rule.signers.map { $0.uniqueKey })
        return SignerRequirement(
            ruleName: rule.name,
            signers: availableSigners.filter { ruleKeys.contains($0.signer.uniqueKey) }
        )
    }

    /// Loads the signers of the connected account and the requirement of the
    /// rule that authorizes an operation in `context`, from one read of the
    /// context rules.
    ///
    /// The latest ledger, against which rule expiry is judged, comes from
    /// `ledgerSource`; its failure fails the load, because an expired rule
    /// counted as a candidate would hide the requirement. Without a ledger
    /// source no rule counts as expired. Returns ``SignerLoad/empty`` when the
    /// wallet is not connected or no manager is available.
    ///
    /// - Parameters:
    ///   - context: The context the SDK authorizes the operation under.
    ///   - failurePrefix: Leads the displayed and logged failure message.
    public static func load(
        demoState: DemoState,
        activityLog: ActivityLogState,
        contextRuleManager: (any ContextRuleManagerType)?,
        context: OZContextRuleType,
        ledgerSource: (any LatestLedgerSource)?,
        failurePrefix: String = "Could not load the account's signers"
    ) async -> SignerLoadResult {
        guard demoState.isConnected, let manager = contextRuleManager else { return .loaded(.empty) }
        do {
            let rules = try await manager.listContextRules()
            let signers = await SignerAvailability.extractSigners(
                rules: rules,
                connectedCredentialId: demoState.credentialId,
                manager: demoState.externalSigners
            )
            let latestLedger = try await ledgerSource?.latestLedgerSequence()
            let requirement = requirement(
                rules: rules,
                context: context,
                availableSigners: signers,
                latestLedger: latestLedger
            )
            let stored = await storedCredentialIds(of: requirement, storage: demoState.storage)
            return .loaded(SignerLoad(signers: signers, requirement: requirement, storedCredentialIds: stored))
        } catch {
            let message = "\(failurePrefix): \(ActivityLogState.redact(actionableMessage(for: error)))"
            activityLog.error(message)
            return .failed(message: message)
        }
    }

    /// Credential ids of the passkeys in `requirement` that `storage` holds.
    private static func storedCredentialIds(
        of requirement: SignerRequirement?,
        storage: OZStorageAdapter?
    ) async -> Set<String> {
        guard let requirement, let storage else { return [] }
        var stored: Set<String> = []
        for info in requirement.signers {
            guard let credentialId = SmartAccountBuilders.getCredentialIdStringFromSigner(signer: info.signer) else {
                continue
            }
            // An unreadable entry counts as not stored; the user selects it.
            if (try? await storage.get(credentialId: credentialId)) != nil {
                stored.insert(credentialId)
            }
        }
        return stored
    }
}

// ============================================================================
// MARK: - Signer labels for messages
// ============================================================================

public extension TransferSignerInfo {

    /// The signer's kind and short identifier for messages, such as
    /// `Passkey AbCdEf...UvWxYz`.
    var messageLabel: String {
        let identifier = signerDisplayIdentifier(for: signer)
        switch SignerKind.of(signer) {
        case .passkey:
            return "Passkey \(truncateAddress(identifier, chars: 6))"
        case .delegated:
            return "Stellar account \(identifier)"
        case .ed25519:
            return "Ed25519 \(identifier)"
        }
    }
}

// ============================================================================
// MARK: - Authorization before submission
// ============================================================================

/// Signers chosen in the signer picker with their verified secrets.
public struct PickedSigners: Sendable {

    /// The chosen signers; empty submits through the connected passkey.
    public let chosen: [any OZSmartAccountSigner]

    /// Verified secret keys of the chosen delegated signers, by G-address.
    public let delegatedSecrets: [String: String]

    /// Verified secret bytes of the chosen Ed25519 signers.
    public let ed25519Secrets: [Ed25519SecretKey: Data]

    /// Creates a selection.
    public init(
        chosen: [any OZSmartAccountSigner],
        delegatedSecrets: [String: String] = [:],
        ed25519Secrets: [Ed25519SecretKey: Data] = [:]
    ) {
        self.chosen = chosen
        self.delegatedSecrets = delegatedSecrets
        self.ed25519Secrets = ed25519Secrets
    }

    /// The connected passkey alone.
    public static let connectedPasskey = Self(chosen: [])
}

/// The signers an operation submits with and the requirement they were
/// chosen for.
public struct AuthorizedSigners: Sendable {

    /// The chosen signers, or ``PickedSigners/connectedPasskey``.
    public let picked: PickedSigners

    /// The requirement of the authorizing rule when the signers were chosen.
    public let requirement: SignerRequirement?
}

/// Outcome of an operation that loads its signers before it submits.
public enum AuthorizedSubmission<Value: Sendable>: Sendable {

    /// The operation was submitted with the loaded or chosen signers.
    case submitted(Value)

    /// The signer picker was dismissed; nothing was submitted.
    case cancelled

    /// The signers did not load; nothing was submitted. `message` is safe to display.
    case failed(message: String)

    /// Another submission of the same flow was still in progress; nothing was submitted.
    case inProgress

    /// The account has no signers to choose and no passkey is connected; nothing
    /// was submitted. `message` names the action and is safe to display.
    case needsPasskey(message: String)
}

public extension SignerRequirements {

    /// Loads the signers of an operation, waits for the load, and returns the
    /// signers to submit with: the connected passkey when `needsPicker` is
    /// false for the load, else what `pick` returns.
    ///
    /// Every submit entry point calls this first and submits only on
    /// `.submitted`, so nothing reaches the SDK while the load is pending,
    /// after it failed, or after the picker was dismissed. Without a connected
    /// passkey an empty signer list ends with `.needsPasskey`, because the SDK
    /// refuses a submission without a passkey or chosen signers.
    ///
    /// - Parameters:
    ///   - action: Names the operation in the `.needsPasskey` message, such as
    ///     `Transferring`.
    ///   - hasConnectedPasskey: Whether a passkey is connected.
    static func authorize(
        action: String,
        hasConnectedPasskey: Bool,
        load: () async -> SignerLoadResult,
        needsPicker: (SignerLoad) -> Bool,
        pick: (SignerLoad) async -> PickedSigners?
    ) async -> AuthorizedSubmission<AuthorizedSigners> {
        switch await load() {
        case .failed(let message):
            return .failed(message: message)
        case .loaded(let signerLoad):
            if signerLoad.signers.isEmpty && !hasConnectedPasskey {
                return .needsPasskey(message: needsPasskeyMessage(action))
            }
            let requirement = signerLoad.requirement
            guard needsPicker(signerLoad) else {
                return .submitted(AuthorizedSigners(picked: .connectedPasskey, requirement: requirement))
            }
            guard let picked = await pick(signerLoad) else { return .cancelled }
            return .submitted(AuthorizedSigners(picked: picked, requirement: requirement))
        }
    }

    /// The message of an action that needs a connection with a passkey.
    nonisolated static func needsPasskeyMessage(_ action: String) -> String {
        "\(action) needs a connection with a passkey."
    }

    /// Whether an operation needs the signer picker for `signerLoad`: always,
    /// except when the account has no signers or only the connected passkey.
    /// Every other signer kind signs through its selection and adapter: an
    /// Ed25519 signer needs its key entered, a delegated signer its key or
    /// wallet chosen.
    nonisolated static func needsPicker(_ signerLoad: SignerLoad) -> Bool {
        let signers = signerLoad.signers
        if signers.isEmpty { return false }
        guard signers.count == 1 else { return true }
        // A passkey can sign only when it is the connected one.
        return !(SignerKind.of(signers[0].signer) == .passkey && signers[0].canSign)
    }
}

extension AuthorizedSubmission where Value == AuthorizedSigners {

    /// The same outcome for an operation of another result type; only for an
    /// authorization that did not end in `.submitted`.
    func withoutSubmission<Other>() -> AuthorizedSubmission<Other> {
        switch self {
        case .submitted:
            preconditionFailure("withoutSubmission() called on a submitted authorization")
        case .cancelled:
            return .cancelled
        case .failed(let message):
            return .failed(message: message)
        case .inProgress:
            return .inProgress
        case .needsPasskey(let message):
            return .needsPasskey(message: message)
        }
    }
}
