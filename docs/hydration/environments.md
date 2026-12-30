# Environments and operating the rollup

| Field | Value |
| --- | --- |
| Type | Runbook |
| Status | Draft |
| Audience | Developers who know Ethereum or Polkadot but have not worked with EEZ |
| Code | `deploy/` |
| Verified at | `114b0c7`; source review only, no node build, deployment or test run |
| Related | [Genesis](operations/genesis.md), [Swarm runbook](../../deploy/swarm/README.md), [overview](overview.md) |

## Which environment do you actually need?

| Goal | Minimum | What it does not prove |
|---|---|---|
| Write/test Solidity on local HydrationX state | One native eez-devnet process with exact genesis, source L2 RPC and L1 header RPC | No EEZ settlement, signer, or actual cross-chain calls |
| Read independently derived accepted L2 | Follower + genesis, L1 execution/consensus/DA access, disk | Cannot propose/settle batches |
| Produce and settle a real rollup | Producer, persistent state/witnesses, matching proof quorum, funded poster, L1 access, deployed/registered EEZ contracts, compatible builder/inclusion path | Requires actual network configuration and qualification |
| Full private lab with own Ethereum | Localnet Swarm all core services + optional explorers | Test infrastructure isn't production security |
| Staging | Lark Swarm | Don't assume production release qualification |

## Start a native local app fork

This is the fastest route for an app developer not exercising actual EEZ cross-chain execution. The documented native fork uses historical source RPC state and exact chain config; changes remain local/in memory.

```text
Historical Lark L2 RPC         Lark L1 RPC
           │                         │
           │ pinned block reads      │ exact history context
           └─────────────┬───────────┘
                         ▼
                 eez-devnet process
              Hydration EVM + local overrides
                         ▲
                         │ JSON-RPC 127.0.0.1:19400
                         │
                  Foundry / wallet
```

Source commands:

```bash
git clone --recurse-submodules https://github.com/galacticcouncil/hydrationX.git
cd hydrationX
git checkout 114b0c7
git submodule update --init --recursive

# Obtain the correct deployed Lark genesis from the operator.
bash scripts/devnet.sh fork \
  --fork-url https://rpc.eez.lark.hydration.cloud \
  --l1-url https://rpc-l1.eez.lark.hydration.cloud \
  --chain-config artifacts/devnet-fork/lark-genesis.json

cast rpc --rpc-url http://127.0.0.1:19400 devnet_info
cast rpc --rpc-url http://127.0.0.1:19400 evm_snapshot
```

Requirements: matching executable or Rust 1.96.0 with native compilation dependencies (LLVM 23, Polly, Clang 23, m4); Foundry 1.7.1 for contract tooling. Ctrl+C discards local changes. Default anchor is safe; remote state is pinned and read on demand. No accounts unlocked by default; local state root is a placeholder rather than real accepted consensus evidence. Cross-chain calls are rejected.

## The full localnet: 24 runtime services, grouped by role

The complete test stack includes a private Ethereum network and proposer-builder infrastructure. Do not mistake every Docker service for part of the rollup itself.

