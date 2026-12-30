# L1 bridge design: HydrationX ↔ Ethereum

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft |
| Audience | Bridge, protocol and security reviewers |
| Code | `bridge/src/ntt/`, `eez-core-protocol/` |
| Related | [Specification](spec.md) (the implemented NTT + EEZTransceiver contract), [circuit breaker](circuit-breaker.md), [L1 remote accounts](../accounts/l1-execution.md) |

Native ETH and ERC-20 custody between Ethereum and HydrationX.

## 1. Overview: two asset paths, one EEZ transport

The bridge moves value between Ethereum, where real assets are held, and HydrationX, where users hold native ETH balances or issued ERC-20 representations. EEZ supplies matched cross-chain execution; it is not itself a universal ERC-20 custody manager.

Our recommended design is to retain the existing EEZ native ETH accounting, replace the **reference** ERC-20 bridge with per-asset NTT managers connected through an EEZ transceiver, and enforce a common reserve egress policy at the two mandatory exit boundaries.

```text
ETHEREUM L1 — custody
────────────────────────────────────────────────────────────────────────────────────────

┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ EEZ.sol (existing)                     │    │ Per-asset NTT managers (proposed)      │
│ Actual native ETH reserve              │    │ USDT  |  USDC  |  WETH                 │
│ etherBalance per rollup                │    │ Separate original-token custody        │
└────────────────────────────────────────┘    └────────────────────────────────────────┘
                     ▲                                             ▲
                     │  Native funding / payout                    │
                     │                                             │
                     │   EEZ matched settlement                    │ Lock / release
                     │                                             │
═════════════════════╪═════════════════════════════════════════════╪════════════════════
HYDRATIONX L2        │                                             │
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ EEZL2 + SYSTEM_ADDRESS                 │    │ EEZTransceiver + NttManager            │
│ Native accounting                      │    │ Mint / burn                            │
│ Proposed CB interception on exit       │    │ Proposed mandatory adapter CB          │
└────────────────────┬───────────────────┘    └────────────────────┬───────────────────┘
                     ▲                                             ▲
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ Native account balance                 │    │ hUSDT / hUSDC / hWETH                  │
│ Standard native value                  │    │ Standard ERC-20 interface              │
└────────────────────────────────────────┘    └────────────────────────────────────────┘

Deposit ↓    Withdrawal ↑    Shared CB checks outgoing reserve movements.
```

| Path | What exists in the reviewed baseline | What we need to implement |
|---|---|---|
| Native ETH | EEZ Core, EEZL2, native system accounting, cross-chain proxy | Native CB interception; retain existing custody |
| ERC-20 reference | Test/periphery Bridge, wrapped tokens and EEZ-specific variants | Do not use reference contracts as production custody |
| ERC-20 production proposal | Upstream NTT manager and transceiver abstraction exist externally | Select audited manager revision, implement EEZTransceiver, token compatibility, registry, atomic completion and CB |
| Verification | Configurable EEZ proof system; reviewed HydrationX signature profile | Harden deployment, pin configuration, review trust assumptions and test all bridge flows |

**Status terminology:** existing means present in the previously reviewed snapshot, not automatically audited or production-deployed. The baseline is HydrationX `114b0c7` with EEZ Core `84a5b520…`. The current public EEZ and NTT documentation was checked for the audit/transport discussion; the exact HydrationX commit could not be reopened in this session. No code was changed, compiled or audited in this document.

## 2. Native ETH — existing EEZ path

### 2.1 Architecture

Native ETH is already supported by EEZ. It is the EVM's native currency, not an ERC-20 token, so it does not need an NTT manager.

```text
┌────────────────────────────────────────────────────────────────────┐
│ ETHEREUM L1: EEZ Core (EEZ.sol)                                    │
│ Holds actual ETH; tracks etherBalance per rollup                   │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   │ lock / release actual ETH
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ EEZ settlement                                                     │
│ Authenticated cross-chain entries                                  │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   │ cross-chain execution
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ HYDRATIONX L2: EEZL2                                               │
│ Protocol delivery / native accounting                              │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ SYSTEM_ADDRESS / execution engine                                  │
│ Native balance changes in L2 state                                 │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ L2 account state                                                   │
│ Alice: 3 ETH  |  Bob: 2 ETH                                        │
└────────────────────────────────────────────────────────────────────┘

Deposit: L1 lock → L2 credit. Withdrawal: L2 burn → L1 release.
```

Actual ETH is held on Ethereum; HydrationX has a separate native balance ledger. The two sides are maintained by EEZ's funding and settlement rules.

Economically this is **lock/issue on ingress and burn/release on egress**. Ethereum itself does not mint or burn ETH as part of this rollup accounting. Unlike per-asset NTT managers, Core holds shared native ETH custody, with an accounted reserve for each rollup.

### 2.2 Deposit: Ethereum → HydrationX

```text
       Alice (L1)               EEZ Core             EEZ settlement             L2 state
            │                       │                       │                       │
            ├─── deposit 1 ETH ────►│                       │                       │
            │                       │ Lock ETH; credit      │                       │
            │                       │ rollup reserve        │                       │
            │                       ├─── Deposit entry ────►│                       │
            │                       │                       │ Derive matching       │
            │                       │                       │ system funding        │
            │                       │                       │ Credit Alice +1 ETH   │
            │                       │                       ├──────────────────────►│
            │                       │                       │                       │ Native balance
            │                       │                       │                       │ increases
            │                       │                       │                       │
```

This diagram represents the successfully settled effects. Actual preparation can occur before L1 inclusion. The system transaction and execution table deliver native value in the chosen L2 context. The L1 reserve increases by the matched funding amount. Merely sending ETH to a random address on L1 does not credit a rollup balance.

### 2.3 Withdrawal: HydrationX → Ethereum

```text
Phase A — candidate withdrawal on HydrationX
────────────────────────────────────────────
       Alice (L2)            CrossChainProxy              EEZL2              SYSTEM_ADDRESS
            │                       │                       │                       │
            │ Withdraw 1 ETH to L1  │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Cross-chain call +    │                       │
            │                       │ value                 │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       ├─ Value-bearing CALL ─►│
            │                       │                       │                       │ Native burn /
            │                       │                       │                       │ accounting gate
            │                       │                       │◄─ Allow or revert ────┤
            │                       │◄─ Candidate result ───┤                       │
            │◄─ Tentative result ───┤                       │                       │
            │                       │                       │                       │

Phase B — verification and actual Ethereum settlement
─────────────────────────────────────────────────────
        Composer              Proof signer            EEZ Core (L1)          Recipient (L1)
            │                       │                       │                       │
            ├─ Proposal + witness ─►│                       │                       │
            │                       │ Replay and verify     │                       │
            │◄ Verified signature ──┤                       │                       │
            │ Post signed           │                       │                       │
            │ settlement            │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │                       │ Debit rollup reserve  │
            │                       │                       │ by 1 ETH              │
            │                       │                       ├─── Release 1 ETH ────►│
            │                       │ Canonical L1 receipt  │                       │
            │◄──────────────────────┼───────────────────────┤                       │
            │                       │                       │                       │
```

In the pinned EEZ code, `EEZL2.executeCrossChainCall` sends the outgoing `msg.value` to `SYSTEM_ADDRESS` (`0xfffffffffffffffffffffffffffffffffffffffe`). The native engine's system-balance cleanup removes the temporary balance. The corresponding successful settlement releases actual ETH from the rollup's L1 `etherBalance`.

The proposed circuit breaker runs during the existing value call, before the protected exit can commit. If the check fails, the burn call fails and the matching payout must not settle. The proof signer independently replays the L2 rule.

**Important:** a transfer to the system address is not on its own a supply burn proof. Native system transaction funding and cleanup rules complete the accounting. A nonqualifying transfer to that address by an unrelated account is not a legitimate egress and should not consume withdrawal budget.

#### Where are the Sequencer, Composer, Witness and Proof Signer?

The previous contract diagram shows the value path. This sequence shows how that path is prepared and becomes canonical:

