# OpenZeppelin Smart Account Demo - iOS/macOS Stellar SDK

A native Swift demo application for testing the OpenZeppelin smart-account support in the iOS/macOS Stellar SDK with WebAuthn passkey authentication on Stellar testnet. The app covers wallet creation, token transfers, multi-signer authorization, on-chain context rule management, and an agent-signer flow that delegates scoped, spend-capped authority to an autonomous agent.

The primary purpose of this app is to test and validate the SDK's smart-account support. It is not intended as a production application template.

## Features

The demo includes 10 user-facing screens.

### 1. Main Dashboard
Wallet status display with XLM and DEMO token balances, navigation to all other screens, activity log showing SDK operations in real time, balance refresh, and wallet disconnect.

### 2. Wallet Creation
Collects a username, registers a passkey via the platform's WebAuthn provider, deploys a smart account contract to testnet, funds the wallet with XLM via Friendbot, and mints 10,000 DEMO tokens. Displays the credential ID, contract address, transaction hash, and initial balances on completion. When the mint fails, the wallet is still created and the result shows "DEMO mint failed:" with the reason in place of a DEMO balance. With "Auto-deploy after passkey registration" off, creation registers the passkey and signs the deployment without connecting: an existing connection is preserved and a disconnected app stays disconnected. Deploy the pending wallet from its creation result or Connect Wallet, Pending Deployments. A confirmed deployment with a later failure shows that error without a Deploy action.

