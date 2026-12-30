# HydrationX overview

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft |
| Audience | Developers who know Ethereum or Polkadot but have not worked with EEZ |
| Verified at | `114b0c7`; source review only, no node build, deployment or test run |
| Related | [Inventory](../hydration.md), [conventions](CONVENTIONS.md) |

This document says what HydrationX is, names its parts and points to where to
read next. It starts with roles and data; the [architecture](architecture/transaction-lifecycle.md)
documents follow concrete transactions and only then introduce crate and
contract names.

**Diagram conventions:** boxes are explicitly identified as processes, internal
components, data or deployed contracts. Arrows carry a named input or output. A
sequence diagram reads from top to bottom; a return arrow does not imply a
cross-chain network call between contracts. Examples use invented addresses,
hashes and amounts.

## Glossary

| Term | Meaning |
| --- | --- |
| Hydration | Galactic Council's Polkadot parachain (EVM chain ID 222222, Wormhole chain 73). Not the L2 |
| HydrationX | The EEZ L2 this repository runs, and the repository itself: Hydration's fork of RollupX |
| RollupX | The EEZ rollup implementation (`eez-rollupX`) that HydrationX forks. General RollupX behaviour is documented beside its code, not here |
| EEZ | The protocol for synchronous calls between an L1 and its rollups |
| EEZ Core | EEZ's contracts, pinned in `eez-core-protocol`: `EEZ` on L1, `EEZL2` on the L2, and the cross-chain proxies |
| L1 | The settlement chain: Ethereum in production; test networks use Sepolia or Chiado |
| L2 | HydrationX |
| Sequencer | Orders L2 transactions and produces L2 blocks |
| Composer | Prepares cross-chain execution and settlement batches, and serves the `eez_*` RPC fronts |
| Proof signer | Independently replays a proposed batch and signs it if valid |
| Follower | Derives the L2 chain from what is published and settled on L1 |
| Cross-chain proxy | A contract on one chain that stands for an address on the other; a call through it runs on the other side |
| Execution entry | A precomputed record of a cross-chain call and its result, posted with a batch and checked by proof |
| Lookup-only entry | An execution entry that predicts a result without applying anything on the other side; see [lookup-only entries](architecture/lookup-only-entries.md) |
| NTT | Wormhole's Native Token Transfers framework; the ERC-20 bridge uses its managers unchanged |
| Wormhole, VAA | The cross-chain messaging network used with Hydration, and its guardian-signed message |
| OpenGov | Hydration's on-chain governance |
| Circuit breaker | The planned limit on how fast reserves can leave the L2; see [circuit breaker](bridge/circuit-breaker.md) |

## Reading paths

### From scratch

After this document, read these in order the first time, then use them as
reference. The [L2 architecture](architecture.md) covers the same ground in
compact form.

1. [One transaction from wallet to settlement](architecture/transaction-lifecycle.md):
   an ordinary L2 transaction through the wallet, Sequencer, witness generation
   and the Composer's settlement batch.
2. [Proving, settlement and data availability](architecture/proving-and-settlement.md):
   witnesses, what the proof signer checks and signs, what happens on
   Ethereum, blobs, the follower and finality states.
3. [Cross-chain execution](architecture/cross-chain.md): cross-chain proxies,
   complete L2 → L1 and L1 → L2 flows, why Core chains commitments, what is
   atomic, and Hydration ↔ Ethereum ↔ HydrationX through Wormhole.
4. [Lookup-only entries](architecture/lookup-only-entries.md): how a reverted
   frame can let a later call skip the far side, and how the bridge recovers.
5. [Inside the repository](architecture/repository.md): crates, processes and
   contracts, where a new feature belongs, and the source map.
6. [Environments and operating the rollup](environments.md): which
   environment to use, the native fork, the full localnet and how to verify a
   running stack.

### By task

| You want to | Read, in order |
| --- | --- |
| Look up how the L2 works | [L2 architecture](architecture.md) |
| Move tokens between Ethereum and the L2 | [Bridge design](bridge/design.md), [bridge specification](bridge/spec.md), [lookup-only entries](architecture/lookup-only-entries.md), [circuit breaker](bridge/circuit-breaker.md) |
| Send messages from Hydration | [Messaging guide](messaging/guide.md), [Hydration EVM side](messaging/hydration-evm.md), [bridge on a test network](operations/bridge-testnet.md) |
| Change or operate governance | [Governance guide](governance/guide.md), [OpenGov](governance/opengov.md), [port record](governance/port.md) |
| Control Ethereum accounts from the L2 | [L1 remote accounts](accounts/l1-execution.md) |
| Run a network | [Environments](environments.md), [genesis](operations/genesis.md), [repository runbooks](../runbooks/README.md) |
| Find a feature's status | The [inventory](../hydration.md) |