```text
                            USER / APPLICATION
                                     │
                                     │ L2/L1 Composer front RPC
                                     ▼
HYDRATIONX PRODUCER (2 SERVICES)
┌─────────────────────────────────────┐
│ Producer: eez-node                  │───────────┐
│ RPC / Mempool / Sequencer           │ proof     │
│ EVM / DB / Witness / Composer       │ request   ▼
│ Prover client / Poster / Deriver    │     SIGNERS (3 SERVICES)
│ Embedded L1 execution access        │   ┌────────────────────────┐
├─────────────────────────────────────┤   │ eez-proof-signer-1     │
│ Dedicated L1 beacon                 │   │ eez-proof-signer-2     │
└─────────────────┬───────────────────┘   │ eez-proof-signer-3     │
                  ▲  │ ordered settlement │ 2 matching approvals   │
                  │  │ bundle             └───────────┬────────────┘
                  │  └───────────────────────────────┐│ signatures
                  │                                  │└──► producer
                  │                                  ▼
                  │                     BUILDER (3 SERVICES)
                  │                  ┌─────────────────────────┐
                  │                  │ Builder execution       │
                  │                  │ Builder beacon          │
                  │                  │ MEV-Boost               │
                  │                  └────────────┬────────────┘
                  │                               │ payload / bid
                  │                               ▼
                  │                      RELAY (4 SERVICES)
                  │                  ┌─────────────────────────┐
                  │                  │ Relay API / housekeeper │
                  │                  │ PostgreSQL / Redis      │
                  │                  └────────────┬────────────┘
                  │                               │ selected bid/payload
                  │                               ▼
                  │                    PRIVATE L1 (3 SERVICES)
                  │                  ┌──────────────────────────┐
                  └──────────────────┤ L1 execution client      │
            canonical headers,       │ L1 beacon / validator    │
            receipts, blob access    │ EEZ contracts execute    │
                                     └────────────┬─────────────┘
                                                  │ beacon peering
                                                  ▼
                                       Peer manager (1 service)

 OBSERVABILITY: EXPLORERS (8 SERVICES)
   L1 RPC ─► L1 indexer ─► L1 gateway / frontend
   L2 RPC ─► L2 indexer ─► L2 gateway / frontend
             Shared explorer PostgreSQL + source verifier
```

Counts: 2 producer + 3 signers + 3 builder + 4 relay + 3 private L1 + 1 peer manager + 8 explorer = 24. Lark adds an HTTPS gateway (25). One-shot deployment and verification jobs are additional. The arrows summarize functional dependencies, not exact network overlays.

### What each service does

| Group | Service | Purpose |
|---|---|---|
| L1 | execution | Execute actual L1 transactions and EEZ contracts; state and receipts |
| L1 | beacon | Consensus view, slot/finality, blobs |
| L1 | validator | Block proposing/attesting with private test keys |
| PBS relay | relay API | Bids and payload delivery |
| PBS relay | housekeeper | Relay lifecycle/housekeeping |
| PBS relay | PostgreSQL | Persistent relay records |
| PBS relay | Redis | Transient cache and coordination |
| Builder | execution | Simulate ordered bundles and construct payload candidates |
| Builder | beacon | Builder consensus view |
| Builder | MEV-Boost | Proposer/relay bid and payload interface |
| Connectivity | peer manager | Maintains genesis-bound beacon connectivity |
| HydrationX | producer | Actual eez-node process including Sequencer, Witness, Composer, Deriver |
| HydrationX | beacon | Dedicated L1 consensus/blob view |
| Signers | signer-1 | Independently replay and sign |
| Signers | signer-2 | Independently replay and sign |
| Signers | signer-3 | Independently replay and sign |
| Explorers | L1 Blockscout backend | Index L1 receipts/logs/state |
| Explorers | L2 Blockscout backend | Index L2 receipts/logs/state |
| Explorers | L1 frontend | L1 human UI |
| Explorers | L2 frontend | L2 human UI |
| Explorers | L1 gateway | L1 API/UI routing |
| Explorers | L2 gateway | L2 API/UI routing |
| Explorers | PostgreSQL | Index database |
| Explorers | source verifier | Solidity source verification |

The Reth state database used by the producer is not Relay PostgreSQL or Blockscout PostgreSQL. Explorers can be down without stopping consensus or settlement. An external public Ethereum deployment does not require Hydration to run the complete Ethereum validator network itself.

### What actually happens between the services during a post?

```text
Composer        Signer quorum       Builder       Relay         L1 validator / EL
   │                  │                │             │                  │
   ├─ ProveStream ───►│                │             │                  │
   │◄─ 2 signatures ──┤                │             │                  │
   ├─ ordered bundle ─────────────────►│             │                  │
   │                  │                │ simulate    │                  │
   │                  │                ├─bid/payload►│                  │
   │                  │                │             │◄─ bid request ── ┤ MEV-Boost
   │                  │                │             ├─ selected data ─►│
   │                  │                │             │                  │ propose
   │                  │                │             │                  │ execute
   │◄──────────────────── canonical L1 records and blobs ───────────────┤
   │ Deriver reconciles L2             │             │                  │
```

This is the logical PBS pipeline; exact bid/payload APIs and timing are builder/relay-specific.