```text
Phase A — off-chain composition and execution
─────────────────────────────────────────────
        Composer             Sequencer / EVM             Witness
            │                       │                       │
            ├── Build candidate ───►│                       │
            │ Remote call           │                       │
            │ encountered           │                       │
            │◄──────────────────────┤                       │
            │ Simulate using L1     │                       │
            │ context               │                       │
            │ Prepared call table   │                       │
            ├──────────────────────►│                       │
            │                       │ Execute candidate     │
            │                       ├─ Accessed pre-state ─►│
            │ Block, roots,         │                       │
            │ receipts              │                       │
            │◄──────────────────────┤                       │
            │◄──────────────────────┼──── Replay data ──────┤
            │                       │                       │

Phase B — verify, post and derive
─────────────────────────────────
        Composer              Proof signer            EEZ Core (L1)              Deriver
            │                       │                       │                       │
            ├─ Proposal + witness ─►│                       │                       │
            │                       │ Replay and check      │                       │
            │                       │ settlement            │                       │
            │ Verified signatures   │                       │                       │
            │◄──────────────────────┤                       │                       │
            │ Post + signatures +   │                       │                       │
            │ data                  │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │                       │ Execute and check     │
            │                       │                       │ actual calls          │
            │                       │                       ├─ Canonical L1 data ──►│
            │                       │                       │                       │ Derive accepted L2
            │                       │                       │                       │ state
            │                       │                       │                       │
```

This is a logical description of the pinned flow, not a literal Rust stack or exact timing. Local candidate execution is speculative. Ethereum does not re-execute all L2 transactions; it validates the attestation and actual settlement calls/entry consistency.

#### What the native system operations do

| Element | Responsibility |
|---|---|
| `0x45` | Native system transaction for EEZ operations, including execution-table loading or inbound delivery as applicable |
| `0x46` | Native L1 history system transaction |
| `SYSTEM_ADDRESS` | Reserved system sender and destination of the qualifying outbound native burn call |
| `eez-evm` balance cleanup | Removes temporary system balance according to block/group execution rules |

The proposed precompile must intercept the qualifying direct non-static value call **to** SYSTEM_ADDRESS from the configured EEZL2, not blindly reject all system address activity or interfere with native transactions originating from it.

### 2.4 Native ETH accounting

Ignoring fees, pending settlement and system balances:

| Operation | L1 rollup reserve | Total native L2 balances | Alice L2 |
|---|---:|---:|---:|
| Initial | 100 ETH | 100 ETH | 3 ETH |
| Deposit 2 ETH | 102 ETH | 102 ETH | 5 ETH |
| Transfer 1 ETH to Bob on L2 | 102 ETH | 102 ETH | 4 ETH |
| Withdraw 2 ETH | 100 ETH | 100 ETH | 2 ETH |

The L2 transfer does not change backing or consume egress budget. The withdrawal consumes 2 ETH of gross native egress (valued according to the agreed CB policy).

Production accounting must reconcile actual accepted roots and reserve deltas, including fees, temporary system balances, funding and pending or partially consumed entries. Candidate state is not final until matching settlement and derivation.

#### One withdrawal: which ledgers change?

```text
┌─────────────────────────────┐   ┌─────────────────────────────┐   ┌─────────────────────────────┐
│ BEFORE                      │   │ CANDIDATE                   │   │ IF SETTLED                  │
│ Alice L2: 3 ETH             │   │ Alice L2: 2 ETH             │   │ Alice L2: 2 ETH             │
│ L1 rollup reserve: 100 ETH  │   │ Proposed reserve: 99 ETH    │   │ L1 rollup reserve: 99 ETH   │
│ L1 recipient: 0 ETH         │   │ Proposed recipient: 1 ETH   │   │ L1 recipient: 1 ETH         │
└─────────────────────────────┘   └─────────────────────────────┘   └─────────────────────────────┘

If settlement fails: no accepted burn or Ethereum payout.
Retain the previously accepted state.
```

If the gate rejects the outbound value, the value transfer and corresponding risk change revert with their execution frame. A later unsuccessful settlement may require the candidate to be replaced or reconciled. The rollup reserve remains the economic backing, subject to all validated system inflow/outflow and fees.

### 2.5 ETH vs WETH vs personal Ethereum ETH

```text
          NATIVE ETH                     WETH / hWETH                  PERSONAL L1 ETH
┌───────────────────────────┐   ┌───────────────────────────┐   ┌───────────────────────────┐
│ Rollup native balance     │   │ ERC-20 contract balance   │   │ Alice Ethereum balance    │
└─────────────┬─────────────┘   └─────────────┬─────────────┘   └─────────────┬─────────────┘
              │                               │                               │
              ▼                               ▼                               ▼
┌───────────────────────────┐   ┌───────────────────────────┐   ┌───────────────────────────┐
│ EEZL2 + native gate       │   │ NTT manager + token gate  │   │ Authorized remote wallet  │
└─────────────┬─────────────┘   └─────────────┬─────────────┘   └─────────────┬─────────────┘
              │                               │                               │
              ▼                               ▼                               ▼
┌───────────────────────────┐   ┌───────────────────────────┐   ┌───────────────────────────┐
│ EEZ Core reserve          │   │ Per-asset L1 custody      │   │ Alice-owned ETH           │
└───────────────────────────┘   └───────────────────────────┘   └───────────────────────────┘
```

These are distinct accounting and authorization paths. Wrapping ETH to WETH changes it into ERC-20 form; it then belongs to the asset-management model if held through protected L1 custody. An EIP-7702 wallet may spend native ETH owned by the user on Ethereum without withdrawing from the rollup.

### 2.6 Interfaces

| Component | Purpose | Status |
|---|---|---|
| `EEZ.sol` (L1) | Registry, per-rollup ETH accounting, settlement and actual value release | Existing |
| `EEZL2.sol` | L2 execution-table and cross-chain value handling | Existing |
| `CrossChainProxy` | Remote identity and invocation, including native value | Existing |
| `SYSTEM_ADDRESS` | Native system accounting/burn boundary | Existing address and path |
| Native egress precompile | Validate qualifying call, apply shared CB, allow/revert | Proposed |
| `eez-evm` | L2 native execution and system balance cleanup | Existing; proposed precompile registration |

No new L1 Native ETH vault or ERC-20 asset manager is needed for this route. Preserve the pinned Core contracts where possible and install the proposed rule in the L2 engine, not Ethereum's EVM.

## 3. ERC-20 — existing reference Bridge.sol

### 3.1 What the reference implementation demonstrates

Unlike native ETH, original ERC-20 tokens are contract balances: EEZ Core cannot issue or release a token by updating `etherBalance`. The reference periphery demonstrates a separate contract accounting layer on top of EEZ.

The earlier reviewed baseline contains the generic `Bridge.sol`, wrapped-token implementations and EEZ-specific bridge/token behavior. A reference bridge instance handles token custody and a mapping from canonical origin identity to representation. It can lock original tokens, mint a corresponding wrapper, burn that wrapper on redemption and release originals. That is a demonstration of the accounting pattern, not an approved production bridge, an asset registry for our entire protocol, or a separate vault per asset by default.

```text
ETHEREUM L1 — original ERC-20 reserves
────────────────────────────────────────────────────────────────────────────────────────

┌────────────────────────┐     ┌────────────────────────┐     ┌────────────────────────┐
│ Original USDT          │     │ Original USDC          │     │ Original WETH          │
│ ERC-20                 │     │ ERC-20                 │     │ ERC-20                 │
└────────────┬───────────┘     └────────────┬───────────┘     └────────────┬───────────┘
             ▲                              ▲                              ▲
             │                              │                              │
             └──────────────────────────────┼──────────────────────────────┘
                                            │
                                            ▼
                      ┌──────────────────────────────────────────┐
                      │ Reference Bridge (L1)                    │
                      │ Multi-token custody                      │
                      │ Origin / peer routing                    │
                      └─────────────────────┬────────────────────┘
                                            ▲
                                            │  EEZ CrossChainProxy
                                            │  Matched remote call
════════════════════════════════════════════╪═══════════════════════════════════════════
HYDRATIONX L2                               │
                                            │
                                            ▼
                      ┌──────────────────────────────────────────┐
                      │ Reference Bridge (L2)                    │
                      │ Origin → wrapper mapping                 │
                      │ Controlled mint / burn                   │
                      └─────────────────────┬────────────────────┘
                                            │
                                            │
             ┌──────────────────────────────┼──────────────────────────────┐
             │                              │                              │
             ▼                              ▼                              ▼
┌────────────────────────┐     ┌────────────────────────┐     ┌────────────────────────┐
│ wUSDT                  │     │ wUSDC                  │     │ wWETH                  │
│ L2 representation      │     │ L2 representation      │     │ L2 representation      │
└────────────────────────┘     └────────────────────────┘     └────────────────────────┘

Deposit: lock L1 original → issue wrapper on L2.
Redemption: burn L2 wrapper → release L1 original.
```