## The big picture: every component has a place

### What exactly is HydrationX?

HydrationX is an EVM-based execution chain built on the EEZ architecture. It can maintain its own accounts, contracts, balances and block history while settling through contracts on a selected Ethereum-compatible L1. It is not simply a smart contract on Ethereum, and it does not have to remain a parachain of Polkadot.

The particular implementation examined here uses a Reth-based execution node, a **Sequencer**, a **Composer**, a separate **Proof Signer**, and L1 EEZ contracts. The current documented proof profile uses independently replayed ECDSA attestations, not a production ZK proof.

The first distinction: these components are different kinds of things.

| Name used throughout this book | What is it? | Where does it live? | Actual implementation / ownership |
|---|---|---|---|
| Wallet | Application, user key | User device | MetaMask, dApp, etc. |
| RPC | Network interface | Node or Composer front | Reth RPC, EEZ Composer RPC |
| Mempool | Queue of pending signed ordinary transactions | Node-local, off-chain | Reth transaction pool |
| **Sequencer** | Block builder/ordering role | Inside producer process | `eez-node` + Reth payload building / `eez-node-common` |
| **Execution engine** | Deterministic EVM | Inside producer; reused by signer and follower | `eez-evm` + REVM/Reth |
| **State database** | Persistent account/storage/code/history data | Producer or follower disk | Reth state storage |
| **Witness generator** | Collection of authenticated replay inputs | Producer execution/state-access path | Execution and witness collection in node |
| **Witness** | **Data, not a server** | Collected on producer, sent to signer | `ExecutionWitness` / `BlockWitness` |
| **Composer** | Cross-chain simulation, settlement assembly, posting coordination | Inside producer process | `eez-composer` |
| Prover client | gRPC transport used by Composer | Inside producer process | `eez-prover-client`, `eez-control-rpc` |
| **Proof Signer** | Independently replays and attests to proposed batch | Separate off-chain process(es) | `eez-proof-signer` |
| **L1 poster** | Construct/sign/pay for L1 batch transaction | Composer/posting path | Producer infrastructure, funded key |
| **L1 verifier** | Verifies authorization of the attestation | Ethereum Solidity | `ECDSAProofSystem.sol` + Core authorization |
| **L1 registry** | Settlement contract; entries, commitments and effects | Ethereum Solidity | EEZ Core registry + Rollup manager |
| **Deriver** | Reconciles L2 from actually accepted L1 data | Inside producer | `eez-deriver` |
| **Follower** | Independent L2 node that derives/replays canonical history | Separate optional process | `eez-follower` |
| Blob | Published replay data | Ethereum blob sidecars / DA | Encoded EEZ operations |

### Master architecture: ordinary L2 transaction

This is the visual vocabulary used for the rest of the guide. It makes both process ownership and data flow explicit.

```text
USER DEVICE
  Wallet
    │ signed transaction bytes
    ▼
OFF-CHAIN — PRODUCER PROCESS: eez-node
┌───────────────────────────────────────────────────────────────────┐
│  ┌─────────────────┐                                              │
│  │ RPC endpoint    │ eth_sendRawTransaction                       │
│  └────────┬────────┘                                              │
│           │ validated pending tx                                  │
│           ▼                                                       │
│  ┌─────────────────┐                                              │
│  │ Mempool         │                                              │
│  └────────┬────────┘                                              │
│           │ eligible signed txs                                   │
│           ▼                                                       │
│  ┌─────────────────┐                                              │
│  │ Sequencer       │                                              │
│  │ Select / order  │                                              │
│  └────────┬────────┘                                              │
│           │ ordered txs + block context                           │
│           ▼                                                       │
│  ┌─────────────────┐             ┌───────────────────┐            │
│  │ EVM engine      │◄───────────►│ Full State DB     │            │
│  │ Execute block   │ read/write  │ Accounts / storage│            │
│  └────────┬────────┘             └─────────┬─────────┘            │
│           │                                │ original trie data   │
│           ├─ accessed keys ─────────┐      │                      │
│           │                         ▼      ▼                      │
│           │                  ┌───────────────────────┐            │
│           │                  │ Witness generator     │            │
│           │                  │ Collect trie paths,   │            │
│           │                  │ code, context         │            │
│           │                  └───────────┬───────────┘            │
│           │ block RLP                    │ Witness (DATA)         │
│           │ receipts + roots             │                        │
│           ▼                              ▼                        │
│  ┌──────────────────────────────────────────────────────────┐     │
│  │ Composer                                                 │     │
│  │ Select eligible window, assemble entries, encode blobs   │     │
│  └─────────────────────────┬────────────────────────────────┘     │
└────────────────────────────┼──────────────────────────────────────┘
                             │ ProveStream:
                             │ block RLP + witness
                             │ batch ABI + blobs + L1 context
                             ▼
OFF-CHAIN — SEPARATE PROOF SIGNER PROCESS(ES)
                  ┌────────────────────────┐
                  │ Proof Signer           │
                  │ Authenticate witness   │
                  │ Replay execution       │
                  │ Recompute roots        │
                  │ Validate settlement    │
                  │ Sign digest or reject  │
                  └───────────┬────────────┘
                              │ 32B digest + 65B signature
                              ▼
OFF-CHAIN — BACK IN THE PRODUCER
                  ┌────────────────────────┐
                  │ Composer / L1 poster   │
                  │ Collect proofs, sign   │
                  │ funded L1 transaction  │
                  └───────────┬────────────┘
                              │ postAndVerifyBatch + blob sidecars
══════════════════════════════╪═════════════════════════════════════
ETHEREUM L1                   ▼
                  ┌─────────────────────────┐
                  │ EEZ Registry + Manager  │
                  │ Check context, entries  │
                  │ and accepted commitment │
                  └──────┬──────────▲───────┘
                         │ digest   │ authorization
                         ▼          │
                  ┌─────────────────────────┐
                  │ ECDSAProofSystem        │
                  │ Verify signature(s)     │
                  └─────────────────────────┘

        Registry consumes eligible entries, updates commitment
                              │
                              ▼
               Canonical L1 history + DA blobs
                              │
                  ┌───────────┴────────────┐
                  ▼                        ▼
             Producer Deriver        Independent Follower
             reconcile L2 head       replay + own state DB
```