## Spin up the full localnet

Prerequisites from the pinned runbook:

- Recursive source/Core submodule matching the intended release.
- Docker Swarm with persistent amd64 data node (placement label `platform.data=true`).
- Python 3 + PyYAML; Linux Python 3.12+ for governance helper.
- Rust 1.96.0, Foundry 1.7.1, curl and required native compilation dependencies for source/tooling.
- Five compatible images: node, signer, deployment helper, Blockscout backend, explorer frontend. Build or acquire matching release artifacts and image digests/runtime manifest.

```bash
bash scripts/governance/prepare-swarm-governance.sh

# Preview; do not destroy existing chain state accidentally.
sudo bash scripts/localnet.sh reset

# Fresh disposable localnet ONLY; replace placeholder image references.
sudo env EEZ_LOCALNET_NODE_IMAGE=YOUR_NODE_IMAGE \
  EEZ_LOCALNET_SIGNER_IMAGE=YOUR_SIGNER_IMAGE \
  EEZ_LOCALNET_DEPLOY_IMAGE=YOUR_DEPLOY_IMAGE \
  EEZ_LOCALNET_BLOCKSCOUT_IMAGE=YOUR_BACKEND_IMAGE \
  EEZ_LOCALNET_EXPLORER_FRONTEND_IMAGE=YOUR_FRONTEND_IMAGE \
  bash scripts/localnet.sh reset --yes
```

**Warning: reset --yes destroys the owned localnet state and keys and provisions fresh networks.** Do not run it on a chain whose history you need. Use up/down and the documented resume path with the original five image selections and retained journals for an existing installation.

```bash
sudo bash scripts/localnet.sh up
sudo bash scripts/localnet.sh status-all
sudo bash scripts/localnet.sh check-all
sudo bash scripts/localnet.sh check-explorers
sudo bash scripts/localnet.sh check-governance

# When stopping without resetting data:
sudo bash scripts/localnet.sh down
```

Image build helper (example path/image namespace, not a supplied actual image):

```bash
sudo bash deploy/swarm/common/build-images.sh \
  ghcr.io/your-account/eez-lark /absolute/path/to/build-output
```

Deployment templates live in `deploy/swarm/common/stacks/`; localnet and Lark network configuration select identities and services.

```bash
python3 scripts/render-swarm.py localnet relay > /tmp/eez-relay.json
sudo docker stack config -c /tmp/eez-relay.json
python3 -m unittest discover -s deploy/swarm/common/tests -v

forge build --root bridge
forge test --root bridge
```

Software provisioning creates/validates private L1, PBS connectivity, deployed EEZ, rollup registration/genesis, authorized proof quorum, governance and readiness. Treat interrupted provisioning as a resumable state machine according to documented journals. Do not copy incompatible old data paths or slashing/validator keys into a new network.

## Localnet stack

                       WALLETS / dAPPS / DEVELOPERS
                                    │
                                    │ JSON-RPC
                                    ▼
┌──────────────────────────────────────────────────────────────────────────┐
│ HYDRATIONX L2 — our blockchain                              2 services   │
│                                                                          │
│  ┌───────────────────────────────┐       ┌───────────────────────────┐   │
│  │ eez-node / Composer           │       │ HydrationX Beacon         │   │
│  │                               │       │ (Lighthouse)              │   │
│  │ RPC / Mempool                 │       │                           │   │
│  │       ↓                       │       │ Follows Ethereum L1       │   │
│  │ Sequencer ↔ L2 State DB       │       │ consensus and blocks      │   │
│  │       ↓                       │       │                           │   │
│  │ EVM execution                 │       └─────────────┬─────────────┘   │
│  │       ↓                       │                     │                 │
│  │ Block + Witness               │                     │ L1 context      │
│  │       ↓                       │                     │                 │
│  │ Composer ◄────────────────────┼─────────────────────┘                 │
│  │                               │                                       │
│  │ Embedded L1 execution client  │                                       │
│  └──────┬──────────────────▲─────┘                                       │
│         │                  │                                             │
└─────────┼──────────────────┼─────────────────────────────────────────────┘
          │                  │
          │ Proposal         │ 2 valid signatures
          │ + Witness        │
          ▼                  │
