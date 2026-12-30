# Inside the repository

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft |
| Audience | Developers who know Ethereum or Polkadot but have not worked with EEZ |
| Verified at | `114b0c7`; source review only, no node build, deployment or test run |
| Related | [L2 architecture](../architecture.md), [inventory](../../hydration.md), [reading order](../overview.md#from-scratch) |

## Inside the repository: Rust and Solidity

### Crate vs contract vs process

This is the mapping that the earlier sequence diagram lacked.

```text
                   SOURCE CODE
           ┌──────────────┴───────────────┐
           ▼                              ▼
  Rust: crates/                 Solidity: contracts/ + bridge/
  ┌─────────────────────┐      ┌──────────────────────────┐
  │ Rust libraries      │      │ Smart contract sources   │
  │ Binary entrypoints  │      │ Foundry tests / scripts  │
  └──────────┬──────────┘      └───────────┬──────────────┘
             │ cargo build                 │ forge build
             ▼                             ▼
  ┌─────────────────────┐      ┌──────────────────────────┐
  │ Executable binary   │      │ ABI + EVM bytecode       │
  │ eez-node            │      │ deploy to L1/L2          │
  │ eez-proof-signer    │      └───────────┬──────────────┘
  │ eez-follower        │                  │
  └──────────┬──────────┘                  ▼
             │ start as server  ┌────────────────────────┐
             ▼                 │ Contract address        │
  ┌─────────────────────┐      │ EVM storage + code      │
  │ Running node process│─────►│ Executed by the engine  │
  │ Reth / REVM         │ CALL └─────────────────────────┘
  └─────────────────────┘
```

Not every crate is a server. Cargo links library dependencies into specific binaries. Solidity code is generally deployed as EVM bytecode, rather than linked into the node. Rust native engine code interprets that bytecode. The protocol's system contracts, predeploys and native precompiles are special cases of integration, not ordinary dApp code.

- `crates/`: native node implementation, protocol encodings, proof transport/validation, follower, configuration and Hydration consensus hooks.
- `contracts/`: Solidity system infrastructure, proof verifier, governance, adapters and probes.
- `bridge/`: separate Foundry Messaging project; Wormhole envelope, Inbox, receiver, receipt, governance messaging adapters and tests.
- EEZ Core submodule: pinned upstream protocol implementation.
- `deploy/`, `scripts/`: deployment templates, native devnet, Swarm runbooks, provisioning and checks.

### Actual role-to-crate sequence (don't lose the conceptual roles)

```text
                           PRODUCER: eez-node
┌──────────────────────────────────────────────────────────────────────┐
│ Reth RPC                                                             │
│   │ raw signed tx                                                    │
│   ▼                                                                  │
│ Reth Mempool                                                         │
│   │ eligible txs                                                     │
│   ▼                                                                  │
│ Sequencer / block payload                                            │
│ eez-node + eez-node-common                                           │
│   │ ordered txs + context                                            │
│   ▼                                                                  │
│ Execution engine: eez-evm (REVM) ◄──────────────────── Reth State DB │
│   │ read/write, cross-chain call observations          │             │
│   │                    eez-evm-inspector               │             │
│   │                                                    ▼             │
│   │ executed block + receipts                  Witness collection    │
│   │                                            trie/codes/headers    │
│   └──────────────────────────────┬─────────────────────┘             │
│                                  ▼                                   │
│ Composer: eez-composer                                               │
│   │ use L1 view: eez-l1                                              │
│   │ build entries and encode replay data: eez-protocol,              │
│   │                         eez-blob-codec, eez-payload-codec        │
│   ▼                                                                  │
│ Prover client: eez-prover-client + eez-control-rpc                   │
└───────────────────────────┬──────────────────────────────────────────┘
                            │ gRPC ProveStream
                            │ RLP + witness + ABI + blobs + context
                            ▼
 ┌─────────────────────────────────────────────────────┐
 │ PROOF SIGNER: eez-proof-signer (separate binary)    │
 │                                                     │
 │ eez-control-rpc frames → stateless replay           │
 │                          eez-evm / Reth rules       │
 │                       → eez-protocol checks         │
 │                       → ECDSA attestation           │
 └───────────────────────────┬─────────────────────────┘
                             │ signature/digest
                             ▼
                 Producer: Composer / poster
                             │ L1 posting / blobs
                             ▼
                      Ethereum EEZ contracts
                             │ canonical L1 chain + DA
            ┌────────────────┴────────────────────┐
            ▼                                     ▼
  Producer: eez-deriver                Follower: eez-follower
  reconcile L2 safe head               independent replay / DB/RPC
```

This is a responsibility and data-flow map, not an exhaustive Cargo dependency graph. The exact compile-time graph can be checked with `cargo tree -p eez-node --locked` and `cargo tree -p eez-proof-signer --locked`. The library code may be shared across more than one binary; a module is not a microservice merely because it has its own directory.

### Native crate inventory: what each consumes and produces

| Crate | Role / Input | Output or consumer |
|---|---|---|
| eez-node | Producer binary; config, RPC, Reth integration | Sequencing, Composer, execution, local state |
| eez-node-common | Payload selection/shared node context | Ordered payload integration |
| eez-evm | Transactions, state, chain context and execution profile | Deterministic execution, receipts and state updates |
| eez-evm-inspector | EVM call frames and traces | Cross-chain identity/return/effect observations |
| eez-l1 | L1 configuration, headers, chain access | Target context for composition and canonical evidence for derivation |
| eez-composer | Unsettled history, held cross-chain txs, L1 view | Sync preparation, entries/blobs, proving requests, posting |
| eez-control-rpc | Protobuf schema, capabilities, identity, stream frame types | Client/server transport |
| eez-prover-client | Composer evidence/finalization | Requests, response checks, session recovery |
| eez-proof-signer | RLP, authenticated witness, ABI/blobs/context, signer config | Independently validated digest and signature or error |
| eez-prover | Shared proving abstractions and utilities | Proof backend support; not evidence of production ZK |
| eez-blob-codec | Ordinary/cross-chain replay operations | Compact blob representation and decoder |
| eez-payload-codec | Low-level operation structures | Encoded/decoded records |
| eez-protocol | Core ABI mirrors, entries, actions, root updates, hashing | Shared canonical protocol representation |
| eez-primitives | Low-level shared types | Protocol identifiers and primitives |
| eez-deriver | Canonical L1 posts, consumption, DA | Derived history and reconciliation |
| eez-follower | Genesis/config and canonical L1/DA | Independent replay node |
| eez-driver | Protocol-driving support | Support utilities for driving/testing |
| eez-devnet | Exact genesis, source state and history RPC | Single-process development fork, no real settlement |
| eez-testkit | Fixtures and genesis builders | Repeatable tests |
| eez-node-e2e | Configured processes and scenarios | End-to-end test coverage |
| vendor/reth | Pinned upstream node implementation | Cargo-selected execution dependencies |

### The Hydration-specific crates

| Crate | Purpose | Who calls/uses it |
|---|---|---|
| hydration-config | Validate Hydration genesis configuration and rules | Node initialization and replay configuration |
| hydration-consensus-rules | Identify oracle/keeper transactions and constrain ordering | Payload construction, consensus validation and signer replay |
| hydration-node | Integrate Hydration's payload selection and consensus rules | Producer native node |
| hydration-precompiles | Engine-native precompile implementation, currently counter example | REVM via installed execution factory |
| hydration-governance | Read finalized L1 release schedule and model/rehearse rule selection | Governance tooling / planned native activation; not yet wired to live node/signer upgrades |

#### Example 1: a real ordering rule, not Solidity opt-in

Imagine the txpool has ordinary U1, oracle O1 and keeper K1. The Hydration profile establishes the permitted roles in genesis configuration. The payload builder enforces the ordered optional prefix; at most one oracle/keeper.

```text
Mempool:              [ U1 ] [ K1 ] [ O1 ] [ U2 ]
                              │
                              ▼
                      Sequencer / payload builder
                      hydration-node
                              │
             hydration-consensus-rules + hydration-config
                       classify recovered sender
                              │
                              ▼
Candidate block: [ History 0x46? ] [ O1? ] [ K1? ] [ U1 ] [ U2 ]
                              │
                              ▼
               EVM execution + witness collection
                              │
                              ▼
                    Proof Signer replay
                    same ordering rules
                    reject invalid prefix
```

The optional history transaction exception at index zero is for 0x46; 0x45 does not receive that exception. Role transactions enter the ordinary mempool, not outbound cross-chain admission. This is native block validation; applications do not explicitly call the ordering rule.

#### Example 2: a native precompile

A Solidity contract does not import Rust or issue an HTTP request to a Rust service. It can invoke a reserved address registered as a precompile by the execution engine.

```text
Solidity app         REVM / EezEvmFactory      hydration-precompiles    State DB
    │                         │                          │                 │
    ├─ CALL 0x...0800 ───────►│                          │                 │
    │  increment()            ├─ native dispatch ───────►│                 │
    │                         │                          ├─ read slot ────►│
    │                         │                          │◄─ old value 7 ──┤
    │                         │                          ├─ write 8 ──────►│
    │                         │                          │ journaled change│
    │                         │◄─ result/gas ────────────┤                 │
    │◄─ EVM call result ──────┤                          │                 │
```

The current documented counter lives at `0x0000000000000000000000000000000000000800`. It provides a concrete pattern for native integration: get is static-safe; increment rejects static and delegated calls and charges before mutation. Genesis seeds a nonempty account; EezEvmFactory installs the configured Hydration precompile for L2 execution. Mutation must use journaled deterministic state because signer/follower replay must agree. L1 simulation stays stock.

### Solidity contracts: runtime interaction map

```text
ETHEREUM L1
 ┌─────────────┐       ┌─────────────────┐       ┌───────────────────┐
 │ L1 poster   ├──────►│ EEZ registry    ├──────►│ Rollup manager    │
 │ off-chain   │ batch │ entries / roots │       │ profile / context │
 └─────────────┘       └────────┬────────┘       └───────────────────┘
                                │ digest / proof
                                ▼
                       ┌─────────────────────┐
                       │ ECDSAProofSystem    │
                       │ signer authorization│
                       └─────────────────────┘

 Ethereum applications / L1Inbox
                │ call remote-target proxy
                ▼
             EEZ Core + proxy mechanism
═════════════════════════════════════════════════════════
HYDRATIONX L2   │ prepared/replayed native operations
                ▼
           ┌───────────┐       ┌───────────────────────┐
           │ EEZL2     ├──────►│ L2 cross-chain proxy  │
           │ call table│       │ remote caller identity│
           └───────────┘       └───────────┬───────────┘
                                           ▼
                                   L2 app / receiver
```

| Contract / path | What it does |
|---|---|
| EEZ Core registry | L1 batch authorization, accepted commitments, dispatch/consumption and protocol ETH accounting |
| Rollup manager | Registered proof profiles/keys/thresholds, context checks and owner configuration |
| ECDSAProofSystem.sol | Recover/check signature against configured proof authorization, within Core's verification architecture |
| EEZL2 (Core) | Native execution-table loading, incoming call execution, cross-chain proxy semantics |
| L1BlockhashContract | L1 number/hash history imported by system tx 0x46 |
| FeeVault | L2 base-fee credits under native execution; recipient/ownership-controlled withdrawal |
| EEZPostBatcher / MetaPostBatcher | Posting helpers; wiring depends on deployment |
| contracts/src/zisk | ZisK verifier adapter, not production ZK proving evidence |
| bridge/src/messaging/L1Inbox.sol | Verify signed Wormhole message and call L2 target through EEZ proxy |
| HydrationMessageReceiver | Check transport identity, message ID, handler authorization and receipt |
| HydrationMessage / DeliveryReceipt | Envelope and fixed-delivery-marker encoding/validation |
| GovernanceAdapter / L2GovernanceExecutor | Governance messaging adapter and authorized L2 execution path; full wiring pending |

Documented L2 profile addresses:

```text
EEZL2       0x4B2760F84B83d6b3829E30A7573B0172B6d6402C
L1_HISTORY  0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee0077
FeeVault    0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee0078
SYSTEM_ADDR 0xfffffffffffffffffffffffffffffffffffffffe
```

L1 registry, manager and proof system addresses depend on the deployment. Resolve actual deployment records rather than treating hardcoded examples as mainnet addresses.

---

## Extending HydrationX: governance and applications

### Where should a new feature go?

```text
            NEW HYDRATION FEATURE
                      │
                      ▼
            Does it require changes to
            block validity or the EVM?
                │               │
               YES             NO
                │               │
                ▼               ▼
     Native Rust crate      Solidity application
     integrated in all      deployed through EVM
     execution paths              │
                │                 ├─ DEX / lending / vault
                │                 ├─ app-local asset accounting
                │                 └─ contract permissions
                │
     Producer + signer +
     follower same rules

     Cross-chain transport? → Messaging adapters (bridge/ today)
     L1 governance / release metadata? → contracts/src/governance/
```

A sensible **proposed** source layout for feature work:

```text
hydrationX/
├── crates/
│   ├── eez-node/                 existing backbone
│   ├── eez-evm/                  execution integration
│   ├── hydration-config/         native policy/config
│   ├── hydration-precompiles/    native EVM addresses
│   ├── hydration-governance/     native release reader/model
│   └── hydration-risk/           PROPOSED if native policy is needed
├── contracts/
│   └── src/
│       ├── governance/           existing L1 authorities / schedules
│       ├── apps/                 PROPOSED new business contracts
│       │   ├── market/
│       │   └── juicer/
|       |   └── looper/
│       └── risk/                 PROPOSED if Solidity CB is chosen
├── bridge/                       existing Messaging project
└── deploy/ + scripts/
```

Don't create a Rust crate merely because a feature is important. A new DEX contract should usually be Solidity. A native policy is justified when the execution engine itself must enforce a rule regardless of app cooperation.

### Solidity governance vs hydration-governance crate

```text
Hydration OpenGov decision                           Ethereum L1
 ┌───────────────────────┐      messaging       ┌───────────────────────────┐
 │ Existing governance   ├─────────────────────►│ GovernanceAdapter         │
 └───────────────────────┘                      └──────────────┬────────────┘
                                                              ▼
                                                ┌───────────────────────────┐
                                                │ GovernanceExecutor        │
                                                │ AuthorityRegistry         │
                                                │ RuntimeUpgrades schedule  │
                                                └──────────────┬────────────┘
                                                               │ finalized release metadata
═══════════════════════════════════════════════════════════════╪════════════
OFF-CHAIN                                                      ▼
                                                ┌────────────────────────────┐
                                                │ hydration-governance crate │
                                                │ Read schedule / model rules│
                                                └──────────────┬─────────────┘
                                                               │ PROPOSED activation integration
                                                               ▼
                                          Producer + signer + follower rule version
```

The Solidity contracts define and persist on-chain authority, timelocks, schedules, veto/fast-track mechanics or release metadata. The native crate is for reading and interpreting finalized release information, including rehearsal/model logic for selecting native rule versions. In the inspected snapshot it is **not wired as a live automatic native upgrade consumer**. A governance operation on Ethereum cannot by itself install a new Rust binary on every server.

The Swarm governance handoff moves manager and manager ProxyAdmin ownership to the executor. Registry and EEZL2 proxy administrators have their own configured authorities. OpenGov authentication and complete production runtime-activation wiring remain integration tasks.

---
## Source map

These are the primary source references used in the earlier repo review and this revision. The draft is based on the stated snapshot, not an assertion that the moving main branch still has the same implementation. No node build, deployed environment or protocol test was executed for this document.

| Source | Read for |
|---|---|
| [EEZ official overview](https://eez.io/) | Technology goals, synchronous composability |
| [EEZ Core pinned source](https://github.com/eez-association/eez-core-protocol/tree/84a5b5207880f192a6a5896cbfe0bac5249db47f) | Registry, manager, proxies, settlement entries |
| [HydrationX source baseline](https://github.com/galacticcouncil/hydrationX/tree/114b0c7) | Actual Rust/Solidity project layout |
| [HydrationX architecture](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/docs/hydration/l2-architecture.md) | Live/Future/Sync behavior, native txs, L1/L2 contract wiring |
| [eez-proof-signer SPEC](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/crates/eez-proof-signer/SPEC.md) | Actual witness replay, context checks, entry derivation and digest |
| [prove.proto](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/crates/eez-control-rpc/proto/prove.proto) | Exact proof request/response field definitions |
| [Streaming spec](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/crates/eez-control-rpc/STREAMING_SPEC.md) | Session handling, limits, identities |
| [Hydration customization inventory](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/docs/hydration.md) | Native consensus rules, precompile, governance status |
| [Messaging project (bridge/)](https://github.com/galacticcouncil/hydrationX/tree/114b0c7/bridge) | Message envelopes, Inbox, receiver, receipt, tests |
| [Swarm runbook](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/deploy/swarm/README.md) | 24/25-service topology, provisioning, configuration, operator checks |
| [Native devnet](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/deploy/devnet/README.md) | Fork setup and limitations |
| [Polkadot parachain consensus](https://developers.polkadot.com/reference/parachains/consensus/) | Collator and relay-validator comparison |

**Review checklist for this draft:** do the conceptual names stay identifiable in every sequence? Are the process boundaries and output arrows obvious? Are the application proposals distinguishable from the actual node and contracts? In particular verify exact method interfaces, profile restrictions and the desired migration accounting against the selected deployment before relying on them.
