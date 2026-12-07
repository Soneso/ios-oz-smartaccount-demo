# reference-agent

Autonomous reference agent for the OpenZeppelin smart-account demo. It is the
standalone implementation of step 3 of the five-step agent flow: an autonomous
process that acts within scoped, user-delegated authority.

Given an existing smart account and its own delegated Ed25519 key, the agent:

1. Connects to the smart account headlessly (in-memory storage, no WebAuthn
   provider) using only the smart-account contract ID, via the SDK's
   `OZWalletOperations.connectToContract(contractId:)` method — no passkey
   credential required.
2. Registers its Ed25519 keypair as an external signer through the
   verifier-contract path, via the same `OZExternalEd25519SignerAdapter`
   callback the demo app uses.
3. Attempts a scoped contract call (token `transfer`) through the multi-signer
   pipeline with an `OZSelectedSigner.ed25519` selected signer, routed through
   the relayer (gasless).
4. Classifies the outcome. On success it logs the transaction hash. On a policy
   rejection it parses the on-chain contract error code (`#<digits>`) and
   matches it against `OZContractErrorCodes`.
5. Escalates a rejection to the coordination server, then polls until the user
   resolves it. The agent does **not** re-submit on approval: the mobile app
   re-submits the call with the owner's passkey and the SDK selects the
   authorizing context rule; the agent only learns the outcome by polling.

## Run mechanism

The agent is a macOS Swift executable. Build and run with SwiftPM from this
directory:

```sh
# Unit tests (no network, all mocked):
swift test

# Live end-to-end run (testnet + a running coordination server):
AGENT_RUN_LIVE=true \
AGENT_SMART_ACCOUNT=C... \
AGENT_SECRET_SEED=<64-hex> \
AGENT_DESTINATION=G... \
AGENT_COORDINATION_URL=http://localhost:8787 \
AGENT_COORDINATION_TOKEN=dev-token-change-me \
swift run reference-agent
```

`AGENT_RUN_LIVE` gates the live run: without it, and without a complete config,
running the executable prints usage and touches nothing. A live run requires a
smart account that already has the agent's Ed25519 key registered as a scoped
signer (the step-2 delegation flow).

## SDK dependency

This package requires the published `stellarsdk` 3.8.1 or later, which provides
`connectToContract` (headless smart-account connect) and the auto-fund
RPC-visibility poll fix.

## Bootstrap: get the agent's public key (print-key mode)

Before a full live config exists, obtain the agent's identity. The print-key
mode derives or generates an Ed25519 keypair and nothing else — it does not need
the rest of the live config. It is gated on `AGENT_PRINT_KEY` (or `--print-key`).

```sh
# Generate a fresh 64-hex seed + 64-hex public key (no other config needed):
AGENT_PRINT_KEY=true swift run reference-agent
```

Look for the `[agent] [KEY]` lines:

```
[agent] [KEY] Generated a new agent Ed25519 keypair.
[agent] [KEY] AGENT_SECRET_SEED (copy into the agent config, keep secret): <64-hex>
[agent] [KEY] Agent public key (paste into Delegate-to-agent): <64-hex>
```

Copy the 64-hex seed into `AGENT_SECRET_SEED` (keep it secret) and paste the
64-hex public key into the demo's Delegate-to-agent screen. To re-derive the
public key for a seed you already hold — the secret is never printed back:

```sh
AGENT_PRINT_KEY=true AGENT_SECRET_SEED=<64-hex> swift run reference-agent
```

The keygen itself lives in `Sources/ReferenceAgentCore/AgentKeygen.swift`
(`resolveAgentKey`, `formatAgentKeyOutput`, `shouldPrintAgentKey`) and is
unit-tested in `Tests/ReferenceAgentCoreTests/AgentKeygenTests.swift`.

## Configuration

`AgentConfig.resolve()` layers configuration sources, highest precedence first:
command-line arguments (`--kebab-key=value`) over environment variables
(`AGENT_UPPER_SNAKE`) over an optional JSON file (`--config` /
`AGENT_CONFIG_FILE`, keys are the camelCase field names) over the built-in
defaults.

### Static defaults (testnet)

| Field | Env var | Default |
|-------|---------|---------|
| `rpcUrl` | `AGENT_RPC_URL` | `https://soroban-testnet.stellar.org` |
| `networkPassphrase` | `AGENT_NETWORK_PASSPHRASE` | `Test SDF Network ; September 2015` |
| `accountWasmHash` | `AGENT_ACCOUNT_WASM_HASH` | `c514d35e…1004b9e1` |
| `webauthnVerifierAddress` | `AGENT_WEBAUTHN_VERIFIER` | `CB26VN37…G7NKY` |
| `ed25519VerifierAddress` | `AGENT_ED25519_VERIFIER` | `CAW2Z46I…F7AJ6` |
| `relayerUrl` | `AGENT_RELAYER_URL` | `https://smart-account-relayer-proxy-next.soneso.workers.dev` (empty disables) |
| `tokenContractId` | `AGENT_TOKEN_CONTRACT` | `CDLZFC3S…GCYSC` (XLM SAC) |
| `tokenDecimals` | `AGENT_TOKEN_DECIMALS` | `7` |
| `amount` | `AGENT_AMOUNT` | `1` |
| `coordinationBaseUrl` | `AGENT_COORDINATION_URL` | `http://localhost:8787` |
| `coordinationToken` | `AGENT_COORDINATION_TOKEN` | `dev-token-change-me` |
| `pollIntervalSeconds` | `AGENT_POLL_INTERVAL_SECONDS` | `3` |
| `pollMaxAttempts` | `AGENT_POLL_MAX_ATTEMPTS` | `40` |

