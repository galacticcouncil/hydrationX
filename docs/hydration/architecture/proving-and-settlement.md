# Proving, settlement and data availability

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft |
| Audience | Developers who know Ethereum or Polkadot but have not worked with EEZ |
| Code | `crates/eez-proof-signer`, `crates/eez-follower` |
| Verified at | `114b0c7`; source review only, no node build, deployment or test run |
| Related | [L2 architecture](../architecture.md), [signer specification](../../../crates/eez-proof-signer/SPEC.md), [reading order](../overview.md#from-scratch) |

## Witness, signer and the actual proof protocol

### Witness vs state delta

If the only evidence the signer received was the final changes, it could not know whether those changes were legal.

For a separate Solidity token example:

```solidity
function transfer(address to, uint256 amount) external {
    require(!paused);
    require(!blacklisted[msg.sender]);
    require(balance[msg.sender] >= amount);
    balance[msg.sender] -= amount;
    balance[to] += amount;
}
```

| Key | Original | Result | Needed for replay? |
|---|---:|---:|---|
| Alice.balance | 100 | 90 | Yes, read/write |
| Bob.balance | 50 | 60 | Yes, read/write |
| paused | false | false | Yes, read-only |
| blacklisted[Alice] | false | false | Yes, read-only |
| Charlie.balance | 200 | 200 | Not for this call |

```text
FULL STATE DATABASE                  WITNESS (replay input)
┌───────────────────────────┐        ┌─────────────────────────────┐
│ Alice.balance = 100       ├───────►│ Alice.balance = 100         │
│ Bob.balance = 50          ├───────►│ Bob.balance = 50            │
│ Charlie.balance = 200     │        │ paused = false              │
│ paused = false            ├───────►│ blacklisted[Alice] = false  │
│ blacklisted[Alice]=false  ├───────►│ Contract bytecode           │
│ ...millions of other keys │        │ Authenticated trie paths    │
└───────────────────────────┘        └─────────────┬───────────────┘
                                                   │ plus signed tx
                                                   ▼
                                         ┌───────────────────────┐
                                         │ Signer re-executes    │
                                         └───────────┬───────────┘
                                                     │
                                                     ▼
                                         STATE DELTA (output)
                                         Alice: 100 → 90
                                         Bob:    50 → 60
```

Sending only the delta wouldn't establish that the contract wasn't paused, Alice wasn't blacklisted or the correct bytecode was executed. Witnesses include read-only dependencies and authenticated state access, not just changed keys.

### How can the signer check the whole root using only partial state?

A simplified authenticated binary tree illustrates the idea (real Ethereum tries differ).

```text
BEFORE TX1                            AFTER TX1

       S100                              S(TX1)
       /   \                             /    \
   H(AB)   H(rest)                   H(AB)'   H(rest)
    /  \       ▲                        /  \       ▲
 A=100 B=50    │                     A=90 B=60     │
               │                                   │
        authenticated sibling               reuse unchanged
        subtree hash                        subtree hash
```

The signer receives the relevant state information and sibling/path nodes. It authenticates them against the starting state root, executes TX1, recomputes affected paths, then executes TX2 and TX3 using intermediate state it calculated itself. After all three, it obtains S101 and recomputes H101. It does not need the millions of untouched records.

This is why stateless replay can work without a complete copied blockchain database. Completeness, trie authentication (including necessary removal-closure nodes) and deterministic context are critical. Missing evidence is a rejection, not permission to assume a value.

### Actual HydrationX witness format

The relevant schema is in [crates/eez-control-rpc/proto/prove.proto](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/crates/eez-control-rpc/proto/prove.proto). Not a changed-delta JSON object:

```protobuf
message BlockWitness {
  uint64 number = 1;
  bytes hash = 2;            // 32-byte block hash
  bytes parent_hash = 3;     // 32-byte parent hash
  bytes rlp = 4;             // consensus header + body
  ExecutionWitness witness = 5;
}

message ExecutionWitness {
  repeated bytes state = 1;          // authenticated trie nodes
  repeated bytes codes = 2;          // contract bytecodes
  repeated bytes keys = 3;           // hashed-key preimages
  repeated bytes headers = 4;        // L2 ancestors / BLOCKHASH
  repeated bytes l1_headers_rlp = 5; // separate L1 ancestry
}
```

| Wire data | Why the signer needs it |
|---|---|
| Block RLP | Contains actual ordered transaction data and header/body. A root alone is insufficient to replay. |
| state / codes / keys | Executable original partial state, code and authenticated trie evidence sufficient to update the trie. |
| headers | L2 historical block context needed by EVM operations. |
| l1_headers_rlp | L1 ancestry for validating the configured settlement anchor and imported history. |

The signer is designed for offline verification: it does not fetch missing state from a live L2 RPC. Chain identity, genesis, expected contracts and proof profile are configured locally.

### Exact runtime sequence: Sequencer, Witness, Composer, Signer

Notice that the Sequencer and witness collection are separately labelled even though they are internal components of the same running producer.

```text
    Mempool       Sequencer      EVM + DB        Witness       Composer     Proof Signer
     Reth         eez-node        eez-evm        builder     eez-composer     separate
       │              │              │              │              │              │
     Eligible signed txs             │              │              │              │
       ├──────────────►              │              │              │              │
       │              │              │              │              │              │
       │           Ordered txs + context            │              │              │
       │              ├──────────────►              │              │              │
       │              │              │              │              │              │
       │              │  Accessed keys + original trie evidence    │              │
       │              │              ├──────────────►              │              │
       │              │              │              │              │              │
       │         Executed block, receipts           │              │              │
       │              ◄──────────────┤              │              │              │
       │              │              │              │              │              │
       │              │     Block RLP, header, eligible range      │              │
       │              ├────────────────────────────────────────────►              │
       │              │              │              │              │              │
       │              │              │          ExecutionWitness (data)           │
       │              │              │              ├──────────────►              │
       │              │              │              │              │              │
       │              │              │   Composer: assemble entries / blobs       │
       │              │              │              │              │              │
       │              │              │  ProveStream: RLP + witness + ABI + blobs + context
       │              │              │              │              ├──────────────►
       │              │              │              │              │              │
       │              │              │              Signer: authenticate, replay, verify
       │              │              │              │              │              │
       │              │              │              │     Digest + 65-byte ECDSA signature
       │              │              │              │              ◄──────────────┤
       │              │              │              │              │              │
```

This is a logical runtime trace, not an assertion that the internal witness collector has a separate gRPC interface or that the Sequencer owns all witness-generation code.

### Exact Composer → Signer communication

The Composer uses the **`prove.v2.Prover.ProveStream`** gRPC interface. `eez-prover-client` is the client library inside the producer. `eez-proof-signer` is the service on the other side.

```text
Composer / Prover client                     Proof Signer
           │                                       │
           ├─ Capabilities request ───────────────►│
           │◄─ profile, identity, limits ──────────┤
           │                                       │
           ├─ Begin(rollup_id, anchor_number, ────►│
           │        anchor_hash, anchor_state_root)│
           │◄─ Ready(session / epoch) ─────────────┤
           │                                       │
           ├─ BlockWitness(101, hash, parent, ────►│
           │                rlp, witness)          │ authenticate + replay
           │◄─ ACK ────────────────────────────────┤
           │                                       │
           ├─ additional BlockWitness frames ─────►│
           │◄─ ACK after validation ───────────────┤
           │                                       │
           ├─ Finalize(range, terminal hash, ─────►│
           │            ABI, blobs, context)       │ validate entries/blobs
           │                                       │ recompute digest
           │◄─ Proof(publicInputsHash, signature) ─┤
           │                                       │
```

This is the successful logical stream; use the actual proto and streaming spec for field names, limits, resume/retry and error semantics. Acknowledgment only means a frame is accepted/validated; it is not final settlement. An invalid proposal never receives a successful proof response from an honest signer.

### What the signer does with those inputs

```text
 Composer's claimed proposal          Witness + actual txs
 ┌─────────────────────────┐          ┌─────────────────────────┐
 │ H100 → H101             │          │ TX1, TX2, TX3 in RLP    │
 │ expected effects        │          │ authenticated pre-state │
 │ entry chain and blobs   │          │ code + header ancestry  │
 └────────────┬────────────┘          └────────────┬────────────┘
              │                                    │
              └────────────────┬───────────────────┘
                               ▼
                  ┌───────────────────────────────┐
                  │ Proof Signer                  │◄── local config
                  │ Check identity & continuity   │    genesis/profile
                  │ Authenticate pre-state        │    contract addresses
                  │ Replay actual ordered txs     │    rollup ID/vkey
                  │ Recompute state/header roots  │
                  │ Validate entries and DA       │
                  └──────────────┬────────────────┘
                                 │
                     ┌───────────┴───────────┐
                     ▼                       ▼
               all checks pass          any check fails
                     │                       │
                     ▼                       ▼
             ECDSA sign digest             Reject
                     │                   no signature
                     ▼
               Return to Composer
```

For our example:

| | Honest candidate | Dishonest candidate |
|---|---|---|
| Alice | 92 | 92 |
| Bob | 55 | 55 |
| Charlie | 23 | 23 |
| Attacker | 0 | 1,000 (invented) |
| Signer replay root | S101 | S101 |
| Candidate claimed root | S101 | Sfake |
| Outcome | Attest | Reject |

The signer checks the proposed history, its witnesses and exact settlement representation against configured rules. It does not magically know which future L1 block will be canonical: L1 independently enforces actual context, registered authorization and commitment continuity/consumption. This is separate from checking the witness cryptography.

### What exactly is signed?

The signature is **not the witness**, and it is not an ECDSA signature over just an arbitrary new state root.

```text
Mutable / static entries     Blob hashes    Custom data hashes
             │                   │                  │
             └───────────────────┼──────────────────┘
                                 ▼
                             shared hash
                                 │
                                 │   Proof-system accumulator
                                 │   (rollupId + registered vkey)
                                 │             │
                                 └──────┬──────┘
                                        ▼
                               publicInputsHash
                                        │
                                   ECDSA sign
                                        ▼
                           65 bytes: r || s || v
```

Simplified current signer digest formula (consult the [signer specification](../../../crates/eez-proof-signer/SPEC.md) §12 for exact ABI encoding):

```text
H = keccak256

shared = H(abi.encode(entryHashes)
        || abi.encode(staticEntryHashes)
        || abi.encode(blobHashes)
        || H(empty_callData)
        || abi.encode(customDataHashes)
        || packed_address20(zero))

acc = H(abi.encode(bytes32(0), uint64(rollupId), bytes32(vkey)))

publicInputsHash = H(shared || acc)
```

The signer returns a raw digest signature with canonical recovery representation (low-s, v 27/28), not an EIP-191 or EIP-712 prefixed signature. Some dispatch-count carriers are admission-checked but not included in this digest. Do not infer that every ABI field is signed.

### Who runs it, and why is an ECDSA signer not a ZK prover?

| Property | HydrationX signature profile | ZK rollup | Optimistic rollup |
|---|---|---|---|
| Evidence on L1 | Authorized ECDSA signature(s) | Validity proof | Commitments with dispute/fraud mechanism |
| Independent execution | Signer replays | Prover computes proof | Challengers can challenge |
| Trust | Correct replay, authorized quorum, configuration and governance | Sound proof system/verifier, data and governance | Effective challenges, dispute rules, data and governance |
| Challenge period | Not intrinsically required | Not intrinsically required | Usually required |

A signature proves the authorized signing key signed a digest. It does not, by itself, prove correct execution. In the inspected Swarm test stack three signer services are configured and two matching attestations are required. A TEE is not established by this architecture. The ZisK adapter is not evidence that a production ZK guest/prover has been integrated.

If the attestation quorum is compromised, L1 can accept a false authorized claim within the remaining on-chain checks. Ethereum itself does not have to be compromised. Ethereum validators correctly execute the configured verification contract.

---

## L1 settlement, data availability and follower

### Three signing keys — who pays gas?

| Role | Signs | Location | Cost |
|---|---|---|---|
| User | Individual L2 transaction | Wallet | L2 transaction fee when executed |
| Proof Signer | Verified batch public-input digest | Off-chain | CPU/RAM, zero Ethereum gas for signing |
| L1 poster | Ethereum transaction calling EEZ | Off-chain construction; mined L1 transaction | Actual L1 gas and blob fees, funded ETH account |

They are logically distinct roles; the same operator may control more than one, but the keys and authority should be separated.

```text
Proof Signer             Composer / L1 poster        Ethereum
    │                             │                    │
    ├─ 65-byte signature ────────►│                    │
    │  no L1 gas                  │ assemble batch     │
    │                             │ sign with funded   │
    │                             │ L1 posting key     │
    │                             ├─ tx + blobs ──────►│
    │                             │                    │ execute
    │                             │◄─ L1 receipt ──────┤
```

The poster must pay the L1 transaction costs. A signer-only key can have zero ETH balance.

### What happens inside Ethereum?

```text
OFF-CHAIN
 Composer / L1 poster
        │
        │ ordered L1 transaction:
        │ postAndVerifyBatch(batch), proofs, blobs
        ▼
══════════════════════════════════════════════════════════════════════
ETHEREUM L1 CONTRACTS
        │
        ▼
┌──────────────────────────┐
│ EEZ registry             │
│ Decode entries and proofs│
│ Read registered profile  │
└──────────┬───────────────┘
           │ context / configured identity
           ▼
┌──────────────────────────┐
│ Rollup manager           │
│ Verify L1 context rules  │
│ Registered proof system  │
└──────────┬───────────────┘
           │ configured verifier/authorization context
           ▼
┌──────────────────────────┐
│ ECDSA proof verifier     │  digest + signature(s)
│ Recover signer address   │  (not witness, not all L2 txs)
│ Check authorization      │
└──────────┬───────────────┘
           │ proof authorization
           ▼
┌──────────────────────────┐
│ EEZ registry             │
│ Check starting root      │
│ Consume eligible entries │
│ Update accepted root     │
└──────────┬───────────────┘
           │ canonical receipt / effects
           ▼
  Ethereum consensus / finality
```

This shows the logical validation responsibilities of Core, manager and proof system. It is not literal line-by-line Solidity code or an assumption that all authorization checks are owned by one function in the verifier.

For our simple ordinary batch:

| Before | After successful ordinary settlement |
|---|---|
| Accepted commitment H100 | Accepted commitment H101 |
| L1 registry does not store individual L2 balances | Still does not store individual L2 balances |
| L2 local DB has executed S101 | The batch is canonically recognized after appropriate L1 consumption |

The actual entry must be eligible, the proof authorized and the target context correct. For cross-chain posts, not all proposed effects necessarily become canonical. One successful posting receipt is not enough to assert every entry was consumed.

### Witness vs calldata vs blob

These are three separate carriers.

```text
                                   Composer
                                      │
          ┌───────────────────────────┼───────────────────────────┐
          ▼                           ▼                           ▼
   ExecutionWitness              Settlement ABI              DA blobs
   ┌───────────────────┐       ┌──────────────────┐        ┌─────────────────┐
   │ Trie nodes        │       │ Entries          │        │ Compact replay  │
   │ Original values*  │       │ Root updates     │        │ ops and tx data │
   │ Code / key hashes │       │ Proofs / indices │        │ Cross-chain     │
   │ L2/L1 headers     │       │ Context          │        │ semantic records│
   └─────────┬─────────┘       └────────┬─────────┘        └────────┬────────┘
             │ gRPC                     │ L1 tx calldata            │ blob sidecars
             ▼                          ▼                           ▼
       Proof Signer                EEZ contracts               L1 DA access
       Replay and attest           Verify/consume                    │
                                                                     ▼
                                                               Follower
                                                               Replay history
```

*Original values are authenticated through trie evidence; the real wire is not a plain map of human-readable balances.

The witness is sent to the signer for validating execution. The ABI is consumed by Ethereum contracts. Published blob replay data is used for reconstructing the accepted L2 history. The signer also validates that the blob contents encode the expected replay operations and binds the relevant versioned hashes.

Ethereum blobs are not a permanent archive. Cold follower rebuild requires historical blob access or a supported recovery source, exact genesis and compatible execution rules.

### What is eez-follower?

The producer's Deriver and an independent Follower use canonical L1 information to reconstruct accepted L2 history.

```text
        ETHEREUM L1
┌─────────────────────────────┐
│ Canonical L1 blocks         │
│ EEZ postings / receipts     │
│ Actual consumed entries     │
│ Blob references + DA blobs  │
└──────────────┬──────────────┘
               │ canonical evidence
       ┌───────┴───────────────┐
       ▼                       ▼
Producer (eez-node)      Independent (eez-follower)
┌───────────────────┐    ┌─────────────────────────┐
│ Deriver           │    │ Derivation + EVM replay │
│ Reconcile local   │    │ Start from genesis or   │
│ candidate history │    │ supported recovery state│
└─────────┬─────────┘    └────────────┬────────────┘
          │                           │
          ▼                           ▼
Producer safe L2 head         Own L2 DB + RPC
```

The Follower does not need the private proof-signer key, the poster key or a Composer to propose batches. It reads L1 execution/consensus/blob data, decodes the replay stream and applies the same deterministic rules. It can optionally follow an unsafe feed, but accepted state must be derived from L1.

### Pending, unsafe, posted, safe, finalized

```text
PENDING       UNSAFE                   POSTED           SAFE            FINALIZED
   │             │                         │               │                 │
   ●─────────────●─────────────────────────●───────────────●─────────────────●
 wallet tx     L2 receipt               L1 tx          L1-derived          L1 block
 in pool       local execution          included       accepted L2         finalized
```

The proof may be ready long before L1 inclusion. If posting stalls, ordinary L2 blocks may continue to be produced locally, but the safe/finalized heads need not advance. A local receipt, a proof signature, an L1 posting receipt and a finalized destination effect are different observations.

---