### 3. Wallet Connection
At start the app tries to restore the saved session without a passkey prompt; Create Wallet and Connect Wallet stay disabled meanwhile. If the app cannot restore the saved session's wallet without a prompt, as after an update from an earlier version, the disconnected dashboard shows its address and Connect to Your Wallet in place of Create Wallet until the app connects to that wallet with its passkey. After Disconnect the app restores nothing. Every passkey connect, including a restored session, checks the wallet's accepted build (see [Configuration](#configuration)) and this device's record or the wallet's creation history. The passkey's rule must be unexpired and hold it exactly once: rule 0 for the creating passkey, the recorded rule for an added one. A record on this device is its approval of a passkey for a wallet, saved when the wallet's creation is confirmed or when the passkey is confirmed here; a pending creation record grants no approval. The Connect Wallet screen offers:
- **Connect with Passkey** -- restores a usable saved session. Otherwise it asks for a passkey and opens the wallet that passkey created or the wallet this device approved it for.
- **Open Wallet by Address** -- opens the wallet at the address you enter without a passkey. The app checks only that a contract with an accepted build exists there. The dashboard then shows "Passkey: none, opened by address", and every action that signs asks for its signers. Approving in the Approval Inbox needs a connection with a passkey.
- **Pending Deployments** -- deploys credentials where the passkey was registered but on-chain deployment did not complete; a confirmed wallet is connected even if subsequent funding fails.

### 4. Transfer
Send XLM or DEMO tokens from the connected smart account to a G or C address other than the wallet itself. When the account has multiple signers (from context rules), a signer picker allows selecting which signers co-authorize the transaction. Supports both single-passkey and multi-signer transfer paths. Signing with a passkey signer triggers a WebAuthn authentication ceremony to sign the Soroban authorization entry.

### 5. Context Rules
Lists the account's authorization rules with IDs 0 to 24. Each rule card shows its ID, name, context type (Default, CallContract, CreateContract, CreateContractExternalRef), signers, policies, and expiry. Supports expanding rules for detail view, removing rules (with a safety check preventing removal of the last rule), and navigating to the rule builder for creating or editing rules.

### 6. Context Rule Builder
Form for creating or editing a context rule. Configure the context type, rule name, optional expiry (as a ledger offset converted to an absolute ledger number), signers (passkey, delegated G-address, raw Ed25519), and policy contracts (threshold, spending limit, weighted threshold) with their parameters. In edit mode, you can rename the rule, change its expiry, add or remove signers, and add, remove, or modify policies. Edits use separate transactions, sometimes two per policy change; completed transactions remain after a failure. When an edit adds signers, it applies the name and signer changes and stops; edit the rule again to apply the policy and expiry changes. The result card offers to let each passkey registered in that submission connect on this device. Removing a passkey signer or its rule removes its record on this device unless the passkey can still connect.

### 7. Account Signers
Displays the unique signers of the rules Context Rules lists, each with its type (passkey, delegated G-address, raw Ed25519), identifier, and the rules it belongs to. An added passkey without a record on this device, for example one added on another device, gets "Confirm on this device", which lets it connect here. The button needs a connection with a passkey that has a record here. It shows one passkey prompt and sends no transaction.

### 8. Approve
Grants an allowance on the DEMO token to another address and reads the allowance back. This screen demonstrates an arbitrary contract call: unlike Transfer (which uses the dedicated transfer helper), Approve invokes the token's `approve` function through the generic contract-call path, with both single-signer and multi-signer support.

### 9. Delegate to an Agent
Opens from Context Rules (Delegate to Agent). Creates an on-chain context rule that scopes a raw Ed25519 agent key to a single token contract, with a spending cap per rolling ledger window and an expiry. The agent can then sign transfers within that scope without a passkey. The result card exposes the agent key, the scoped token contract, and the transaction hash as copyable values for wiring the reference agent.

### 10. Approval Inbox
Reached from the bell on the Main Dashboard, which badges the count of pending escalations. When the agent attempts an over-cap call, the call is rejected and the agent escalates it to the coordination server. The inbox lists each pending request with its decoded call, and the user approves it (signing with the owner's passkey while the SDK selects the authorizing context rule) or rejects it. An approved request shows its on-chain transaction hash as a copyable value. If the SDK cannot select one authorizing rule (error 7003), nothing is submitted and the request stays pending. The inbox signs with the owner's passkey only. An authorizing rule without policies must therefore have that passkey as its only signer. "Retry report" appears when the call succeeded but notifying the agent failed: it resends the report without repeating the call.

## Architecture

SDK integration starts in `Sources/Flows/`; the iOS and macOS shells share the screen bodies in `Sources/Components/`.

## Agent-signer flow

In the agent-signer flow, a user delegates a scoped, spend-capped Ed25519 authority to an autonomous agent (Delegate to an Agent), and the agent signs calls within that scope. An over-cap call is rejected and escalated to the user (Approval Inbox). Two Swift subprojects support it:

- `coordination_server/`: a Swift/Hummingbird service that relays escalated calls between the agent and the app.
- `reference_agent/`: a macOS executable that connects to the smart account headlessly (`connectToContract`), attempts a token transfer, and escalates over-cap calls.

See [documentation/agent-flow.md](documentation/agent-flow.md) for the end-to-end runbook, plus the per-component [coordination_server/README.md](coordination_server/README.md) and [reference_agent/README.md](reference_agent/README.md).

## Prerequisites

- iOS 18.0+ / macOS 15.0+
- Xcode 16.0+
- xcodegen 2.44+ (`brew install xcodegen`)
- Passkey (WebAuthn) features require the Associated Domains configuration in [PASSKEY_SETUP.md](PASSKEY_SETUP.md). The demo is preconfigured for `soneso.com` (works on the iOS Simulator as-is).
- The demo builds against the stellar-ios-mac-sdk branch `oz-hardening` (`project.yml`), because it uses SDK features not yet released, such as `confirmPasskeySigner`.

## Building and Running

The Xcode project file is generated by xcodegen and is gitignored. Regenerate it after every clone and after every edit to `project.yml`.

```bash
xcodegen generate
open SmartAccountDemo.xcodeproj
```

The `name=iPhone 16` destination in the commands below must match a simulator available on your machine; device names and runtimes vary by Xcode version. List yours with `xcrun simctl list devices available` and substitute as needed (for example pin the runtime with `,OS=18.6`, or choose another model).

### iOS

CLI build:

```bash
xcodebuild -project SmartAccountDemo.xcodeproj \
           -scheme SmartAccountDemo \
           -destination 'platform=iOS Simulator,name=iPhone 16' \
           build
```

CLI tests:

```bash
xcodebuild -project SmartAccountDemo.xcodeproj \
           -scheme SmartAccountDemo \
           -destination 'platform=iOS Simulator,name=iPhone 16' \
           test
```

### macOS

CLI build:

```bash
xcodebuild -project SmartAccountDemo.xcodeproj \
           -scheme SmartAccountDemoMac \
           -destination 'platform=macOS' \
           build
```

CLI tests:

```bash
xcodebuild -project SmartAccountDemo.xcodeproj \
           -scheme SmartAccountDemoMac \
           -destination 'platform=macOS' \
           test
```

### Physical-device builds

Physical-device builds require a signing team. The committed `Configs/Shared.xcconfig` conditionally includes a gitignored `Configs/Local.xcconfig` that injects `DEVELOPMENT_TEAM`, so your team selection survives every `xcodegen generate`:

```bash
cp Configs/Local.xcconfig.example Configs/Local.xcconfig
```

Then set your Apple Developer Team ID in `Configs/Local.xcconfig`:

```
DEVELOPMENT_TEAM = ABCD12EFGH
CODE_SIGN_STYLE = Automatic
```

`Local.xcconfig` is gitignored, so each developer keeps their own. Signing then persists across project regenerations without manual reconfiguration.

As a fallback, you can set the team in Xcode after each `xcodegen generate` (target → Signing & Capabilities → Team), but this must be redone every time the project is regenerated.

For passkey work on your own build, the `apple-app-site-association` file on the relying-party domain must list your app; see [PASSKEY_SETUP.md](PASSKEY_SETUP.md).

## Passkey / WebAuthn Configuration

Passkeys are bound to a Relying Party (RP) ID. Each Apple platform links to the RP domain via an Associated Domains entitlement plus a hosted `apple-app-site-association` file:

| Platform | Dev configuration |
|----------|-------------------|
| iOS | `?mode=developer`: direct AASA fetch; needs development signing and Associated Domains Development enabled on the device |
| macOS | The same suffix, plus `sudo swcutil developer-mode -e true` once per machine |

Demo defaults:

- **RP ID:** `soneso.com` (configured in `DemoConfig.swift`)
- **Associated Domains entitlement:** `webcredentials:soneso.com?mode=developer`
- **apple-app-site-association:** hosted at `https://soneso.com/.well-known/apple-app-site-association`

See [PASSKEY_SETUP.md](PASSKEY_SETUP.md) for the full setup procedure, the AASA template, and the steps required to switch to a custom domain.

## Configuration

All testnet configuration lives in `Sources/Config/DemoConfig.swift`:

| Setting | Description |
|---|---|
| `rpcURL` | Soroban RPC endpoint |
| `networkPassphrase` | Stellar testnet passphrase |
| `defaultRelayerURL` | Fee-sponsored submission: `https://smart-account-relayer-proxy-next.soneso.workers.dev`. Required for deployments and wallet transactions (error 5003). |
| `defaultIndexerURL` | Lookup: `https://testnet.mercurydata.app/rest/smart-account-indexer`; an empty string uses the SDK's default testnet indexer. |
| `defaultRpId` | WebAuthn Relying Party ID (`soneso.com`) |
| `rpName` | Display name for passkey prompts |
| `reownProjectId` | Reown project ID for external-wallet connect; see [Reown Project ID](#reown-project-id). |
| `maxContextRuleScanId` | The SDK scans rule IDs from 0 up to one less than this value (default `25`: IDs 0 to 24) |
| `coordinationURL` | Coordination server of the agent-signer flow (`http://localhost:8787`); override with the `COORDINATION_URL` environment variable; to start it, see [documentation/agent-flow.md](documentation/agent-flow.md) |
| `coordinationToken` | Its access token; override with the `COORDINATION_TOKEN` environment variable |

`acceptedWasmHashes` lists the accepted builds, OpenZeppelin stellar-contracts v0.8.0 and v0.7.0, which the reference agent also accepts. A wallet with other code does not connect (`SmartAccountWalletException.CodeNotAccepted`, 2005).

DEMO token settings (`demoToken*`) deploy and mint the test token; its admin seed is public on purpose, since the demo runs on testnet only.

The demo signs legacy `ADDRESS` authorization, not `ADDRESS_V2`. The relayer it submits through does not parse the newer format yet, and the external wallets it connects to are not confirmed to sign it.

## External Wallet Connection

The demo supports connecting an external Stellar wallet (Freighter) as a delegated signer, as an alternative to entering a secret key manually.

| Platform | Method | Requirement |
|---|---|---|
| iOS (device) | WalletConnect v2 (Reown) | Freighter Mobile on the same device |
| iOS (Simulator) | Not available | Connect button is hidden |
| macOS | Not available | Reown is not linked |

### Reown Project ID

External-wallet connect requires a Reown project ID, which is user-supplied and not shipped with the demo. Register a free project ID at [cloud.reown.com](https://cloud.reown.com) and set `reownProjectId` in `DemoConfig.swift`. When it is unset (the default), the external-wallet connector is not installed and the "Connect Wallet" UI is hidden; the passkey and keypair signer flows are unaffected.

### iOS App Group

Physical iOS builds require the App Group; external-wallet pairing also needs the Reown allowlist. See the "Reown App Group" section in [PASSKEY_SETUP.md](PASSKEY_SETUP.md).

## License

Copyright 2026 Soneso

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