Important: the arrows through the Composer are the **logical data dependencies**, not a claim that the witness generator performs its own network RPC. The Composer sends the witness as part of the proof request. The signer sends the attestation back to the Composer, **not directly to Ethereum**.

### What runs on a server?

```text
SERVER A: Producer                SERVER B: Proof Signer
┌─────────────────────────────┐   ┌───────────────────────────┐
│ eez-node (one process)      │   │ eez-proof-signer (process)│
│                             │   │                           │
│ RPC / Reth Mempool          │   │ gRPC server               │
│ Sequencer / block building  │   │ Witness authentication    │
│ EVM / State DB / Witness    │   │ Stateless EVM replay      │
│ Composer / Prover client    ├──►│ Validate ABI / blob data  │
│ L1 poster / Deriver         │◄──┤ ECDSA signing key         │
└─────────────────────────────┘   └───────────────────────────┘
             │
             │ L1 settlement and read access
             ▼
┌──────────────────────────────────────────────────────────────┐
│ Ethereum L1 network                                          │
│ L1 execution client, consensus, validators and EEZ contracts │
└─────────────────────────┬────────────────────────────────────┘
                          │ canonical L1 records / blobs
                          ▼
                  SERVER C: Follower (optional)
                  ┌─────────────────────────┐
                  │ eez-follower            │
                  │ replay + own state DB   │
                  │ independent L2 RPC      │
                  └─────────────────────────┘
```

These servers illustrate logical isolation. The test stack runs multiple services; it need not literally have three physical hosts. Multiple signers can be run on independent hosts. A signer container on the same host and under the same administrator is not automatically an independent trust domain.

**What is shared?** Ethereum consensus and the L1 EEZ infrastructure can support multiple rollups. HydrationX still needs an execution producer for its own state and an attestation backend authorized for its own configured profile. Hosting or hardware can be shared as an operational decision, but it does not imply a globally shared Sequencer, Composer, or signer set.

---

## What EEZ changes compared with L1, L2 and Substrate

### Traditional Ethereum L1

Imagine a DeFi vault that swaps 10 tokens in a DEX and checks the amount received.

```text
Ethereum L1
────────────────────────────────────────────────────
User tx
    │
    ▼
L1 Vault ── swap(10) ──► L1 DEX
    ▲                       │
    └── amountOut = 8 ──────┘
    │
    ▼
Vault credits 8 units to user
```

All contracts execute in the same EVM context. If the vault does not accept the result and reverts, the uncaught call tree reverts. L1 validators enforce the L1 state transition according to Ethereum's rules.

### Ordinary L2

A conventional rollup has its own execution state. Instead of asking every L1 validator to process every L2 EVM instruction, it executes elsewhere and posts data and verification evidence or commitments to L1.

```text
 Rollup A                           Ethereum L1
┌───────────────┐                 ┌───────────────────┐
│ State A       │  commitments    │ Rollup contract   │
│ Sequencer A   ├────────────────►│ proof / disputes  │
│ Applications  │  batch data     │ accepted history  │
└───────────────┘                 └───────────────────┘
```

