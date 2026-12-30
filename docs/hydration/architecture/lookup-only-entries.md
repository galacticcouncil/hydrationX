# Lookup-only entries left by reverted frames

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft, 2026-12-30; not deployed |
| Audience | Bridge contract developers, keeper operators and reviewers |
| Code | `bridge/src/ntt/EEZTransceiver.sol` |
| Verified at | `114b0c76` plus working tree; one-EVM forge tests only |
| Related | [Bridge specification](../bridge/spec.md) §7, [cross-chain execution](cross-chain.md), [Core caveats](../../../eez-core-protocol/docs/CAVEATS.md) |

This document applies to contracts that call an EEZ
cross-chain proxy and treat a successful return as proof that the other side ran. Today that
means the NTT route through `EEZTransceiver` ([specification](../bridge/spec.md)). The items
under [Open items](#open-items) are not done.

## What happens

1. Inside an L1 transaction, a contract calls an EEZ proxy, and the frame that made the call
   later reverts. The Composer composes the call as a *lookup*: a prediction of its result that
   applies nothing on L2 ([static entries §4.2](../../../eez-core-protocol/docs/STATIC_ENTRY.md),
   [Core caveats](../../../eez-core-protocol/docs/CAVEATS.md)).
2. The revert rolls back the frame's state, including the EEZ table cursor. The entry is
   therefore still unconsumed. Core documents this as
   [mutable retries after a revert](../../../eez-core-protocol/docs/CALL_PATTERN_LIMITS.md#1-mutable-call-revert-local-write-identical-retry).
3. A later transaction in the same L1 block makes the identical proxy call: same caller, same
   target and same calldata. It consumes the leftover entry and receives the predicted result.
4. The L2 side never runs. The L2 state root does not change, so the batch still proves.

The second transaction does not need to go through the Composer. It only needs to land after the
Composer's post in the same block.

## Why the contracts cannot detect it

- L1 sees only the proxy's return value, which is the prediction.
- The reverted frame rolls back every record that could mark the first call, such as a nonce or
  NTT's message sequence. The second execution builds byte-identical calldata.
- The EVM offers no value that tells the two executions apart when the same party submits both.
  `tx.origin`, the block number and the timestamp are equal, and the transaction hash is not
  readable.

The NTT route therefore does not try to prevent this. It makes the case recoverable instead.

## Who can trigger it

What matters is who can make a call that is byte-identical to the victim's: the same caller
address and the same calldata.

| Caller of the proxy-reaching call | Who can produce the identical second call | Effect |
| --- | --- | --- |
| A plain EOA calling the NTT manager | Only the EOA, because a top-level transaction cannot run inside another frame | Self-harm only |
| A contract only its operator can call | Only the operator | Self-harm only |
| A router or other contract anyone can call | Anyone | Third party can lock another user's transfer |
| A Safe, ERC-4337 or EIP-7702 account executing signed operations | Anyone who sees the signed operation, which becomes public once submitted | Third party can lock the signer's transfer |

## Effect on the NTT route

- **Deposit (L1 → L2).** The L1 manager locks the tokens and the L1 transceiver emits
  `MessageSent`. Nothing is minted, `isMessageExecuted(digest)` on the L2 manager stays false,
  and the L1 reserve holds a surplus over the L2 supply.
- **Withdrawal (L2 → L1).** The same mechanism burns on L2 and releases nothing on L1, if an
  L2-side lookup-only entry is consumed. Only a mock proxy covers this case.
- **Redelivery.** `redeliver` writes its caller's address into the message's transceiver
  payload, which the receiver ignores and NTT's digest excludes. An attacker who redelivers in a
  reverted frame leaves an entry for the attacker's own call. The keeper's call differs, so it
  either delivers or reverts (`ExecutionNotFound` when no entry matches); it never gets a
  receipt without the far side. Without the binding, the attacker could turn every keeper
  redelivery into a no-op that still emits `MessageRedelivered`.
- **No double payout.** The far manager accepts each message digest once, so neither a
  redelivery nor a replay pays twice.

## What the code guarantees

| Property | Status |
| --- | --- |
| A transfer is never paid out twice | Holds: NTT's per-digest replay protection, and the receiving transceiver refuses a digest executed before the call |
| A stuck transfer can be recovered by a keeper whose call nobody else can reproduce | Holds: `redeliver` binds its caller |
| A redelivery from a smart account or a contract anyone can call cannot be pre-empted | Does not hold: anyone can reproduce that call |
| The first send of a third-party-replayable sender always completes | Not achievable in the contracts; needs open item 2 |

Without open item 2, the attacker in the smart-account case causes a delay, not a loss. The
locked tokens stay recoverable by redelivery.

## What the route relies on

The normative rules are in [specification §7](../bridge/spec.md#7-failure-semantics). In practice:

- **Proof of delivery.** Only the far manager's `isMessageExecuted(digest)` proves a delivery.
  Source-side events, receipts and `MessageRedelivered` do not.
- **Keeper.** A keeper runs on both chains. It:
  - sends from a plain EOA, or from a contract that only its operator can call;
  - watches `MessageSent` on each transceiver;
  - calls `redeliver` for every message whose digest the far manager has not executed, and keeps
    retrying;
  - submits L1 redeliveries through the Composer's L1 front;
  - alerts when a message stays undelivered.
- **Reconciliation.** Monitoring compares each route's L1 reserve with the L2 supply. A surplus
  means an undelivered deposit, or a holder who burned their own tokens.
- **Integrators.** Routers and smart accounts should not deposit inside a frame that can revert
  after the deposit. Wallets that deposit through signed operations should expect that a third
  party can delay the transfer until it is redelivered.

## Open items

1. **Check the production Composer.** The hazard has been shown only on the one-EVM fixture with
   hand-written entries. It is unverified whether the Composer posts such an entry for a
   reverted-frame call and leaves it consumable by a later transaction it did not compose. An
   `eez-node-e2e` process test should settle this.
2. **Fix it in the protocol.** A complete fix makes an entry composed for a reverted frame
   consumable only inside the transaction, or frame, it was composed for. That is a Core or
   Composer change; the Core pin stays unchanged here, so raise it upstream.

## Evidence

- `bridge/test/ntt/NttRouteIntegration.t.sol`:
  `test_deposit_aLookupEntryConsumedByAnIdenticalDepositLocksWithoutMinting`,
  `test_deposit_redeliveryRecoversALookupLockedDeposit` and
  `test_redeliver_anotherCallersRevertedRedeliveryCannotCompleteTheKeepers`. These run on the
  real `EEZ`, `EEZL2` and proxies in one EVM, with entries the test writes itself.
- `bridge/test/ntt/EEZTransceiver.t.sol`: redelivery of a deposit and of a withdrawal that skipped
  the far side, with a mock lookup-only proxy.
- [Security review, 2026-12-30](../../audits/2026-12-30-ntt-eez-transceiver/README.md): status of
  the redelivery and signed-operation findings. The redelivery proof of concept, run outside the
  repository, passes against the code before the caller binding and fails with
  `ExecutionNotFound` after it.
- No Composer, signer or process test and no live run cover this behaviour.