A token address on L2 does not have to equal the original L1 address. The bridge must know the canonical origin (chain/routing identity + original token address) and the associated wrapper. The L2 wrapper has its own token balances, supply and mint/burn authority. `EEZToken` / EEZ-aware periphery behavior illustrates how remote addresses may need translation in a synchronous execution environment; it is not a production-ready token dependency.

### 3.2 Deposit: lock original USDT and mint the representation

Assume Alice has 1,000 USDT on Ethereum, has authorized the L1 bridge to spend it, and wants the representation on HydrationX. The following charts describe logical contract responsibilities and the resulting matched execution, **not exact function signatures** or unrelated RPCs. Existing reference details come from the earlier repository review; verify actual ABI and route initialization against the pin.

**Phase A — source custody (Ethereum)**

```text
       Alice (L1)              USDT token            L1 ref. Bridge             EEZ proxy
            │                       │                       │                       │
            │ Approve bridge: 1000  │                       │                       │
            ├──────────────────────►│                       │                       │
            │◄───── Success ────────┤                       │                       │
            │ Deposit 1000 for      │                       │                       │
            │ Alice on L2           │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │ transferFrom Alice to │                       │
            │                       │ bridge                │                       │
            │                       │◄──────────────────────┤                       │
            │                       │ Actual amount         │                       │
            │                       │ received              │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       │ Lock original tokens  │
            │                       │                       │ Remote mint request   │
            │                       │                       ├──────────────────────►│
            │                       │                       │                       │
```

**Phase B — destination execution (HydrationX)**

```text
          EEZL2              L2 source proxy         L2 ref. Bridge           Wrapped USDT
            │                       │                       │                       │
            │ Deliver matched call  │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       ├──── Mint request ────►│                       │
            │                       │                       │ Authenticate peer;    │
            │                       │                       │ resolve origin        │
            │                       │                       │ identity and wrapper  │
            │                       │                       ├─ Mint 1000 to Alice ─►│
            │                       │                       │◄────── Result ────────┤
            │                       │◄────── Result ────────┤                       │
            │◄── Matched result ────┤                       │                       │
            │                       │                       │                       │
```

The two phases show the intended settled call effects. The Composer can prepare the L2 execution table before actual Ethereum execution, and the proof signer checks replay and the planned settlement. The token approval may be a separate L1 transaction; it is not magically granted by EEZ.

### 3.3 Withdrawal: burn the wrapper and release original USDT

**Phase A — candidate withdrawal (HydrationX)**

```text
       Alice (L2)             Wrapped USDT           L2 ref. Bridge             EEZ proxy
            │                       │                       │                       │
            │ Redeem 300 for L1     │                       │                       │
            │ Alice                 │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │ Burn 300 wrapper      │                       │
            │                       │ (authorized)          │                       │
            │                       │◄──────────────────────┤                       │
            │                       ├──── Burn result ─────►│                       │
            │                       │                       │ Resolve original      │
            │                       │                       │ token and destination │
            │                       │                       │ Remote release        │
            │                       │                       │ request               │
            │                       │                       ├──────────────────────►│
            │                       │                       │                       │
```

**Phase B — matched Ethereum execution (after verification)**

```text
        EEZ Core             L1 source proxy         L1 ref. Bridge            USDT token
            │                       │                       │                       │
            │ Actual matched call   │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       ├── Release request ───►│                       │
            │                       │                       │ Authenticate source   │
            │                       │                       │ and asset route       │
            │                       │                       │ Transfer 300 to Alice │
            │                       │                       ├──────────────────────►│
            │                       │                       │◄────── Result ────────┤
            │                       │◄────── Result ────────┤                       │
            │◄── Matched result ────┤                       │                       │
            │                       │                       │                       │
```

For standard tokens, successful settled redemption reduces both the L1 reserve and issued L2 supply by 300 units. A wrapper burn without valid matching custody release is not a successful redemption. The reference bridge does not supply our new global USD CB, production-grade per-asset isolation or production audit coverage.

### 3.4 Why not deploy the reference Bridge.sol as-is?

| Dimension | Reference Bridge.sol | Proposed NTT + EEZ |
|---|---|---|
| Custody | Generic bridge may hold several original tokens | One L1 manager per asset; independent custody boundary |
| Representation | Bridge-created/managed wrappers | Explicit paired manager and configured compatible token |
| Transport | EEZ native remote calls | Same EEZ transport behind NTT transceiver API |
| Replay/peer policy | Reference code exercises protocol flows; verify its actual checks | Reuse NTT's manager peer, message identity, attestation and rate-limit logic; custom adapter separately secured |
| Synchronous semantics | Reference demonstrates EEZ integration | Need ensure NTT never reports queued or partial delivery as success |
| Deployment | Fewer instances, simple generic flow | More contracts, peer mappings, upgrades and role configuration |
| Blast radius | Multi-asset custody can concentrate exposure | Isolated managers reduce per-asset failure impact if admin/upgrade authority is isolated too |
| Audit status | EEZ upstream marks periphery examples out of protocol audit scope | Published historical NTT EVM audits; select exact reviewed commit and audit custom integration |
| CB | Not our proposed reserve breaker | Mandatory adapter gate for every protected egress |

**Pros of the reference model:** small conceptual surface; demonstrates token operations with native EEZ calls; useful test fixture to learn cross-chain address semantics.

**Cons:** shared custody/admin failures can affect many assets, no basis for treating the test periphery as a production bridge, and we would own the complete production hardening burden.

**Pros of NTT:** reuse a mature architectural split between custody/issuance and transport; per-asset manager boundaries; existing token and peer accounting, rate limits and public review history.

**Cons:** more deployment/configuration; NTT's async queue semantics may require adaptation; custom EEZ authenticity and synchronous completion are new security-critical code. NTT audit history does not remove that work.

## 4. ERC-20 — proposed NTT + EEZ bridge

### 4.1 Architecture

Ethereum is the custody hub. HydrationX is a spoke that uses ERC-20 representations of assets held on Ethereum. The proposal is to reuse Wormhole's **Native Token Transfers (NTT)** manager architecture, replacing the transport for this route with an EEZ-specific transceiver.

```text
ETHEREUM L1 — custody hub (original assets)

┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ USDT token contract      │      │ USDC token contract      │      │ WETH token contract      │
│ Original ERC-20          │      │ Original ERC-20          │      │ Original ERC-20          │
└──────────────────────────┘      └──────────────────────────┘      └──────────────────────────┘
              ▲                                 ▲                                 ▲
              │                                 │                                 │
              ▼                                 ▼                                 ▼
┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ L1 NTT manager           │      │ L1 NTT manager           │      │ L1 NTT manager           │
│ Lock / release USDT      │      │ Lock / release USDC      │      │ Lock / release WETH      │
└──────────────────────────┘      └──────────────────────────┘      └──────────────────────────┘
              ▲                                 ▲                                 ▲
══════════════╪═════════════════════════════════╪═════════════════════════════════╪═════════════
EEZ           │                                 │                                 │
              ▼                                 ▼                                 ▼
┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ EEZTransceiver pair      │      │ EEZTransceiver pair      │      │ EEZTransceiver pair      │
│ CrossChainProxy          │      │ CrossChainProxy          │      │ CrossChainProxy          │
└──────────────────────────┘      └──────────────────────────┘      └──────────────────────────┘
              ▲                                 ▲                                 ▲
              │                                 │                                 │
══════════════╪═════════════════════════════════╪═════════════════════════════════╪═════════════
HYDRATIONX    │                                 │  CB on reserve egress           │
              ▼                                 ▼                                 ▼
┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ L2 NTT manager           │      │ L2 NTT manager           │      │ L2 NTT manager           │
│ Mint / burn hUSDT        │      │ Mint / burn hUSDC        │      │ Mint / burn hWETH        │
└──────────────────────────┘      └──────────────────────────┘      └──────────────────────────┘
              ▲                                 ▲                                 ▲
              │                                 │                                 │
              ▼                                 ▼                                 ▼
┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ hUSDT token              │      │ hUSDC token              │      │ hWETH token              │
│ Standard ERC-20          │      │ Standard ERC-20          │      │ Standard ERC-20          │
└──────────────────────────┘      └──────────────────────────┘      └──────────────────────────┘

Deposit: top → bottom (lock → mint).
Withdrawal: bottom → top (burn → CB → release).
```