┌────────────────────────────┴─────────────────────────────────────────────┐
│ PROOF SIGNERS — verify HydrationX execution                 3 services   │
│                                                                          │
│       Signer 1            Signer 2             Signer 3                  │
│      ┌─────────┐         ┌─────────┐          ┌─────────┐                │
│      │ Replay  │         │ Replay  │          │ Replay  │                │
│      │ Verify  │         │ Verify  │          │ Verify  │                │
│      │ Sign    │         │ Sign    │          │ Sign    │                │
│      └─────────┘         └─────────┘          └─────────┘                │
│                                                                          │
│             At least 2 of 3 must authorize the proposal                  │
└──────────────────────────────────────────────────────────────────────────┘

                                    │
                  Composer receives signatures,
                  constructs and submits an ordered bundle
                                    │
                                    ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ BUILDER STACK                                               2 services  │
│                                                                         │
│  ┌───────────────────────────┐       ┌─────────────────────────────┐    │
│  │ Ethereum Block Builder    │◄─────►│ Builder Beacon              │    │
│  │ (rbuilder)                │       │ (Lighthouse)                │    │
│  │                           │       │                             │    │
│  │ Receives ordered bundles  │       │ Follows L1 consensus        │    │
│  │ Simulates transactions    │       │ Knows current block context │    │
│  │ Builds Ethereum payload   │       └─────────────────────────────┘    │
│  └──────────────┬────────────┘                                          │
└─────────────────┼───────────────────────────────────────────────────────┘
                  │ Proposed Ethereum block payload / bid
                  ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ PBS RELAY STACK                                             4 services  │
│                                                                         │
│                    ┌─────────────────────┐                              │
│                    │ Relay API           │                              │
│                    │ Receives builder bids│                             │
│                    │ Delivers payloads   │                              │
│                    └──────────┬──────────┘                              │
│                               │                                         │
│         ┌──────────────┬──────┴──────┬────────────────┐                 │
│         ▼              ▼             ▼                │                 │
│     PostgreSQL       Redis       Housekeeper          │                 │
│     Persistent       Cache       Maintenance          │                 │
│     data                                              │                 │
└───────────────────────────────────────────────────────┼─────────────────┘
                                                        │
                                                        ▼
                                          ┌───────────────────────┐
                                          │ MEV-Boost             │
                                          │       1 service       │
                                          │ Connects Ethereum     │
                                          │ proposers to relays   │
                                          └──────────┬────────────┘
                                                     │ Selected payload
                                                     ▼
┌──────────────────────────────────────────────────────────────────────────┐
│ ETHEREUM L1 — settlement blockchain                          3 services  │
│                                                                          │
│            ┌─────────────────────────────┐                               │
│            │ L1 Validator                │                               │
│            │ Proposes / attests blocks   │                               │
│            └──────────────┬──────────────┘                               │
│                           │                                              │
│                           ▼                                              │
│            ┌─────────────────────────────┐                               │
│            │ L1 Beacon (Lighthouse)      │                               │
│            │ Ethereum consensus          │                               │
│            │ Slots, blocks and finality  │                               │
│            └──────────────┬──────────────┘                               │
│                           │ Engine API                                   │
│                           ▼                                              │
│            ┌─────────────────────────────┐                               │
│            │ L1 Execution Client (Reth)  │                               │
│            │                             │                               │
│            │ Ethereum EVM                │                               │
│            │ Ethereum State DB           │                               │
│            │                             │                               │
│            │  ┌───────────────────────┐  │                               │
│            │  │ EEZ Registry          │  │                               │
│            │  │ Rollup Manager        │  │                               │
│            │  │ ECDSA Proof Verifier  │  │                               │
│            │  │ Ethereum applications │  │                               │
│            │  └───────────────────────┘  │                               │
│            └──────────────┬──────────────┘                               │
└───────────────────────────┼──────────────────────────────────────────────┘
                            │
                            │ Canonical L1 blocks, receipts,
                            │ settlement records and blobs
                            ▼
                  HydrationX node / Deriver
                  Reconstruct accepted L2 history


