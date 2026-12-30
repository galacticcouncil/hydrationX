# Cross-chain execution

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft |
| Audience | Developers who know Ethereum or Polkadot but have not worked with EEZ |
| Code | `eez-core-protocol/src/`, `bridge/src/` |
| Verified at | `114b0c7`; source review only, no node build, deployment or test run |
| Related | [L2 architecture](../architecture.md), [lookup-only entries](lookup-only-entries.md), [messaging guide](../messaging/guide.md), [reading order](../overview.md#from-scratch) |

## EEZ cross-chain execution: L2 ↔ L1

Local transactions do not need a remote result. Now we show why the **Composer** is particularly important for EEZ rather than merely being a batch poster.

### Local cross-chain proxies: who calls whom?

Suppose a new HydrationX application is a vault, and it needs to swap assets in an existing Ethereum liquidity pool. We use `Vault.rebalance(10)` as a hypothetical application.

```text
HYDRATIONX L2                                 ETHEREUM L1
┌─────────────────────┐                       ┌─────────────────────┐
│ L2 Vault            │                       │ L1 Pool             │
│ real app            │                       │ real app            │
└──────────┬──────────┘                       └──────────▲──────────┘
           │ local CALL swap(10)                         │ actual L1 CALL
           ▼                                             │
┌─────────────────────┐                       ┌─────────────────────┐
│ L2 CrossChainProxy  │                       │ L1 CrossChainProxy  │
│ represents L1 Pool  │     EEZ protocol      │ represents L2 Vault │
│ on HydrationX       │◄─────────────────────►│ on Ethereum         │
└─────────────────────┘                       └─────────────────────┘
```

A proxy represents a remote chain/address identity locally. Its address is derived from the protocol's deployment/rollup identity and remote address. The relevant caller on the target chain is the local proxy for the source contract, not its raw foreign address.

Do not draw the middle arrow as a direct, live RPC between the two EVMs. Native Composer simulation, execution tables, proof replay and registry consumption are how this logical connection is achieved.

### Complete L2 → L1 flow with every component visible

#### Phase A — simulate the call tree off-chain

The hypothetical L2 vault wants the result of `Pool.swap(10)` before committing a user credit. The pool would return 8 under the selected L1 state and block context.

```text
User         Composer        Sequencer/EVM         L2 Vault         L2 proxy
  │              │                │                  │                │
  ├─ signed ────►│                │                  │                │
  │ rebalance(10)│                │                  │                │
  │              │ prepare held cross-chain tx       │                │
  │              ├───────────────►│                  │                │
  │              │                ├─ execute ───────►│                │
  │              │                │                  ├─ swap(10) ────►│
  │              │                │                  │                │
  │              │◄───────────────┴──────────────────┴────────────────┤
  │              │ observe cross-chain call: source, target, input    │
  │              │ via configured execution integration               │
  │              │                                                    │
  │              │ simulate L1 Pool with L1 context                   │
  │              │ expected result = 8                                │
  │              ├───────────────►│ supply prepared return value      │
  │              │                │                  │◄───────────────┤
  │              │                │                  │ returns 8      │
  │              │                │                  │ credit 8       │
  │              │                │◄─────────────────┤ candidate only │
  │              │◄───────────────┤ block/effects + witness access    │
```

The arrows describe simulated invocation and information dependencies, not the literal Rust call stack. Unlike an ordinary transaction in Reth's pool, a cross-chain transaction is admitted through the Composer's cross-chain front and held for the appropriate composition/settlement context.

At this point the actual Ethereum pool has not necessarily changed. The simulated L2 credit is a candidate, not a finalized destination effect.

#### Phase B — prepare, execute the L2 candidate and prove

```text
        Composer                                L1 target context
           │                                         │
           │ expected remote call / result (8)       │ parent/time
           ├──────────────────────┬──────────────────┘
           ▼                      │
┌───────────────────────────┐     │
│ Build L2 execution table  │     │
│ Native 0x45 system tx     │     │
│ loadExecutionTable(...)   │     │
│ + original signed user tx │     │
└────────────┬──────────────┘     │
             ▼                    │
      Sequencer / EVM             │
      execute complete group      │
             │                    │
             ├───────────► Witness builder ─────────┐
             │                                      │
             ▼                                      │
      Candidate block / effects                     │
      independently checkable group boundary        │
             │                                      │
             └───────────────────┬──────────────────┘
                                 ▼
                            Composer
                            Build outbound entry,
                            root updates, ABI and blobs
                                 │
                                 │ ProveStream:
                                 │ block RLP + witness
                                 │ entries/blobs/context
                                 ▼
                             Proof Signer
                             replay native system tx
                             replay user tx
                             derive group checkpoint
                             verify settlement inputs
                                 │
                                 │ verified digest + signature
                                 ▼
                            Composer / L1 poster
```

Relevant native transaction format identifiers:

- `0x45`: EEZ native/system execution operations, including execution-table loading or inbound delivery as applicable.
- `loadExecutionTable` selector: `0xbf2eebd3`.
- `executeIncomingCrossChainCall` selector: `0xc3fb5f3d`.
- Reserved system caller: `0xfffffffffffffffffffffffffffffffffffffffe`.
- `0x46`: L1 history system transaction.

A conceptual outbound entry binds source/target, call data, return/effects observations and a root-update commitment. The actual encoding is defined by the Core ABI and mirrored protocol types. The signer derives group boundaries/checkpoints itself; it must not just accept the Composer's arbitrary prefix indices.

#### Phase C — actually execute the L1 call and consume the entry

```text
  OFF-CHAIN                         ACTUAL ETHEREUM L1 CONTRACTS

Composer/poster    EEZ Registry      Proof verifier     L1 Vault proxy    L1 Pool
      │                  │                  │                 │              │
      ├─ postAndVerify ─►│                  │                 │              │
      │  Batch + blobs   │                  │                 │              │
      │                  ├─ digest/proof ──►│                 │              │
      │                  │◄─ authorized ────┤                 │              │
      │                  │ check currentRoot│                 │              │
      │                  │ dispatch eligible outbound effect  │              │
      │                  ├───────────────────────────────────►│              │
      │                  │                  │                 ├─ swap(10) ──►│
      │                  │                  │                 │◄─ returns 8 ─┤
      │                  │◄───────────────────────────────────┤              │
      │                  │ actual observation / return                       │
      │                  │ verify observation + consume eligible entry       │
      │◄─ L1 receipt ────┤                                                   │
      │                                                                      │
      ▼
Producer Deriver / Follower reads canonical L1 record and DA blobs;
reconciles the actual accepted L2 prefix / credit.
```

The actual call happens from the L1 proxy representing the L2 vault. Ethereum executes its own target contract, not all L2 instructions. If actual result/effect or context is incompatible with the authorized expectation, the claimed effect cannot simply be accepted as if it matched. The derivation path follows what actually settled.

### Complete L1 → L2 flow

Now an Ethereum source contract wants to call `L2Vault.updatePosition(3)`. The source transaction is signed on L1 and enters the L1 Composer front. It is not a native L2 user-signed transaction.

#### Phase A — prepare both sides, before Ethereum inclusion

```text
L1 user      Composer        L1 source    L1 target proxy    L2 EVM / Vault
  │             │                │                │                 │
  ├─ signed ───►│                │                │                 │
  │ L1 tx       │ simulate       │                │                 │
  │             ├───────────────►│                │                 │
  │             │                ├─ update(3) ───►│                 │
  │             │◄────────────────────────────────┤ remote request  │
  │             │                                 │                 │
  │             ├──────── coordinated simulation ──────────────────►│
  │             │                                 │  newPosition=11 │
  │             │◄──────── expected return 11 ──────────────────────┤
  │             │ supply result during source simulation            │
  │             ├───────────────►│                │                 │
  │             │                │ original source call can finish  │
```

The target proxy on L1 represents the L2 vault. In the corresponding L2 incoming call, the L2 vault sees the proxy representing the authenticated Ethereum source identity.

#### Phase B — execute candidate L2 inbound operation and request proof

```text
           Composer
              │ simulated inbound effect + return
              ▼
   Native L2 system operation (0x45)
   EEZL2.executeIncomingCrossChainCall(...)
              │
              ▼
       Sequencer / EVM ──► L2 proxy identity ──► L2 Vault
              │                                  updatePosition(3)
              │       candidate result 11 ◄─────────────┘
              │
              ├──────────► Witness builder
              │                    │
              ▼                    ▼
      Candidate block         ExecutionWitness
              └─────────┬──────────┘
                        ▼
                   Composer
                   inbound entry, ABI, blobs, context
                        │
                        ▼
                   Proof Signer
                   replay L2 native operation + effect
                        │ digest/signature
                        ▼
                   Composer / poster
```

Important limitation: the current signer does not receive and independently execute the original signed L1 source transaction as an L1 transaction. It validates the L2 execution evidence and settlement representation. Ethereum itself executes the original L1 source transaction, and Core enforces matching consumption/observations.

#### Phase C — actual Ethereum acceptance and source execution

```text
Builder/poster    L1 Registry       L1 Source       L1 target proxy    L2 Deriver
      │                │                 │                  │               │
      ├─ post batch ──►│                 │                  │               │
      │                │ authorize entries via manager/verifier             │
      │                │                 │                  │               │
      ├─ original signed L1 tx ─────────►│                  │               │
      │                │                 ├─ update(3) ─────►│               │
      │                │◄───────────────────────────────────┤ resolve entry │
      │                ├───────────────────────────────────►│ expected 11   │
      │                │                 │◄─────────────────┤ return 11     │
      │                │                 │ success/revert   │               │
      │                │ actual eligible consumption / L1 canonical record  │
      │                ├───────────────────────────────────────────────────►│
      │                │                 │                  │ derive matching
      │                │                 │                  │ L2 native effect
```

The ordered L1 bundle contains the settlement post followed by relevant L1 source transaction(s). The actual remote L2 effect is prepared and independently replayed before the L1 post, and reconciled/derived from canonical consumption afterwards. There is no synchronous internet RPC from an Ethereum smart contract to a Reth server.

### Why does Core need a chain of commitments instead of one root?

A Sync block may contain ordinary transactions, an outbound group and inbound effects. Imagine:

```text
L2 block candidate:
┌──────────────┬──────────────────────┬──────────────────────┐
│ Ordinary txs │ load table + user tx │ native inbound effect│
│ prefix       │ (outbound group)     │                      │
└───────┬──────┴───────────┬──────────┴───────────┬──────────┘
        │                  │                     │
        ▼                  ▼                     ▼
        Hpre               H1                    H2

EEZ mutable entry chain:
 accepted H100
      │
      ├─ Anchor ────── H100 → Hpre
      ├─ Outbound E1 ─ Hpre → H1
      └─ Inbound E2 ── H1   → H2
```

The signer derives each canonical-prefix header commitment from replay. The actual accepted root advances through eligible entries, rather than automatically believing that every candidate effect occurred. The current supported mutable structure is anchor, outbound entries, and inbound effect/lookup entries; static entries are ordered separately.

| Entry | Meaning |
|---|---|
| Anchor | Ordinary history before cross-chain effects |
| Outbound | L2-origin user group and corresponding L1 effects |
| Inbound effect | Committed L1-origin effect on L2 |
| Inbound lookup/static | Expected observation/return without necessarily committing a destination state change |

### Is everything atomic?

**It is coordinated, not magic global rollback.** Decide which unit you are talking about: EVM call frame, source transaction, execution group, settlement batch or an external asynchronous message.

| Situation | Consequence |
|---|---|
| Matching remote result and un-reverted source operation | Eligible effects can be consumed and derived. |
| Uncaught EVM call revert | Affected call tree reverts. |
| Caller catches an error | Other valid local work may persist; don't assume entire batch rollback. |
| L1 source frame subsequently reverts | A lookup-only observation may still be useful, without committing the L2 effect. |
| Target L1 context changes before inclusion | Recompose/recover/retry against valid context. |
| Ordinary settlement delayed | Local unsafe L2 history may advance while accepted history stalls. |

In the documented profile actual-parent mode binds target L1 parent/time. Historical anchor mode permits bounded ordinary catch-up and excludes live cross-chain actions. An example 12s L1 interval / 2s L2 interval can contain ordinary Live blocks and a Sync boundary; scheduling is configurable and Sync does not guarantee a post.

---

## Hydration Substrate ↔ Ethereum ↔ HydrationX

### Two completely different interoperability mechanisms

This is critical to the migration plan. Existing Hydration is a separate Polkadot/Substrate chain. It is not an EEZ rollup of Ethereum.

```text
  EXISTING HYDRATION        WORMHOLE                    ETHEREUM L1
┌──────────────────────┐   ┌────────────────────┐     ┌──────────────────┐
│ Existing app / pallet│──►│ Source publication │     │ Wormhole Core    │
│ or EVM source app    │   │ Guardians attest   │     │ L1Inbox          │
│ Own finalized state  │   │ VAA + relayer      ├────►│ Verify / forward │
└──────────────────────┘   └────────────────────┘     └────────┬─────────┘
                                                               │ EEZ cross-chain proxy
                                                               ▼
                                                        HYDRATIONX L2
                                                      ┌──────────────────┐
                                                      │ EEZL2 + receiver │
                                                      │ New Solidity app │
                                                      │ Own L2 state     │
                                                      └──────────────────┘
```

- **Wormhole:** asynchronous authenticated message transport across Hydration and Ethereum.
- **EEZ:** coordinated L1↔L2 execution between Ethereum and HydrationX.
- **Application:** decides what the authenticated payload means, including asset authority, mint/burn, collateral or governance.

Wormhole does not automatically move arbitrary collateral. It authenticates an emitter's message. The receiving application must enforce business-level authority and accounting.

The actual repo directory is `bridge/`; this guide calls the feature **Messaging**. Do not silently rename the source directory in documentation.

### Hydration → Ethereum: source publication and VAA

Example (proposed app): credit Alice 10 collateral units on HydrationX. On old Hydration, the application locks/burns/reserves according to its own accounting before releasing the authorized operation.

A simplified message payload (not literal ABI bytes):

```text
HydrationMessage.encode(
    l2ChainId = 424242,
    l2Target  = L2CollateralReceiver,
    data      = encode(operationId, "credit", Alice, 10)
)
```

The envelope includes a Hydration tag, destination EIP-155 chain ID, target address and application data. The signed Wormhole VAA identifies emitter chain, emitter address, sequence and payload.

```text
Hydration app    Wormhole Core        Guardians          Relayer         L1Inbox
     │              (Hydration)           │                 │              │
     │                  │                 │                 │              │
     ├─ publishMessage ►│                 │                 │              │
     │  nonce,payload,  │                 │                 │              │
     │  consistency     ├─ source event ─►│                 │              │
     │                  │                 │ wait for source │              │
     │                  │                 │ configured finality            │
     │                  │                 ├─ signed VAA ───►│              │
     │                  │                 │                 ├─relayMessage►│
     │                  │                 │                 │  (VAA)       │
     │                  │                 │                 │ via Composer │
```

The relayer submits the L1Inbox transaction through the L1 Composer front so its remote L2 call can be composed. Automatic relaying is listed as next work in the inspected project. The transport tests do not establish that an automatic production relayer is deployed.

### Where does the L2 receiver live? How is it picked?

`L1Inbox.sol` is deployed on **Ethereum L1**. The target `HydrationMessageReceiver` implementation is deployed on **HydrationX L2**. The receiver is selected by the destination target address encoded inside the authenticated message; the Inbox does not dynamically choose an arbitrary app.

```text
ACTUAL L1 CONTRACTS
┌───────────────────────┐
│ L1Inbox               │
│ relayMessage(VAA)     │
└───────┬───────────────┘
        │ parseAndVerifyVM(VAA)
        ▼
┌───────────────────────┐
│ Ethereum Wormhole Core│
│ Verify guardian sigs  │
└───────┬───────────────┘
        │ validated emitter, chain, sequence, payload
        ▼
┌───────────────────────┐
│ L1Inbox               │
│ validate domain/tag   │
│ decode l2Target       │
└───────┬───────────────┘
        │ onHydrationMessage(messageId, sender, data)
        ▼
┌───────────────────────┐
│ L1 proxy of L2 target │
└───────┬───────────────┘
        │ EEZ coordinated preparation / actual registry consumption
════════╪════════════════════════════════════════════════════════════
        ▼                                              HYDRATIONX L2
┌───────────────────────┐
│ EEZL2                 │
│ deliver inbound effect│
└───────┬───────────────┘
        │ msg.sender = L2 proxy representing L1Inbox
        ▼
┌───────────────────────┐
│ L2 Hydration receiver │
│ Verify Inbox identity │
│ Reject replay ID      │
│ Validate app emitter  │
│ Execute app handler   │
└───────┬───────────────┘
        │ DeliveryReceipt.DELIVERED
        ▼
   canonical destination record after eligible consumption
```

The base receiver provides transport authentication and replay handling. The concrete app handler must authorize the actual source emitter and exact action. Being from the Hydration chain is not sufficient authorization to mint collateral.

The Inbox proxy must already exist for the documented simulation path. A call to an absent/uninitialized proxy can return empty bytes; a raw successful call is not a valid delivery receipt. `DeliveryReceipt.callAndCheck` checks the expected marker.

### HydrationX → Ethereum → Hydration

The reverse direction does not need L1Inbox to publish a message. The L2 app uses a local EEZ proxy of the Ethereum Wormhole Core.

```text
HydrationX app     L2 Wormhole proxy     L1 app proxy       Wormhole Core (L1)
      │                    │                  │                    │
      ├─ publishMessage ──►│                  │                    │
      │ nonce,payload,     │                  │                    │
      │ consistency        │                  │                    │
      │                    │ EEZ prepare, sign, settle             │
      │                    ├─────────────────►│                    │
      │                    │                  ├─ publishMessage ──►│
      │                    │                  │◄─ sequence N ──────┤
      │◄─ prepared result ─┤                  │                    │
      │  then verify actual canonical L1 publication               │
                                                                   ▼
                                                      Guardians / relayer
                                                                   │
                                                                   │ signed VAA
                                                                   ▼
                                                   Hydration source-chain
                                                   receiver (proposed)
                                                   authenticate, dedupe,
                                                   apply business action
```

The Wormhole emitter on Ethereum is the **L1 EEZ proxy of the L2 application**, not its original raw L2 address. A Hydration-side receiver must validate the expected Ethereum Wormhole emitter domain and proxy. Wormhole chain IDs are not EIP-155 chain IDs; Ethereum's Wormhole chain ID is 2. Publishing from L2 to Ethereum is demonstrated by the inspected repo; the reverse Hydration receiver is not implemented there.

### Full contract + native process sequence: collateral operation X

This brings all the diagrams together. The detailed settlement sequences earlier in this document expand the producer (Composer/Sequencer/EVM/Witness/Deriver) and EEZ registry columns. The source custody move and acknowledgment are **proposed app behavior**, not a shipped collateral migration protocol.

```text
   Hydration      Wormhole       Composer       L1Inbox +    Proof Signer   EEZ registry    L2 receiver
  source app      guardians      producer     target proxy     separate          L1             app
                  + relayer
       │              │              │              │              │              │              │
Publish operation X; source commits  │              │              │              │              │
       ├──────────────►              │              │              │              │              │
       │              │              │              │              │              │              │
       │      Signed VAA → L1 Composer front        │              │              │              │
       │              ├──────────────►              │              │              │              │
       │              │              │              │              │              │              │
       │          Simulate relayMessage(VAA); verify via Wormhole Core            │              │
       │              │              ├──────────────►              │              │              │
       │              │              │              │              │              │              │
       │              │ Target address + onHydrationMessage call   │              │              │
       │              │              ◄──────────────┤              │              │              │
       │              │              │              │              │              │              │
       │              │              │              Simulate L2 receiver credit(10)              │
       │              │              ├───────────────────────────────────────────────────────────►
       │              │              │              │              │              │              │
       │              │              │              │     Expected DELIVERED      │              │
       │              │              ◄───────────────────────────────────────────────────────────┤
       │              │              │              │              │              │              │
       │              │              │ Producer: Sequencer/EVM + Witness build inbound candidate          │
       │              │              │              │              │              │              │
       │              │      ProveStream: block RLP + witness + ABI + blobs       │              │
       │              │              ├─────────────────────────────►              │              │
       │              │              │              │              │              │              │
       │              │              │   Authorized signature(s)   │              │              │
       │              │              ◄─────────────────────────────┤              │              │
       │              │              │              │              │              │              │
       │              │              Post batch then execute original L1 source tx│              │
       │              │              ├────────────────────────────────────────────►              │
       │              │              │              │              │              │              │
       │              │              │     Actual Inbox calls L2 target proxy; resolve entry     │
       │              │              │              ├─────────────────────────────►              │
       │              │              │              │              │              │              │
       │              │              │       Canonical consumption + blobs        │              │
       │              │              ◄────────────────────────────────────────────┤              │
       │              │              │              │              │              │              │
       │              │              │        Deriver: canonical credit(10), delivered(X)        │
       │              │              ├───────────────────────────────────────────────────────────►
       │              │              │              │              │              │              │
       │              │              │    Proposed: acknowledgment through L2 Wormhole proxy     │
       │              │              ◄───────────────────────────────────────────────────────────┤
       │              │              │              │              │              │              │
       │              │             Compose and prove outbound L2→L1              │              │
       │              │              ├─────────────────────────────►              │              │
       │              │              │              │              │              │              │
       │              │              │   Authorized signature(s)   │              │              │
       │              │              ◄─────────────────────────────┤              │              │
       │              │              │              │              │              │              │
       │              │            Post outbound effect: L1 Wormhole publishMessage              │
       │              │              ├────────────────────────────────────────────►              │
       │              │              │              │              │              │              │
       │              │        L1 publication → signed acknowledgement VAA        │              │
       │              ◄───────────────────────────────────────────────────────────┤              │
       │              │              │              │              │              │              │
Proposed: verify emitter proxy; confirm X once      │              │              │              │
       ◄──────────────┤              │              │              │              │              │
       │              │              │              │              │              │              │
```

Guardians' observation, relayer delivery and source/destination settlement are separate steps. The first VAA relay is submitted to the Composer before the actual Ethereum Inbox executes; the top part refers to simulated Inbox verification and routing, not already-finalized L1 state.

**There are two atomicity boundaries.** The L1↔L2 segment has EEZ coordination. The Wormhole legs are asynchronous, so no Ethereum/L2 revert can undo the earlier Substrate publication/custody change.

#### Check the actual state, not just prediction

| Stage | L2 credit for X | delivered(X) |
|---|---:|---|
| Source publication | 0 | false |
| Composer simulation | Candidate 10 | candidate true |
| L1 post without consumed inbound effect | 0 canonical | false |
| Canonical inbound effect | 10 | true |
| Duplicate VAA | No additional credit | true |

Illustrative verification commands:

```bash
cast rpc --rpc-url "$L1_FRONT" eez_getCrossChainTransaction TX_HASH
cast call --rpc-url "$L2_FRONT" --block finalized \
  "$RECEIVER" "delivered(bytes32)(bool)" "$MESSAGE_ID"
```

The Inbox does not own the canonical destination delivered flag. If the destination failed, the business protocol must safely retry or implement explicit compensation; keep custody rules safe until confirmed. Never count the same operation twice on source and destination.

---