The agent accepts the account builds in `AgentDefaults.acceptedWasmHashes`:
the current `c514d35e…` (v0.8.0, PREIMAGE_V1) and `86b49fe0…` (v0.7.0,
LEGACY_CONCAT through `AgentDefaults.authDigestSchemes`). A configured
`accountWasmHash` that is not in that list is added to it. A build outside the
SDK's digest table needs an entry in `AgentDefaults.authDigestSchemes`;
otherwise kit construction fails with the SDK's configuration message.

The known testnet policy contract addresses of OZ stellar-contracts v0.8.0
(threshold, spending-limit, weighted-threshold) are available as
`AgentDefaults.knownPolicies` for operators
wiring up delegation; the agent does not install policies itself.

### Per-run values (no default — supplied for each run)

These identify the specific account and the agent's own delegated identity. They
are produced by the mobile demo's step-2 delegation flow, which registers the
agent's Ed25519 key as a scoped signer on the smart account.

| Field | Env var | Description |
|-------|---------|-------------|
| `smartAccountContractId` | `AGENT_SMART_ACCOUNT` | Deployed smart-account C-address |
| `agentSecretSeed` | `AGENT_SECRET_SEED` | Agent Ed25519 secret seed as raw 64-character hex (32 bytes) |
| `destinationAddress` | `AGENT_DESTINATION` | Transfer recipient (`G...` or `C...`) |

`AgentConfig.validateForLiveRun()` checks that these are present and well-formed;
`Agent.fromConfig` calls it before wiring the kit.

## Rejection, escalation, and polling

When the scoped call is rejected with an on-chain contract error code, the agent
posts the rejected call to the coordination server and polls for resolution.

- `POST /requests` body: `{ smartAccount, target, targetFn, args, amount, reason }`.
  `args` is the list of base64-encoded `SCValXDR` strings — the exact call
  arguments, so the mobile inbox can rebuild the call verbatim. `reason` is the
  integer contract error code.
- The server returns the created object with a server-assigned `id` and
  `status: "pending"`.
- The agent then polls `GET /requests/{id}` every `pollInterval` until `status`
  becomes `approved` (with a `resultHash`) or `rejected`, or until
  `pollMaxAttempts` is exhausted.

All `/requests*` calls send `Authorization: Bearer <coordinationToken>`. See
`coordination_server/README.md` for the full wire contract.

The run returns a terminal `AgentResult`:

- `.callSucceeded(hash)` — confirmed on-chain; no escalation.
- `.callFailed(message)`: non-policy failure (e.g. network), or a rule or
  code refusal during the scoped call; not escalated.
- `.escalationApproved(requestId, resultHash, errorCode)` — user approved; the
  app signed with the owner's passkey and the SDK selected the rule.
- `.escalationRejected(requestId, errorCode, note)` — user declined.
- `.escalationPending(requestId, errorCode, attempts)` — no resolution within
  the poll budget.

A refused account build (`SmartAccountWalletException.CodeNotAccepted`, 2005)
stops the connection and aborts the run without escalation.

## Architecture

The SDK submission and the coordination HTTP client sit behind small protocols
(`WalletSession`, `MultiSignerContractCall`, `CoordinationClient`, `AgentLogger`),
so the orchestration in `AgentRunner` is unit-tested across the success,
rejection, escalate-and-approved, escalate-and-rejected, and pending paths
without a network or a live account. `Agent.fromConfig` wires the production
implementations: an `OZSmartAccountKit`, an `HttpCoordinationClient`, and the
agent's `AgentEd25519SignerAdapter`.

```
Sources/
  ReferenceAgentCore/
    Agent.swift                       production assembly + SDK-backed adapters
    AgentConfig.swift                 config + defaults + resolution
    AgentEd25519SignerAdapter.swift   OZExternalEd25519SignerAdapter
    AgentKeygen.swift                 print-key bootstrap (derive/generate key)
    AgentRunner.swift                 orchestration + protocols + results
    CoordinationClient.swift          coordination REST client + model
    Hex.swift                         lowercase-hex encode/validate/decode
    Outcome.swift                     contract-call outcome classification
  reference-agent/
    main.swift                        entry point (env-gated: print-key / live / usage)
Tests/
  ReferenceAgentCoreTests/
    AgentConfigTests.swift            config resolution + validation
    AgentEd25519SignerAdapterTests.swift  adapter sign/clear + headless kit build
    AgentKeygenTests.swift            keygen derive/generate/format unit tests
    AgentRunnerTests.swift            success / rejection / escalation paths
    CoordinationClientTests.swift     REST wire-format tests (URLProtocol stub)
    OutcomeTests.swift                error-code parsing + classification
    StubURLProtocol.swift             in-process URLProtocol test double
```

## Status

The agent code and its unit tests stand alone. A full live end-to-end run
additionally requires a smart account that already has the agent's Ed25519 key
registered as a scoped signer — produced by the step-2 delegation flow.