┌──────────────────────────────────────────────────────────────────────────┐
│ BEACON PEER MANAGER                                          1 service   │
│                                                                          │
│                     Ethereum L1 Beacon                                   │
│                          ▲      ▲                                        │
│                          │      │                                        │
│                HydrationX        Builder                                 │
│                  Beacon ◄──────► Beacon                                  │
│                                                                          │
│  Peer manager maintains connectivity between these three beacon clients. │
└──────────────────────────────────────────────────────────────────────────┘


┌──────────────────────────────────────────────────────────────────────────┐
│ EXPLORERS — observability only                              8 services   │
│                                                                          │
│  Ethereum L1 RPC                       HydrationX L2 RPC                 │
│        │                                      │                          │
│        ▼                                      ▼                          │
│  L1 Blockscout                          L2 Blockscout                    │
│        │                                      │                          │
│        ├──────── Shared PostgreSQL ───────────┤                          │
│        ├──────── Solidity Verifier ───────────┤                          │
│        ▼                                      ▼                          │
│  L1 Frontend                            L2 Frontend                      │
│        │                                      │                          │
│  L1 Gateway                             L2 Gateway                       │
└──────────────────────────────────────────────────────────────────────────┘

## Hydration on the localnet

L1 **414141**, L2 **424242**, Hydration rules version 1 from genesis.
This isolated network uses public Hardhat fixture accounts:

| Role | Account |
| --- | --- |
| Oracle updater | Account 2: `0x3c44cdddb6a900fa2b585dd299e03d12fa4293bc` |
| PEPL keeper | Account 3: `0x90f79bf6eb2c4f870365e785982e1f101e93b906` |

The [deployment script](../../deploy/swarm/localnet/scripts/l2-deploy.sh) copies
`genesis.dev.json`, sets these funded roles in `config.hydration` and seeds
counter `0x…0800` with nonce 1, zero balance and no code/storage. Base fixtures
remain unchanged. Registration binds genesis/settlement profile; the RPC
validation identity additionally binds the complete chain document.
Registration does not attest the signer's binary or every JSON field.

Composer and the independent ECDSA signer consume the same genesis. Counter,
protocol-prefix and signer hooks activate together. Submit role transactions
through the ordinary L2 mempool; cross-chain fronts reject protocol transactions
intended for the Live-block prefix. Roles identify authorities; oracle/PEPL
applications still need deployment.

