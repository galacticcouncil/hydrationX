# One transaction from wallet to settlement

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft |
| Audience | Developers who know Ethereum or Polkadot but have not worked with EEZ |
| Code | `crates/eez-node`, `crates/eez-composer` |
| Verified at | `114b0c7`; source review only, no node build, deployment or test run |
| Related | [L2 architecture](../architecture.md), [proving and settlement](proving-and-settlement.md), [reading order](../overview.md#from-scratch) |

We will follow the **same three transactions**, not repeatedly invent new unrelated examples.

## Initial state at L2 block 100

Ignore gas fees for the arithmetic. In real execution the engine checks gas, increments nonces and accounts for fees.

| Account | Balance | Nonce |
|---|---:|---:|
| Alice | 100 ETH | 5 |
| Bob | 50 ETH | 2 |
| Charlie | 20 ETH | 0 |

```text
L2 node                          L1 registry
┌─────────────────────────┐      ┌────────────────────────┐
│ State database          │      │ Accepted root = H100   │
│ Alice   100 ETH / n5    │      │                        │
│ Bob      50 ETH / n2    │      │ Does not store every   │
│ Charlie  20 ETH / n0    │      │ L2 account balance     │
└────────────┬────────────┘      └──────────────▲─────────┘
             │ compute state root S100          │ stored commitment
             ▼                                  │
┌─────────────────────────┐                     │
│ L2 block 100 header     │─────────────────────┘
│ stateRoot = S100        │  hash(header) = H100
│ parentHash = H99        │
└─────────────────────────┘
```

**S100 is an EVM state root. H100 is the block header hash.** In this HydrationX profile, Core's accepted commitment is an L2 block hash (or a canonical prefix-block hash), not simply the bare state root. The header includes the state root and other commitments.

## Step 1: the wallet signs the transaction

Alice wants to send Bob 10 ETH. Conceptually the signed transaction looks like this (illustrative decoded fields):

```json
{
  "chainId": 424242,
  "to": "Bob",
  "value": "10 ETH",
  "nonce": 5,
  "feeFields": "...",
  "signature": "0x..."
}
```

The sender is recovered from the signature. The wire is the raw signed Ethereum-transaction encoding, not this JSON object.

```text
Alice's wallet             RPC endpoint             Reth Mempool
      │                         │                         │
      ├─ eth_sendRawTransaction ►                         │
      │   (signed bytes)        ├─ validate / admit ─────►│
      │◄──── tx hash ───────────┤                         │
      │                         │                         │
      │                         │             pending TX1 │
```

Preliminary checks cover encoding, user signature, chain ID, nonce, funds, gas and admission/replacement policy. Receiving a transaction hash does **not** mean it was executed.

## Step 2: Sequencer selects and orders transactions

The mempool receives these signed user instructions:

```text
Mempool (pending)
┌─────────────────────────────────────────────┐
│ TX1 Alice   → Bob       10 ETH  nonce 5     │
│ TX2 Bob     → Charlie    5 ETH  nonce 2     │
│ TX3 Charlie → Alice      2 ETH  nonce 0     │
└──────────────────────┬──────────────────────┘
                       │ eligible candidates
                       ▼
              ┌──────────────────┐
              │ Sequencer        │
              │ Select and order │
              └────────┬─────────┘
                       │ payload: TX1, TX2, TX3
                       │ parent + block context
                       ▼
              ┌──────────────────┐      ┌────────────────┐
              │ EVM engine       │◄────►│ State DB       │
              │ Execute payload  │      │ S100 + updates │
              └────────┬─────────┘      └────────────────┘
                       │ executed block, receipts, S101, H101
                       ▼
                   Block 101
```

The Sequencer is responsible for selection and ordering. The EVM engine is responsible for deterministic execution. The Sequencer invokes the engine — the two roles are part of the producer node, not two mandatory network servers.

Conceptually:

```python
state = load_state(S100)

for tx in ordered_transactions:
    validate(tx, state, context)
    execute(tx, state, context)

S101 = commit_state(state)
H101 = hash_header(state_root=S101, parent_hash=H100, ...)
```

| State after | Alice | Bob | Charlie |
|---|---:|---:|---:|
| Initial | 100 | 50 | 20 |
| TX1 Alice → Bob 10 | 90 | 60 | 20 |
| TX2 Bob → Charlie 5 | 90 | 55 | 25 |
| TX3 Charlie → Alice 2 | 92 | 55 | 23 |

Here the resulting nonces are Alice 6, Bob 3 and Charlie 1. Alice may already see a receipt from the local node. This is local execution, not L1 acceptance.

## Step 3: generate what the signer actually needs

During execution the node observes the pre-state data accessed by the EVM.

```text
                 Sequencer
                    │ ordered txs
                    ▼
              ┌─────────────┐
              │ EVM engine  │◄──────────► Full State DB
              └──────┬──────┘             accounts
                     │                    storage
           ┌─────────┴─────────┐          bytecode
           │                   │          authenticated trie
           ▼                   ▼               │
     Executed block       Accessed keys        │
     txs, receipts,        read/write set      │
     header S101, H101         │               │
           │                   └─────┬─────────┘
           │                         ▼
           │                ┌─────────────────┐
           │                │ Witness builder │
           │                │ collect prestate│
           │                │ + trie paths    │
           │                └────────┬────────┘
           │                         │
           │                         ▼
           │                ExecutionWitness
           │                (DATA, not service)
           │                         │
           └───────────────┬─────────┘
                           ▼
                        Composer
```

The engine result tells us what happened. The witness tells a separate verifier what it needs to reproduce what happened. In the actual profile, the Composer streams the block RLP and authenticated witness together.

## Step 4: Composer builds a batch for settlement

The Composer collects an eligible range of unsettled L2 blocks, chooses the settlement context, builds the EEZ entries and encodes the replay blob data. For a cross-chain transaction it also performs the coordinated simulation ([cross-chain execution](cross-chain.md)).

```text
       Sequencer output                Witness input
  ┌──────────────────────┐      ┌─────────────────────────┐
  │ Blocks 101…N         │      │ Per-block pre-state trie│
  │ Ordered signed txs   │      │ Code, keys, headers     │
  │ Header roots         │      │                         │
  └──────────┬───────────┘      └────────────┬────────────┘
             │                               │
             └───────────────┬───────────────┘
                             ▼
                  ┌──────────────────────┐
L1 chain context ─► Composer             │
                  │ Select Sync window   │
                  │ Build root updates   │
                  │ Encode entries/blobs │
                  └──────────┬───────────┘
                             │
                             ▼
              ProveStream request to Signer
              ├── ordered block RLP + witness
              ├── settlement ABI
              ├── physical blobs
              └── L1 context
```

For teaching, assume our block 101 is the endpoint of the eligible window. Real settlement windows can cover multiple blocks and use permitted Sync boundaries. The root-update structure includes the following fields:

```text
RootUpdate:
  rollupId:     1           symbolic registered identity
  etherDelta:   0           protocol ETH accounting
  currentRoot:  H100
  newRoot:      H101
```

A batch contains more than a new root: ordered mutable entries, static entries, proof-system descriptors, proofs, blob indexing and context carriers. Cross-chain entries can commit call/return observations and independently derived prefix-block commitments.

The Composer does **not** simply send "the new state" to the signer, and it does not send the whole state database.

---
