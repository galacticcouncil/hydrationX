# 🔐 Security Review — NTT over EEZ (EEZTransceiver route)

Methodology: [pashov solidity-auditor](https://github.com/pashov/skills/tree/main/solidity-auditor),
upstream `main` fetched on 2026-12-30: 12 specialist attacker agents, four validation gates,
deduplicated at `(contract, function)`. One pass, memory off.

Source: branch `feat/l1-bridge` at `114b0c76` plus the uncommitted working tree, including the
executed-before-the-call check in `receiveMessage`. NTT `v2.0.0+evm`
(`c636cc15b07969e4b44de7e466c999c07e7387a9`). Core `84a5b5207880f192a6a5896cbfe0bac5249db47f`.

This is the third run on this route. The earlier reports were replaced; the status table below
carries their findings forward.

---

## Scope

|  |  |
| --- | --- |
| **Mode** | filename (feature-scoped) |
| **Files reviewed** | `bridge/src/ntt/EEZTransceiver.sol` · `bridge/src/ntt/EEZTransceiverState.sol` · `bridge/src/ntt/IEEZTransceiver.sol`<br>`bridge/src/ntt/BridgedToken.sol` · `bridge/src/eez/DeliveryReceipt.sol` · `bridge/src/eez/IProxyRegistry.sol`<br>`bridge/src/eez/IEEZRollups.sol` · `bridge/script/ntt/NttDeployment.sol` · `bridge/script/ntt/DeployNttL1.s.sol`<br>`bridge/script/ntt/DeployNttL2.s.sol` · `bridge/script/ntt/ConfigureNttL1.s.sol` |
| **Read for context** | NTT `evm/src` (`NttManager`, `ManagerBase`, `Transceiver`, `TransceiverStructs`, `TrimmedAmount`, `RateLimiter`, `PausableOwnable`) · Core `EEZ.sol`, `EEZL2.sol`, `EEZBase.sol`, `CAVEATS.md`, `CALL_PATTERN_LIMITS.md` · [route specification](../../hydration/bridge/spec.md) · [lookup-only entries](../../hydration/architecture/lookup-only-entries.md) · `bridge/test/ntt/*` |
| **Confidence threshold (1-100)** | 75 |

Completeness: 7 unique `(contract, function)` tuples in raw agent output, 7 covered below.
12 of 12 agents returned; agent 3 (economic security) reported nothing.

Design decisions given to the agents as out of scope: NTT rate limiting is off (the circuit
breaker is an open item); owner powers (`setPeer`, `setTransceiver`, `setMinter`, upgrades) are
trusted governance; fee-on-transfer and rebasing tokens are unsupported (USDT and USDC behaviour
stays in scope); the lookup-only hazard itself is documented (new triggers and recovery failures
stay in scope). The agents were told that the Composer and signer reject a successful
lookup-only entry with callbacks ([signer specification §8.3](../../../crates/eez-proof-signer/SPEC.md)).

### Status of earlier findings

| Earlier finding | Status in this revision |
| --- | --- |
| Shared `redeliver` call consumed by another caller (2026-12-29) | Fixed: `redeliver` binds its caller in the transceiver payload. No agent reopened it. |
| USDT fee breaks withdrawals (2026-12-29) | Fixed: the balance check became an executed check, and the transceiver refuses a manager that can queue. |
| Deployer keeps the pauser role (2026-12-29) | Open: finding 1 below. |
| Third-party replay of a signed-operation deposit (2026-12-29) | Documented: spec §7 names signed-operation accounts and requires keepers to redeliver. |
| After a migration, `receiveMessage` accepts a digest executed earlier (2026-12-30, first run) | Fixed: `receiveMessage` requires the digest unexecuted before the manager call and executed after it, with regressions for a manager migration and a transceiver replacement. No agent reopened it. |
| Lookup-only entry with an L2→L1 callback releases without a burn (2026-12-30, first run, rejected) | Not raised again. Blocked by signer §8.3 and `crates/eez-protocol/src/entries/materialize.rs`. |

---

## Findings

[75] **1. The deployer key keeps the pauser role after the governance handover**

`NttDeployment.manager` / `ManagerBase.pause` · Confidence: 75 · `[agents: 2]`

**Description**
`initialize` makes the deployer the pauser, and `transferOwnership` does not move that role, so
the deployer key can stop deposits, withdrawals and `redeliver` after governance owns the route.

`NttManager.__NttManager_init` calls `__PausedOwnable_init(msg.sender, msg.sender)`.
`ManagerBase.transferOwnership` moves the owner and the transceiver owners, not the pauser.
`pause` is `onlyOwnerOrPauser` and `unpause` is `onlyOwner`, so the old key can pause again after
each governance unpause, until governance calls `transferPauserCapability`. A paused L1 manager
rejects `transfer` and `attestationReceived`, and `redeliver` reverts `ManagerPaused`. No script,
test or spec section mentions the pauser; spec §11 item 3 leaves the handover to be scripted.

Deductions: −15, the impact is a halt, and no funds move; −10, the deployer key must be
compromised or misused.

**Fix**

```diff
 // handover, for each manager
 manager.transferOwnership(governance);
+manager.transferPauserCapability(guardian); // governance for now
+require(manager.pauser() == guardian, "pauser not handed over");
```

Name the pauser in spec §5 and §8, and assert it in `NttDeployScripts.t.sol`.

---

Findings List

| # | Confidence | Title |
|---|---|---|
| 1 | [75] | The deployer key keeps the pauser role after the governance handover |

---

## Leads

_Vulnerability trails with concrete code smells where the full exploit path could not be completed in one analysis pass. These are not false positives — they are high-signal leads for manual review. Not scored._

- **A blocklisted recipient makes a stuck withdrawal unrecoverable** — `EEZTransceiver.redeliver` · `[agents: 7]` — Code smells: `redeliver` resends to the recipient fixed in the message; USDC `transfer` reverts for a blocklisted `to`; NTT has no cancel or refund path — After a withdrawal consumes a lookup-only entry on L2, a USDC blocklist of the L1 recipient makes every redelivery revert until Circle lifts it, and the USDC stays in the reserve as surplus. USDT checks only the sender, so it is not affected. Convergence would promote this to a finding; it stays a lead because the recipient ends up where a delivered transfer would have put it (frozen by the issuer), redelivery works again after the blocklist ends, and an L2→L1 lookup-only consumption with the real Composer is unverified.
- **A transceiver replacement leaves stuck messages with no redelivery path** — `EEZTransceiver.redeliver` · `[agents: 5]` — Code smells: `receiveMessage` accepts only the current peer's proxy; the sent-message record is per transceiver — After the far side names a new peer, the old transceiver's `redeliver` reverts `NotFromPeerTransceiver` and the new one reverts `UnknownMessage`. Only a message that a lookup-only entry already stranded is affected, and the owner can recover it by pointing the far peer back temporarily. Convergence would promote this to a finding; it stays a lead because it needs an owner action and has an owner recovery. Spec §8 needs a replacement procedure: redeliver every `MessageSent` whose digest the far manager has not executed, then replace.
- **An L2-initiated deposit replayed after a reverted L2 frame could mint without a lock** — `EEZTransceiver.receiveMessage` · `[agents: 1]` — Code smells: an L2 contract can call the L1 manager's `transfer` through its L1 proxy, and the L1 send reaches the L2 transceiver as a nested callback; Core restores the L2 cursor when a frame reverts, so an identical retry selects the same row ([call-pattern limits §1](../../../eez-core-protocol/docs/CALL_PATTERN_LIMITS.md#1-mutable-call-revert-local-write-identical-retry)) — The claim is that the retry runs the row's mint callback on L2 for real while L1 ran the lock only inside a revert span. This needs the Composer and signer to settle a row consumed twice; Core lists mutable retries after a revert as unsupported, and the nested stale-answer case as an open source-level concern ([caveats](../../../eez-core-protocol/docs/CAVEATS.md#delivery-and-execution-semantics)). The transceiver cannot detect it locally. Raise it with the Core and signer owners as an asset-impact case for that concern.
- **The deploy scripts never compare decimals across layers** — `DeployNttL2.run` / `ConfigureNttL1.run` · `[agents: 4]` — Code smells: `setPeer(..., l1Manager.tokenDecimals(), 0)` never reads the L2 token; `DeployNttL2` checks only `decimals != 0` — A smaller L2 `decimals` rounds each deposit down and leaves the remainder in the reserve with no L2 claim; a larger one truncates withdrawals. Operator error only. The earlier run's chain-ID variant (an `InvalidTargetChain` revert on every deposit) also stays open.
- **The issuer blocklisting the L1 manager freezes the reserve while deposits continue** — `EEZTransceiver.receiveMessage` · `[agents: 1]` — Code smells: USDT `transferFrom` checks only `_from`, `transfer` checks `msg.sender` — Deposits still lock USDT and mint hUSDT, but every withdrawal and redelivery reverts. No attacker controls the trigger; the operations response (pause on an issuer action) belongs in a runbook.

Carried from the earlier runs and not raised in this one:
- **Out of gas after the proxy call leaves a lookup-only entry** (`EEZTransceiver._deliverToPeer`): whoever sets the gas limit can make the proxy call succeed and the transaction revert afterwards. Self-harm for a plain EOA; for a relayed signed deposit it is the signed-operation case of spec §7.
- **Spec §7's missing-proxy row cannot occur with real EEZ** (`EEZTransceiver._deliverToPeer`): `getOrCreateCrossChainProxy` creates the proxy, so `MissingDeliveryReceipt` reproduces only with `MockEez`. The spec row is unchanged.

---

## Deviations from the procedure

- The source and context bundles were built in a session scratch directory and are not kept.
- One pass, memory off.
- The fixed finding of the first 2026-12-30 run was checked with Foundry regressions that fail
  without the fix; the leads of this run were not reproduced.