- **L1:** each NTT manager holds one original token in locking mode.
- **L2:** each corresponding manager controls minting and burning of its token.
- **EEZ:** provides synchronous remote execution, not token custody or asset identification.
- **Circuit breaker:** authorizes protected L2→L1 exits before the transport sends a release instruction.

The NTT-based custody design and EEZ transceiver are proposed integrations, not functionality already deployed in HydrationX. Native ETH is handled separately by EEZ Core, not by NTT.

### 4.2 Why NTT instead of the reference Bridge.sol?

The EEZ reference bridge implements generic lock/mint and burn/release transfers and maps original token identities to wrapped representations. Its periphery is a test/reference implementation, not a production bridge.

Wormhole NTT gives us an established single-token manager, peer authentication, transport abstraction, replay protection and token rate limiting. We should reuse as much of the pinned, reviewed implementation as possible.

```text
Single multi-asset custody domain
─────────────────────────────────
┌──────────────────────────────────────────────────────────┐
│ Bridge: USDT / USDC / WETH                               │
│ One contract / one custody domain                        │
└─────────────────────────────┬────────────────────────────┘
                              │
                              │ deployment or admin failure
                              ▼
┌──────────────────────────────────────────────────────────┐
│ All reserves potentially exposed                         │
└──────────────────────────────────────────────────────────┘

Separate per-asset custody domains
──────────────────────────────────
┌──────────────────────────┐   ┌──────────────────────────┐   ┌──────────────────────────┐
│ USDT manager             │   │ USDC manager             │   │ WETH manager             │
│ USDT only                │   │ USDC only                │   │ WETH only                │
└─────────────┬────────────┘   └─────────────┬────────────┘   └─────────────┬────────────┘
              │                              │                              │
              └──────────────────────────────┼──────────────────────────────┘
                                             │
                                             ▼
                    ┌────────────────────────────────────────────────┐
                    │ Shared transport + circuit breaker             │
                    │ Shared risk, not pooled custody                │
                    └────────────────────────────────────────────────┘
```

Per-asset instances reduce the blast radius of ownership or deployment mistakes **if permissions, upgrades and custody are isolated**. Identical vulnerable implementations or shared privileged keys can still affect all assets. Upstream NTT audit coverage does not automatically cover our transport or token changes.

### 4.3 Asset identity and custody accounting

The L2 token address does not need to equal the L1 token address. Each asset has an explicit mapping.

```text
┌──────────────────────────────────────────────────────────────────────┐
│ Asset registry — logical data model                                  │
│ Canonical origin: Ethereum + original USDT address                   │
│ L1 custody: USDT NTT manager                                         │
│ L2 representation: hUSDT token address                               │
│ L2 manager: hUSDT NTT manager                                        │
│ L2 adapter: authorized EEZTransceiver                                │
│ Token / wire decimals, route ID, price feed, CB asset ID             │
└──────────────────────────────────────────────────────────────────────┘
```