**Settlement** means the L1 protocol accepts the rollup's claimed history or effects under its on-chain rules. Ethereum consensus then determines whether the containing L1 block is canonical/finalized. This is different from the Sequencer saying "I executed your transaction".

There are three distinct questions:

- **Execution:** Did the application execute and what state resulted?
- **Verification:** What establishes the validity of that result?
- **Data availability:** Can another party obtain the data needed to reconstruct the accepted state?

A root alone answers none of these questions fully. It commits to data; it does not reveal the data.

### The problem with ordinary cross-domain messaging

```text
Rollup A                Message layer              Ethereum
    │                        │                         │
    │ Tx A: lock 10          │                         │
    │ [state committed]      │                         │
    ├── message: release 10 ─►                         │
    │                        ├── later relay ─────────►│
    │                        │                         │ execute
    │                        │◄── success or failure ──┤
    │◄── acknowledgement ────┤                         │
    │                        │                         │
```

The two domains normally cannot share the same synchronous EVM call stack. If the Ethereum operation fails later, the prior canonical Rollup A state is not automatically undone.

### EEZ: coordinated cross-chain calls

```text
HydrationX                      EEZ Composer                                Ethereum
┌────────────┐                 ┌────────────────────────────┐               ┌──────────┐
│ L2 Vault   │─ swap(10) ─────►│ Simulate                   │──────────────►│ L1 DEX   │
│            │                 │ exact context              │◄─ returns 8 ──│          │
│            │◄─ expected 8 ───┤                            │               └──────────┘
│ credit 8   │                 │ Build matching settlement  │
└────────────┘                 │ + request proof attestation│
                               └──────────────┬─────────────┘
                                              │ ordered L1 posting
                                              ▼
                                     Actual L1 execution
                                     Check eligible effects
                                     Canonical L2 derivation
```

This is the mental model, not an actual direct RPC from L2 bytecode into Ethereum. EEZ uses a **local cross-chain proxy** to represent a remote contract, plus native simulation and coordinated settlement. The L2 application can consume a *prepared* return value during execution; actual L1 execution and eligible entry consumption determine which effects become canonical.

The currently documented HydrationX signer is scoped to one L2 and its L1. Do not equate the broader EEZ vision with already-supported arbitrary L2-to-L2 calls.

### Compare familiar concepts

| Concept | Ethereum L1 | Conventional rollup | HydrationX / EEZ current profile |
|---|---|---|---|
| State execution | L1 EVM | L2 EVM | Reth/REVM L2 |
| Ordering | L1 block builder/proposer | L2 sequencer | Sequencer |
| Settlement | L1 consensus | L1 rollup contract | EEZ registry/manager on L1 |
| Validity | L1 validators enforce execution | Proof/dispute mechanism | Independent replay + authorized ECDSA attesters + Core rules |
| Cross-chain interaction | Local on Ethereum | Typically asynchronous messages | Coordinated L1↔L2 return values and effects |
| Data | L1 state/history | L2 state + DA | L2 state + L1-published replay blobs |

#### What about Polkadot?

```text
POLKADOT                                HYDRATIONX / EEZ

Parachain collator                      L2 Sequencer
  │ builds candidate                      │ produces L2 block
  ▼                                       ▼
Relay-chain validators                  Proof Signer(s)
  │ validate parachain candidate          │ replay evidence + attest
  ▼                                       ▼
Relay chain availability / inclusion    Ethereum EEZ registry
  │ shared consensus                      │ checks proof + effects
  ▼                                       ▼
Relay-chain finality                    Ethereum L1 consensus / finality
```

The left and right are conceptual analogies, not identical security models.

| Substrate / Polkadot | Equivalent role or distinction |
|---|---|
| Collator | Sequencer is similar in its block-authoring role. Composer has additional EEZ coordination duties. |
| Relay-chain validators | Ethereum validators validate Ethereum. HydrationX's separate attesters validate L2 replay in this profile. |
| Wasm runtime / pallets | Ordinary EVM app logic generally goes into Solidity; consensus-wide behavior can be implemented in Rust. |
| XCM | Cross-consensus message instructions. XCM alone is not a shared synchronous transaction across independently committing chains. |
| Runtime upgrade | Upgradable smart contracts and coordinated node-rule/binary activation are separate mechanisms. |

#### Why migrate Hydration features gradually?

A reasonable direction is to keep existing Substrate custody and critical services until the new feature is ready, implement new DEX/lending/vault logic on HydrationX, interact with Ethereum assets via native EEZ calls and use existing Wormhole messaging for asynchronous interoperability with old Hydration. That avoids rewriting the full application stack at once. Custody and mint/burn accounting must be explicitly designed for every migration.

---