The [Swarm lifecycle](../../deploy/swarm/README.md#run-check-and-stop) and
[L2 runbook](../../deploy/swarm/README.md#services-and-interfaces) hold the commands; the
[L2 architecture and lifecycle](architecture.md) explains execution and settlement.
The [genesis runbook](operations/genesis.md) describes the `config.hydration` section.

Fresh setup transfers the manager and its ProxyAdmin to the
[L1 governance executor](../../deploy/swarm/README.md#l1-governance).
Its 2-of-3 committee uses different accounts from the settlement signers.

### Local validation

Use the [counter canary](../../deploy/swarm/README.md#fees-and-counter-canary) for
counter execution and settlement, and the
[cross-chain checks](../../deploy/swarm/README.md#cross-chain-validation) for bidirectional
and nested calls. These do not establish complete Hydration ordering coverage,
independent follower replay, crash/queue durability, restore or Chiado deployment.

Public fixture keys are local-only; Lark/Chiado require separate accounts.
Role/chain changes require a fresh network. There is no activation-height or
existing-genesis migration path. This deployment enables neither Hydration-aware
ZisK proving nor governance-controlled runtime activation.

## Deployment profiles and RPC interfaces

| Network | L1 chain ID | L2 chain ID |
|---|---:|---:|
| Localnet | 414141 | 424242 |
| Lark | 686868 | 696969 |
| Chiado | 10200 | deployment-specific |
| Ethereum mainnet | 1 | deployment-specific |

The Lark staging deployment is a private Ethereum PoS chain plus EEZ rollup, not the existing Polkadot Hydration Lark chain's settlement layer. Separate Compose recipes exist for Chiado, Ethereum and Kurtosis. Use the corresponding runbook rather than mixing configurations.

| Interface | Documented internal endpoint/port |
|---|---|
| L1 execution RPC | 8545 |
| L1 Composer front | 18999 |
| L2 Composer front | 18998 |
| Regular L2 node/debug RPC | 18688 |
| Signer gRPC | 50061; private/restricted |
| Native devnet | 127.0.0.1:19400 |
| Local explorer private host access | 18110 L2, 18112 L1 |

Composer fronts expose EEZ-specific request/status and settlement correlation methods in addition to supported wallet methods. The ordinary debug RPC is distinct. Check actual deployment bindings; internal ports are not automatic public endpoints.

### Signer configuration: what must match?

| CLI | Environment variable | Purpose |
|---|---|---|
| --listen-addr | EEZ_PROOF_SIGNER_ADDR | gRPC address, default 127.0.0.1:50061 |
| --chain-config | EEZ_CHAIN_CONFIG | Exact L2 genesis/rules |
| --l1-chain-config | EEZ_L1_CHAIN_CONFIG | Exact L1 execution context configuration |
| --registry-address | EEZ_REGISTRY_ADDRESS | L1 Core registry identity |
| --manager-address | EEZ_ROLLUP_MANAGER_ADDRESS | L1 manager identity |
| --rollup-id | EEZ_ROLLUP_ID | Registered rollup identity |
| --vkey | EEZ_VKEY | Verifier key identifier |
| --signer-key | EEZ_PROOF_SIGNER_KEY | Protected private attester key |
| --attester-address | EEZ_ATTESTER_ADDRESS | Expected recovered signer |
| --proof-system | EEZ_PROOF_SYSTEM | Configured proof system |

No actual signing keys belong in this document, source-control or public logs. Each quorum member has its own authorized key and same agreed execution configuration. The proof signer is offline with respect to live chain RPC providers.

## Verify a running stack boundary by boundary

```text
Wallet submits tx
      │
      ▼
Mempool/admission → Sequencer receipt → L2 unsafe head
                                          │
                                          ▼
                                    Composer window
                                          │
                                          ▼
                                Witness + signer quorum
                                          │
                                          ▼
                                 L1 poster / builder
                                          │
                                          ▼
                            Ethereum canonical inclusion
                                          │
                                          ▼
                             Actual EEZ entry consumption
                                          │
                                          ▼
                              Deriver / follower safe head
                                          │
                                          ▼
                                     L1 finality
```

```bash
sudo bash scripts/localnet.sh check-all
sudo docker service ps JOB_NAME --no-trunc
sudo docker service logs --tail 100 JOB_NAME

cast rpc --rpc-url "$L2_FRONT" eth_chainId
cast rpc --rpc-url "$L2_FRONT" eth_getBlockByNumber safe false
cast rpc --rpc-url "$L2_FRONT" eth_getBlockByNumber finalized false
```

Where supported, use `eez_getSettlementByL2Block` and `eez_getSettledL2RangesByL1Block` to correlate L2 blocks with canonical L1 postings (unknown L2 block returns null; no batch in an L1 block returns an empty list). Check actual consumption and destination storage, not merely a posting receipt.

Pinned validation-image smoke cases include counter/counterL2/nestedCounter and an extended suite. Use the documented `scripts/localnet.sh validate smoke` or `extended` path on a healthy disposable testnet with appropriate fixtures; these scenarios deploy/test contracts and may spend fixture funds.

| Symptom | First boundary to inspect |
|---|---|
| No local receipt | RPC, transaction admission, gas, node execution |
| Local unsafe chain advances but no proof | Composer window, witnesses, signer availability/profile |
| Proof but no L1 posting | Poster balance, builder path, target context |
| L1 post but no destination effect | Entry consumption, proxy/caller identity, revert, actual destination receipt |
| Follower behind | Genesis/rules, canonical L1 range, historical DA blobs |
| Safe not finalized | L1 consensus finality |
| Wormhole message failed | VAA/domain/emitter, proxy existence, canonical receiver delivered flag |
| Restart lost cross-chain jobs | Held requests can be memory-resident; verify canonical state before resubmitting |

Protect keys, genesis, deployment checksums, validator slashing data, persistent storage, journals and matching snapshots. A successful readiness job is not a disaster recovery test.

---