NTT peer IDs, EVM chain IDs and EEZ routing IDs are separate namespaces. The adapter must map them explicitly, not assume equality (EEZ's Ethereum routing ID is zero).

#### Example: 1,000 USDT deposit and 300 USDT withdrawal

| Settled operation | L1 USDT reserve | L2 hUSDT supply |
|---|---:|---:|
| Initial | 10,000 | 10,000 |
| Lock 1,000, mint 1,000 | 11,000 | 11,000 |
| L2 DEX transfer | 11,000 | 11,000 |
| Burn 300, release 300 | 10,700 | 10,700 |

For a simple 1:1 hub/spoke, reserves must cover outstanding redeemable supply. If asynchronous routes are supported, also reconcile pending deposits and burned-but-not-yet-released claims. The same liability must not be counted twice. Fee-on-transfer and rebasing tokens require separate accounting rules; exclude initially unless supported correctly.

#### What is the actual L1 reserve vs L2 representation?

```text
ETHEREUM — original token and custody
─────────────────────────────────────
┌─────────────────────────────────────┐   ┌─────────────────────────────────────┐
│ USDT token contract                 │   │ USDT NTT manager                    │
│ balances[manager] = 10000           │   │ token = original USDT               │
│ balances[Alice] = 1000              │   │ mode = LOCKING                      │
└─────────────────────────────────────┘   │ peer = L2 manager                   │
                                          └─────────────────────────────────────┘

HYDRATIONX — representation and issuance
────────────────────────────────────────
┌─────────────────────────────────────┐   ┌─────────────────────────────────────┐
│ hUSDT token contract                │   │ hUSDT NTT manager                   │
│ totalSupply = 10000                 │   │ token = hUSDT                       │
│ balances[Alice] = 0                 │   │ mode = BURNING                      │
│ balances[Bob] = 10000               │   │ peer = L1 manager                   │
└─────────────────────────────────────┘   └─────────────────────────────────────┘

L1 manager  <──── EEZ authenticated route ────>  L2 manager
```

The reserves are normal L1 ERC-20 balances of the custody manager. The manager does not hold a separate internal ledger of every L2 user's token balance; L2 token storage tracks those claims. The representation has its own address, decimals and totalSupply. The pairing of managers and authorized token issuance is what makes that economic claim meaningful.

For asynchronous routes, reconcile the amount in transit as its own liability:

```text
Deposit 1000 USDT
─────────────────
┌────────────────────────────────────┐   ┌────────────────────────────────────┐
│ 1. L1 lock                         │   │ 2. L2 mint                         │
│ Reserve +1000                      │   │ Supply +1000                       │
│ Pending deposit +1000              │   │ Pending deposit -1000              │
└────────────────────────────────────┘   └────────────────────────────────────┘

Withdrawal 300 hUSDT
────────────────────
┌────────────────────────────────────┐   ┌────────────────────────────────────┐
│ 1. L2 burn                         │   │ 2. L1 release                      │
│ Supply -300                        │   │ Reserve -300                       │
│ Pending withdrawal +300            │   │ Pending withdrawal -300            │
└────────────────────────────────────┘   └────────────────────────────────────┘
```

In a completed synchronous operation both steps of the relevant pair settle together. Track pending candidate/async effects separately, rather than reporting them as finalized custody.

### 4.4 EEZ as the NTT transport

```text
┌───────────────────────────────────────┐    ┌───────────────────────────────────────┐
│ Ordinary Wormhole NTT                 │    │ Proposed EEZ-based NTT                │
│ Source NttManager                     │    │ Source NttManager                     │
└───────────────────┬───────────────────┘    └───────────────────┬───────────────────┘
                    │                                            │
                    ▼                                            ▼
┌───────────────────────────────────────┐    ┌───────────────────────────────────────┐
│ Wormhole Transceiver                  │    │ EEZTransceiver                        │
└───────────────────┬───────────────────┘    │ CB for reserve egress                 │
                    │                        └───────────────────┬───────────────────┘
                    │ publish message                            │
                    ▼                                            ▼
┌───────────────────────────────────────┐    ┌───────────────────────────────────────┐
│ Guardian VAA                          │    │ CrossChainProxy                       │
└───────────────────┬───────────────────┘    └───────────────────┬───────────────────┘
                    │                                            │
                    │ relayer delivery                           │ compose / settle
                    ▼                                            ▼
┌───────────────────────────────────────┐    ┌───────────────────────────────────────┐
│ Destination Wormhole Transceiver      │    │ Destination EEZTransceiver            │
└───────────────────┬───────────────────┘    └───────────────────┬───────────────────┘
                    │                                            │
                    ▼                                            ▼
┌───────────────────────────────────────┐    ┌───────────────────────────────────────┐
│ Destination NttManager                │    │ Destination NttManager                │
│ Mint / release                        │    │ Mint / release                        │
└───────────────────────────────────────┘    └───────────────────────────────────────┘
```

For the EEZ route there is no Wormhole guardian VAA. The source proxy is authenticated through EEZ's transport and execution model; the configured proof system authorizes settlement. The baseline example uses 2-of-3 proof signers, while the NTT manager's own attestation threshold can be 1-of-1 for a single authorized EEZ transceiver. These are distinct thresholds.

#### Deposit sequence: Ethereum → HydrationX

```text
Phase A — Ethereum deposit / source contracts
─────────────────────────────────────────────
       Alice (L1)              USDT token            L1 NTT manager             L1 EEZTx
            │                       │                       │                       │
            │ Approve manager for   │                       │                       │
            │ 1000                  │                       │                       │
            ├──────────────────────►│                       │                       │
            │◄───── Success ────────┤                       │                       │
            │ Transfer 1000 to L2   │                       │                       │
            │ Alice                 │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │ transferFrom Alice to │                       │
            │                       │ manager               │                       │
            │                       │◄──────────────────────┤                       │
            │                       │ Actual amount         │                       │
            │                       │ received              │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       ├──── NTT message ─────►│
            │                       │                       │                       │ Send via proxy; EEZ
            │                       │                       │                       │ delivery
            │                       │                       │                       │

Phase B — HydrationX destination execution
──────────────────────────────────────────
          EEZL2              L2 source proxy            L2 EEZTx             L2 NTT manager
            │                       │                       │                       │
            │ Execute inbound call  │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       ├──── receive(...) ────►│                       │
            │                       │                       │ Verify source peer    │
            │                       │                       │ Deliver NTT message   │
            │                       │                       ├──────────────────────►│
            │                       │                       │                       │ Mint 1000 hUSDT to
            │                       │                       │                       │ Alice
            │                       │                       │◄──── Completion ──────┤
            │                       │◄────── Result ────────┤                       │
            │◄────── Result ────────┤                       │                       │
            │                       │                       │                       │
```

The source locks real tokens, the target manager issues representations only after authorized delivery. For a standard ERC-20 the transferred amount and amount received agree; token variants need explicit policy. Approval is an Alice→L1 manager allowance (not authorization for arbitrary EEZ callers). Initial onboarding on L1 may require a separate transaction or a supported authorized route. The synchronous path does not consume L2 reserve egress headroom on ingress.

#### What gets transported?

```text
┌────────────────────────────────────────────────────────────────┐
│ NTT message — logical fields                                   │
│ Message ID / sender                                            │
│ Transfer amount (trimmed units + decimals)                     │
│ Source token identity                                          │
│ Destination chain ID / recipient                               │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ EEZTransceiver                                                 │
│ Authenticate manager and route                                 │
│ Normalize actual base units                                    │
│ Charge CB if L2 reserve egress                                 │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ CrossChainProxy                                                │
│ Remote CALL to counterpart transceiver                         │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Destination manager                                            │
│ Peer / threshold / replay checks                               │
│ Mint or release exact amount                                   │
└────────────────────────────────────────────────────────────────┘
```

The NTT manager produces the transfer payload; the transceiver is the transport boundary. For example, a 100 USDT release with six decimals means 100,000,000 base units of USDT on the destination. The CB amount is derived from the canonical payload with the approved decimal mapping, not a second amount supplied by the app. A manager receiving the message has to validate its configured peer and must not accept arbitrary proxy callers.

#### Withdrawal sequence

```text
Phase A — candidate withdrawal on HydrationX
────────────────────────────────────────────
         Alice             L2 NttManager           L2 EEZTx           Circuit breaker          L2 proxy
           │                     │                     │                     │                     │
           │ Transfer 100 hUSDT  │                     │                     │                     │
           ├────────────────────►│                     │                     │                     │
           │                     │ Tentatively burn    │                     │                     │
           │                     │ 100                 │                     │                     │
           │                     ├─── sendMessage ────►│                     │                     │
           │                     │                     ├─ Charge USDT, 100 ─►│                     │
           │                     │                     │◄───── Allow ────────┤                     │
           │                     │                     │ Remote release call │                     │
           │                     │                     ├─────────────────────┼────────────────────►│
           │                     │                     │                     │                     │ EEZ candidate
           │                     │                     │                     │                     │ result
           │                     │                     │◄────────────────────┼─ Matching result ───┤
           │                     │◄──── Success ───────┤                     │                     │
           │ Candidate success   │                     │                     │                     │
           │◄────────────────────┤                     │                     │                     │
           │                     │                     │                     │                     │

Phase B — actual matched execution on Ethereum
──────────────────────────────────────────────
        EEZ Core             L1 source proxy            L1 EEZTx              L1 NttManager
            │                       │                       │                       │
            ├────── Execute ───────►│                       │                       │
            │                       ├──── receive(...) ────►│                       │
            │                       │                       │ Authenticate source   │
            │                       │                       │ and route             │
            │                       │                       ├────── Deliver ───────►│
            │                       │                       │                       │ Check peer, replay,
            │                       │                       │                       │ limit; release 100
            │                       │                       │◄──── Completion ──────┤
            │                       │◄────── Result ────────┤                       │
            │◄────── Result ────────┤                       │                       │
            │                       │                       │                       │
```

These are logical call/settlement sequences, not synchronous network RPCs between the chains. The Composer simulates the call tree, L2 replay is attested, and L1 executes the matching calls. See the handbook for the underlying pipeline.

The transceiver must bind the CB amount to the authoritative transfer payload after unit conversion, authenticate source and destination peers, and return success only for completed delivery.

### 4.5 Atomic NTT delivery

Standard NTT permits outbound and inbound queueing when rate limits are exceeded. That is fine for asynchronous messaging, but **a queued transfer must not be considered a completed atomic operation**.

```text
┌─────────────────────────────────────┐    ┌─────────────────────────────────────┐
│ Standard NTT                        │    │ Proposed atomic EEZ route           │
│ Send and verify                     │    │ Send and verify                     │
└──────────────────┬──────────────────┘    └──────────────────┬──────────────────┘
                   │                                          │
                   ▼                                          ▼
┌─────────────────────────────────────┐    ┌─────────────────────────────────────┐
│ Queue possible                      │    │ Mint / release in matched execution │
└──────────────────┬──────────────────┘    └──────────────────┬──────────────────┘
                   │                                          │
                   ▼                                          ▼
┌─────────────────────────────────────┐    ┌─────────────────────────────────────┐
│ Complete later                      │    │ Complete or revert                  │
└─────────────────────────────────────┘    └─────────────────────────────────────┘
```

| Requirement | Proposed behavior |
|---|---|
| Outbound cap | Require no queueing on synchronous route |
| Inbound cap | Complete immediately or revert |
| Remote authentication | Accept only expected authenticated EEZ proxy and configured peer |
| Replay | Preserve NTT message identity/replay checks |
| Nested calls | Validate manager reentrancy rules for roundtrips |
| Other transports | No alternate unchecked release path; explicitly design routing and thresholds |

Try to reuse the existing NTT manager unchanged. Only introduce an `AtomicNttManager` subclass or minimal patch if its standard interface cannot reliably guarantee immediate completion, especially for inbound queues. Do not equate an accepted attestation or successful CALL with actual release.

Combining async Wormhole and synchronous EEZ transceivers needs explicit route selection and threshold policy; standard NTT does not automatically select a transport per destination. Confirm the pinned NTT version's behavior.

#### Why the route has no rate limits or queue

**Only the source side can queue, and only before anything has committed.** The transport stays atomic: each EEZ call either completes on both sides or reverts. A queue can only split a withdrawal into two atomic steps, a request and a later release; it can never sit inside one.

- **Not on the receiving side.** In one EEZ call the source has already locked or burned. If the receiving manager queued the payout, our transceiver would return a receipt for a transfer that never happened, and that settlement is final. This is why NTT's inbound queue cannot be used on this route.
- **Not in the transport.** By the time the transceiver's `_sendMessage` runs, the manager has burned and recorded the message. A gate there, including the future circuit breaker's, can only allow or revert. It cannot defer.
- **NTT managers are therefore `NttManagerNoRateLimiting`.** They never queue, and `EEZTransceiver` refuses a manager with rate limiting at construction. NTT's upgrade check keeps `rateLimitDuration` fixed, so an upgrade cannot enable queueing later. The receiving transceiver then returns its receipt only for a message the manager executed, which means paid out ([specification §6](spec.md#6-atomic-completion)).

Limits belong one layer up, in the circuit breaker, which is bridge-agnostic and works the same if NTT is later replaced by another bridge:

```text
L2  user / app
     │ withdraw(asset, amount, mode)
     ▼
┌───────────────────────────────┐   bridge-agnostic. Holds the queue, on-chain L2 state
│ CB egress layer (vault/router)│   over limit + mode=queue  → escrow on L2, enqueue
└───────────────────────────────┘   over limit + mode=revert → revert
     │ within headroom (now, or at release time)
     ▼
┌───────────────────────────────┐   per bridge: NTT adapter or native EEZ adapter
│ bridge adapter                │
└───────────────────────────────┘
     │ NttManager.transfer / EEZL2 native withdrawal
     ▼
┌───────────────────────────────┐   atomic: paid on L1 in the same call, or revert
│ transport (EEZ)               │   allow/revert gate only; never queues
└───────────────────────────────┘
```

- A queued request holds its tokens in escrow on L2. No NTT message, burn or EEZ call exists yet, so there is nothing to keep atomic.
- A release is a fresh L2 transaction that checks headroom again and calls the bridge: an ordinary atomic withdrawal. If it fails, for example because the L1 manager is paused or the recipient is blocklisted, the request stays queued. The owner can cancel it and recover the escrow on L2.
- Composed atomic flows, such as a bridge-and-return swap, must use `mode=revert`, because the L1 side needs the funds in the same call.
- The queue is on-chain L2 state. The Composer's pending requests are in memory and do not survive a restart.
- The transport gate stays mandatory, so a direct `NttManager.transfer` cannot bypass the queue's limits: over the limit it reverts.

None of this is built yet; see [Circuit breaker](circuit-breaker.md).

### 4.6 Standard ERC-20 compatibility

```text
┌──────────────────────────────────────────────────────────┐
│ DEX / lending / vault / new app                          │
└─────────────────────────────┬────────────────────────────┘
                              │
                              │ Standard IERC20
                              ▼
┌──────────────────────────────────────────────────────────┐
│ HydrationAssetToken                                      │
│ ERC-20 balances                                          │
│ NTT-controlled mint / burn                               │
│ EEZ address semantics                                    │
└─────────────────────────────┬────────────────────────────┘
                              │
                              │ reserve egress ONLY
                              ▼
┌──────────────────────────────────────────────────────────┐
│ NttManager                                               │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ EEZTransceiver                                           │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ Circuit breaker                                          │
│ Charge registered asset                                  │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ CrossChainProxy                                          │
│ Remote call                                              │
└──────────────────────────────────────────────────────────┘
```

Apps use standard ERC-20 operations. They need no direct CB calls for local transfers. The egress gate is mandatory at the registered custody exit.

The upstream `EEZToken` in `defiMock` is a reference for address-translation behavior, not an approved production base class. Validate where EEZ-aware address semantics are needed and match the pinned NTT mint/burn ABI (including burning from the manager's own balance).

No native Rust asset ledger is necessary for this egress-only architecture.

### 4.7 Atomic swap examples

#### A. L2 USDT → Ethereum Uniswap → L2 WETH

Alice owns 1,000 hUSDT, authorizes the application router, and wants WETH back on L2. Illustrative output: 0.4 WETH.

```text
1. HYDRATIONX L2 — debit input
──────────────────────────────
┌──────────────────────────────────────────────────────────┐
│ Alice calls L2 router                                    │
│ swapAndReturn(1000, minOut)                              │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ USDT NTT manager                                         │
│ Burn 1000 hUSDT                                          │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ CB charges $1000 gross egress                            │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ EEZTransceiver / CrossChainProxy                         │
└──────────────────────────────────────────────────────────┘

2. ETHEREUM L1 — matched calls
──────────────────────────────
┌──────────────────────────────────────────────────────────┐
│ USDT NTT manager                                         │
│ Release 1000 original USDT                               │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ L1 executor calls Uniswap                                │
│ Swap 1000 USDT for 0.4 WETH                              │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ WETH NTT manager                                         │
│ Lock 0.4 original WETH                                   │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ EEZTransceiver / CrossChainProxy                         │
│ Return into HydrationX                                   │
└──────────────────────────────────────────────────────────┘

3. HYDRATIONX L2 — credit output
────────────────────────────────
┌──────────────────────────────────────────────────────────┐
│ WETH NTT manager                                         │
│ Mint 0.4 hWETH                                           │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│ Alice receives 0.4 hWETH                                 │
└──────────────────────────────────────────────────────────┘
```

The withdrawal consumes $1,000 of gross egress budget; the incoming WETH does not refund it. Required legs must complete together or revert. No manual two-step bridging by Alice, although the router still performs the lock/mint and burn/release legs. Test nested execution and actual settlement compatibility before promising this route.

#### What happens to the state and what does the signer see?

```text
Phase A — off-chain candidate and witness
─────────────────────────────────────────
     Composer front          Sequencer / EVM             Witness
            │                       │                       │
            │ Simulate signed route │                       │
            ├──────────────────────►│                       │
            │                       │ Burn + CB + remote    │
            │                       │ call                  │
            │ Remote call           │                       │
            │ encountered           │                       │
            │◄──────────────────────┤                       │
            │ Simulate L1 and       │                       │
            │ nested L2 return      │                       │
            ├─── Prepared table ───►│                       │
            │                       │ Execute burn and mint │
            │                       ├─ Accessed pre-state ─►│
            │◄─ Block and roots ────┤                       │
            │◄──────────────────────┼─── Witness inputs ────┤
            │                       │                       │

Phase B — verification and canonical settlement
───────────────────────────────────────────────
        Composer              Proof signer            EEZ Core (L1)              Deriver
            │                       │                       │                       │
            │ RLP, entries,         │                       │                       │
            │ context, witness      │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Replay L2; verify CB, │                       │
            │                       │ roots, settlement     │                       │
            │◄ Digest + signature ──┤                       │                       │
            │ Post verified         │                       │                       │
            │ proposal              │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │                       │ Release USDT; swap;   │
            │                       │                       │ lock WETH; check      │
            │                       │                       │ results               │
            │                       │                       │ Canonical L1 evidence │
            │                       │                       ├──────────────────────►│
            │                       │                       │                       │ Reconcile accepted L2
            │                       │                       │                       │ state
            │                       │                       │                       │
```

This diagram keeps the Composer, Sequencer, Witness and Signer visible. The actual contract-level call tree must be validated for the pinned EEZ entry/reentrant mechanisms. It is not three independently broadcast bridge transactions. Proof signer replay is not the same as Ethereum executing the actual Uniswap trade.

#### Roundtrip accounting (illustrative, ignoring fee/slippage)

| Ledger | Before | After successful operation |
|---|---:|---:|
| Alice hUSDT | 1,000 | 0 |
| L1 USDT reserve | 1,000,000 | 999,000 |
| L2 hUSDT supply | 1,000,000 | 999,000 |
| L1 WETH reserve | 2,000 | 2,000.4 |
| L2 hWETH supply | 2,000 | 2,000.4 |
| Alice hWETH | 0 | 0.4 |
| Global USD egress used | $0 | $1,000 |

If the required output is not delivered, for example Uniswap fails its minimum output or the destination NTT queues the returning asset, the router must propagate the failure and the matching settlement must not commit a partial operation. Gas can still be spent.

#### B. Ethereum USDT → HydrationX DEX → Ethereum WETH

```text
┌────────────────────────────────────────────────────────────┐
│ Ethereum: lock original USDT                               │
└──────────────────────────────┬─────────────────────────────┘
                               │
                               │ EEZ inbound
                               ▼
┌────────────────────────────────────────────────────────────┐
│ HydrationX: mint hUSDT                                     │
└──────────────────────────────┬─────────────────────────────┘
                               │
                               ▼
┌────────────────────────────────────────────────────────────┐
│ HydrationX DEX: swap hUSDT for hWETH                       │
└──────────────────────────────┬─────────────────────────────┘
                               │
                               ▼
┌────────────────────────────────────────────────────────────┐
│ HydrationX: burn hWETH + CB check                          │
└──────────────────────────────┬─────────────────────────────┘
                               │
                               │ EEZ outbound
                               ▼
┌────────────────────────────────────────────────────────────┐
│ Ethereum: release original WETH                            │
└────────────────────────────────────────────────────────────┘
```

Only the outgoing WETH consumes this reserve egress budget.

If Alice's assets are already on Ethereum and she wants to execute an Ethereum swap *from* HydrationX, use [L1 remote accounts](../accounts/l1-execution.md) instead of moving those assets through NTT.

### 4.8 Interfaces and ownership

| Interface / component | Responsibility | Status |
|---|---|---|
| `NttManager` | `transfer`, peer validation, attestation receipt, lock/release or mint/burn | External reusable implementation |
| `HydrationAssetToken` | `IERC20` + restricted manager mint/burn | Proposed |
| `EEZTransceiver` | NTT send/receive hooks; authenticated routing; mandatory egress CB | Proposed |
| Asset registry | Canonical token identity, route/peer mapping, decimals | Proposed data model |
| `IRiskController` | `checkAndConsume(assetId, baseUnits)` | Proposed native precompile |
| `CrossChainProxy` / EEZ | Remote execution and matched settlement | Existing |
| Atomic router | User-authorized swap-and-return orchestration | Proposed |

Existing Hydration Substrate Wormhole messaging/NTT remains asynchronous. It may share a hub custody design only when supply, reserve ownership, routes and pending liabilities are explicitly reconciled across spokes. It is not automatically part of EEZ's atomic transaction.

## 5. How bridge security is achieved: EEZ proof signers vs Wormhole Guardians

The distinction is the **transport verification backend**, not who holds the tokens. A manager still owns the original ERC-20 reserve or mint/burn authority. The transceiver authenticates a message and delivers it to its manager; it must not gain arbitrary custody privileges.

### 5.1 Ordinary NTT vs our EEZ NTT route

```text
ORDINARY WORMHOLE NTT                         PROPOSED HYDRATIONX NTT + EEZ
──────────────────────────────────────────    ──────────────────────────────────────────

┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ Source NttManager                      │    │ Source NttManager                      │
│ Lock / burn                            │    │ Lock / burn                            │
└────────────────────┬───────────────────┘    └────────────────────┬───────────────────┘
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ Wormhole Transceiver                   │    │ EEZTransceiver                         │
│ Publish source message                 │    │ CB for reserve egress                  │
└────────────────────┬───────────────────┘    └────────────────────┬───────────────────┘
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ Guardian network                       │    │ Composer + Sequencer                   │
│ Observe source message                 │    │ Prepare execution + witness            │
│ Sign VAA                               │    │ Request proof attestation              │
└────────────────────┬───────────────────┘    └────────────────────┬───────────────────┘
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ VAA / delivery                         │    │ EEZ proof signer quorum                │
│ Relay attested message                 │    │ Replay, verify, attest                 │
└────────────────────┬───────────────────┘    └────────────────────┬───────────────────┘
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ Destination transceiver                │    │ EEZ Core + matched settlement          │
│ Verify Wormhole VAA                    │    │ Verify configured proof                │
│                                        │    │ Execute actual L1 calls                │
└────────────────────┬───────────────────┘    └────────────────────┬───────────────────┘
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ Deliver verified message               │    │ Authenticated EEZ source proxy         │
│                                        │    │ Destination EEZTransceiver             │
└────────────────────┬───────────────────┘    └────────────────────┬───────────────────┘
                     │                                             │
                     ▼                                             ▼
┌────────────────────────────────────────┐    ┌────────────────────────────────────────┐
│ Destination NttManager                 │    │ Destination NttManager                 │
│ Peer / replay / rate checks            │    │ Peer / replay / rate checks            │
│ Mint or release                        │    │ Immediate mint or release              │
└────────────────────────────────────────┘    └────────────────────────────────────────┘

Asynchronous message route                    Matched EEZ execution route
```

This diagram illustrates logical security dependencies. For EEZ, the target-side invocation can be speculatively executed on L2 before L1 inclusion, while canonical acceptance depends on the matched L1 settlement and derivation. It is not a direct signer-to-transceiver RPC.

In ordinary Wormhole transport, the VAA is an attestation of the source message. The canonical Guardian threshold is 13-of-19; delegated-chain verification can introduce additional conditions. NTT independently applies its configured manager/transceiver threshold.

For the EEZ-only route, no Guardian VAA is required. The source identity must be authenticated via the configured EEZ proxy and the peer transceiver must bind the correct source rollup, source manager/adapter, destination, token and amount. The adapter is responsible for making that guarantee meaningful to the NTT destination manager. A single authorized EEZ transceiver may satisfy a 1-of-1 **NTT manager** threshold; that does not make the **EEZ proof system** a single signer.

### 5.2 What proof signers actually do

The reviewed HydrationX dev stack configured three signer services and required two matching ECDSA attestations (2-of-3). That is an example of a configured test deployment, not a required network-wide quorum, a guarantee of operator independence, or a statement about a production configuration. The proof system is configurable; the reviewed signature profile is not a mathematical ZK validity proof.

```text
        Composer              Proof Signer            EEZ Core (L1)            Destination
            │                       │                       │                       │
            │ Proposal + txs +      │                       │                       │
            │ witness + context     │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Authenticate witness, │                       │
            │                       │ replay L2, derive     │                       │
            │                       │ authorized entries    │                       │
            │ Verified digest +     │                       │                       │
            │ signature             │                       │                       │
            │◄──────────────────────┤                       │                       │
            │ Collect configured    │                       │                       │
            │ quorum                │                       │                       │
            │ Certified proposal +  │                       │                       │
            │ settlement data       │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │                       │ Check proof-system    │
            │                       │                       │ authorization and     │
            │                       │                       │ matching rules        │
            │                       │                       │ Execute authorized L1 │
            │                       │                       │ call                  │
            │                       │                       ├──────────────────────►│
            │                       │                       │◄── Actual result ─────┤
            │                       │ Canonical receipt /   │                       │
            │                       │ data                  │                       │
            │◄──────────────────────┼───────────────────────┤                       │
            │                       │                       │                       │
```

Each signer re-executes the relevant candidate under the agreed profile, using authenticated state inputs rather than trusting the Composer's claimed result. It returns an attestation only if verification succeeds. The ECDSA digest commits to the configured proof inputs, including execution entries and relevant commitments; consult the pinned signer specification for exact encoding, not an invented ABI. Ethereum validates the authorized proofs and actual L1 execution according to Core's rules.

A signer does not act as a Wormhole Guardian in the literal protocol sense. It is analogous in that it participates in an attestation trust system, but its attested state/execution claim is a different object from a Guardian-signed source message. NTT does not verify each proof signer directly; it trusts the registered EEZ transceiver and authenticated EEZ path, which rely on the configured proof system.

| Security property | Wormhole NTT route | EEZ NTT route |
|---|---|---|
| Message/settlement authority | Canonical Guardians and any applicable delegate quorum | Configured EEZ proof systems; ECDSA replay signers in reviewed HydrationX baseline |
| Token transfer rules | Source/destination NTT managers | Same manager logic where reused |
| Transport verification | VAA verification | Authenticated EEZ matched entries and proxy identity |
| Settlement semantics | Asynchronous receive/verify/complete | Synchronous prepared result, later actual matched settlement and derivation |
| Independent validity | Guardian observation/signature assumptions | Honest configured quorum + replay correctness; not a ZK validity guarantee in this profile |
| Failure of verification authority | Can invalidate authenticated-message assumptions | Can invalidate rollup execution validity assumptions |
| Rate limits | NTT rules and Wormhole-specific policy where supported | NTT rules plus proposed native + ERC-20 global CB |

If a configured EEZ signing quorum can authorize an invalid transition, the L2-only breaker cannot independently protect L1 custody from that false attestation. Ethereum itself need not be compromised. Ethereum executes its configured verifier as written. Independent L1 custody caps can add a separate defense boundary, but are outside the current L2 CB proposal.

### 5.3 Audit status and evidence

Audit scope follows the exact code, commit, configuration and security assumptions. Historical upstream audit reports are not a security guarantee for a deployment. As checked on 26 December 2026:

| Component | Evidence/status | Decision |
|---|---|---|
| EEZ Core (public upstream), including `CrossChainProxy.sol` | Nethermind Security reviewed Core contracts; final report dated 10 December 2026, reviewed final commit `f0a9318`. The current README still carries an early-stage/unaudited warning; the published auditor report establishes actual scope. | Reuse the reviewed Core transport, subject to pin/diff verification. The HydrationX baseline pin `84a5b520…` differs; coverage of that exact revision and deployment is unverified. |
| EEZ periphery `Bridge.sol`, wrappers, defiMock | The current EEZ README explicitly limits these examples to testing and excludes them from its protocol audit scope. | Reference/test only. |
| Upstream EVM NTT | Wormhole's public report index lists Cyfrin and Cantina EVM NTT reviews (April 2024) and a Cyfrin EVM NTT v1.1.0 diff review (July 2024). | Select/pin a supported release; match reviewed commits and verify remediation plus later changes. |
| Standard Wormhole transport | Wormhole publishes its security model and extensive audit history. | Those reports do not cover our replacement transport or imply Guardian security on an EEZ-only route. |
| Proposed EEZTransceiver / token / atomic completion adapter / CB / router | Not implemented or audited in this design review. No audit coverage inherited automatically. | Independent review of integrated implementation, including dependencies and upgrades. |
| HydrationX deployment and signer configuration | Earlier baseline review, not a current code or deployment audit. | Verify actual proof keys/quorum, operator isolation, policy, L1 contracts and profiles before funding custody. |

#### EEZ Core security review — confirmed report

[Nethermind Security report 1089](https://www.nethermind.io/audits/eez-core-protocol), initial report 10 November 2026, final report **10 December 2026**. Initial code commit `143d87e62c`; final commit `f0a9318` (`f0a93183966c1c524ff52dff26fe1dc4133950f0`). The audited files explicitly include `src/EEZ.sol`, `src/L2/EEZL2.sol`, `src/base/EEZBase.sol`, `src/base/CrossChainProxy.sol`, `src/rollupContract/Rollup.sol` and `src/proofSystems/ECDSAProofSystem.sol`, among other core contracts.

| Report severity | Findings |
|---|---:|
| Critical | 0 |
| High | 0 |
| Medium | 1 |
| Low | 3 |
| Informational | 5 |
| Total | 9 |

The report records six fixed, two acknowledged and one mitigated. Acknowledged/mitigated items are not synonymous with eliminated risks.

**Integration relevance:**

- Section 6.3 notes residual ambiguity around insufficient gas/value and destination failure. Test forwarding gas, execution outcome and reserve accounting rather than treating an empty return as completed delivery.
- Section 6.7 documents a practical restriction: proxies cannot receive ETH through the 2,300-gas stipend of Solidity `transfer` or `send` (including WETH9 unwrapping to a proxy). Use appropriate supported call paths and test native value flows.
- Section 6.9 records an acknowledged nested-call revert ambiguity. Test actual completion, not just a successful call or matched error bytes.

The review covers the on-chain Core contract scope rather than our signer software, deployment, proposed NTT transceiver, token or risk implementation. The README excludes Bridge/Wrapper/defiMock periphery from its audit scope. This is precisely why `CrossChainProxy` is the appropriate existing transport primitive and the reference `Bridge.sol` is not production custody code.

**Dependency gate:** the handbook pin is `84a5b5207880f192a6a5896cbfe0bac5249db47f`; the audit version differs. The exact commit ancestry and diff were not accessible in this session. Before relying on the review, identify the actual deployed bytecode, compare the pinned Core to the reviewed final revision, confirm relevant changes and mitigations, and integrate/test an approved version. An audit alone does not establish production readiness.

Public evidence:

- [EEZ Core repository and README](https://github.com/eez-association/eez-core-protocol) — project maturity and exclusion of Bridge/WrappedToken/defiMock periphery.
- [Nethermind Core security review, report 1089](https://www.nethermind.io/audits/eez-core-protocol) — inspected audited contract list, commit pins, findings and integration caveats.
- [Wormhole's audit index](https://github.com/wormhole-foundation/wormhole-audits): [Cyfrin EVM NTT, 11 April 2024](https://github.com/wormhole-foundation/wormhole-audits/blob/main/2024-04-11-cyfrin-wormhole-evm-ntt.pdf), [Cantina EVM NTT, April 2024](https://github.com/wormhole-foundation/wormhole-audits/blob/main/2024-04-cantina-wormhole-evm-ntt.pdf), [Cyfrin v1.1.0 diff, 23 July 2024](https://github.com/wormhole-foundation/wormhole-audits/blob/main/2024-07-23-cyfrin-wormhole-evm-ntt-diff-v1.1.0.pdf). The index establishes report existence; this document does not assert that every finding is remediated or every current release is covered.
- [NTT repository](https://github.com/wormhole-foundation/native-token-transfers); [Wormhole security documentation](https://docs.wormhole.com/protocol/security/).

## 6. Implementation boundaries and rollout

| Work item | Where | Priority |
|---|---|---|
| Existing native ETH path | EEZ.sol / EEZL2.sol / eez-evm | Retain and test; no new native vault; verify the deployed Core pin against audit |
| Native egress gate | hydration-precompiles + eez-evm, shared risk state | First, as in withdrawal spec |
| NTT dependency pin | contracts dependency | Verify published reports, actual code and compatible mint/burn ABI |
| L1 per-asset managers | Ethereum — one per asset | Locking mode, isolated authority and explicit peers |
| L2 per-asset managers + representations | HydrationX Solidity | Burning mode; standard ERC-20 compatibility |
| EEZTransceiver pair + route registry | L1/L2 Solidity with L2 risk precompile | Authenticate peer and message, bind amount, forbid alternate exits |
| Atomic completion | NTT adapter, minimal manager patch only if necessary | No queue-success ambiguity, correct nested calls and rollback |
| Audit / monitoring | Off-chain operations + governance | Check supply invariants, custody caps, key separation, oracle/config changes |
| SDK and app routers | Application layer | Gas recovery, approval/onboarding, slippage and result checks |

Test both directions for every supported asset, including mismatched peer/manager/token IDs, decimal trimming and dust, rate limiting, replay and duplicate delivery, proxy authentication, fee-on-transfer exclusions, reentrancy, on-chain call/result mismatch, signer rejection, CB revert, failed returned swap leg, governance/upgrade and all alternate payout paths. Confirm that L1 custody managers cannot be released through general remote execution without the same required authorization.

The ERC-20 route's implemented contract, test coverage and remaining blockers are in the [ERC-20 route specification](spec.md).

For the two shared egress gates and risk state, see [Circuit breaker](circuit-breaker.md). For Alice-owned Ethereum funds rather than protocol reserves, see [L1 remote accounts](../accounts/l1-execution.md).

## 7. Source map

- [HydrationX baseline](https://github.com/galacticcouncil/hydrationX/tree/114b0c76786f287541756a0bf4a609bdf6270800), [proof signer specification](https://github.com/galacticcouncil/hydrationX/blob/114b0c7/crates/eez-proof-signer/SPEC.md) and existing handbook.
- [Pinned EEZ Core](https://github.com/eez-association/eez-core-protocol/tree/84a5b5207880f192a6a5896cbfe0bac5249db47f), [EEZL2](https://github.com/eez-association/eez-core-protocol/blob/84a5b5207880f192a6a5896cbfe0bac5249db47f/src/L2/EEZL2.sol), [Core specification](https://github.com/eez-association/eez-core-protocol/blob/main/docs/CORE_PROTOCOL_SPEC.md).
- [NTT architecture](https://wormhole.com/docs/products/token-transfers/native-token-transfers/concepts/architecture/), [manager](https://github.com/wormhole-foundation/native-token-transfers/blob/main/docs/NttManager.md), [transceiver](https://github.com/wormhole-foundation/native-token-transfers/blob/main/docs/Transceiver.md), [rate limiting](https://wormhole.com/docs/products/token-transfers/native-token-transfers/configuration/rate-limiting/).
- Original withdrawal circuit breaker specification and design discussion. Public audit evidence linked in §5.3; no fresh code audit undertaken.
