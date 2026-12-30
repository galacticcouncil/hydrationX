# Circuit breaker: L1 bridge egress

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft; not built |
| Audience | Bridge, node and security reviewers |
| Related | [Bridge design](design.md), [bridge specification](spec.md) §11, [L1 remote accounts](../accounts/l1-execution.md) |

Native ETH and the proposed NTT/ERC-20 bridge.

## 1. What we protect

The circuit breaker limits the rate at which assets held in HydrationX's protocol reserves can leave the rollup. There are two protected custody paths: native ETH through EEZ Core, and managed ERC-20 through NTT. Remote accounts constitute a third execution path, but personal spending is outside the reserve budget.

```text
HYDRATIONX L2 — asset reserve protection and remote accounts
════════════════════════════════════════════════════════════════════════════════════════════════

┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ Native ETH               │      │ Managed ERC-20           │      │ Remote account           │
│ CrossChainProxy          │      │ NttManager               │      │ CrossChainProxy          │
│ EEZL2                    │      │ EEZTransceiver           │      │ EEZL2                    │
└─────────────┬────────────┘      └─────────────┬────────────┘      └─────────────┬────────────┘
              │                                 │                                 │
              ▼                                 ▼                                 ▼
┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ Native ETH gate          │      │ Token egress gate        │      │ Remote account call      │
│ SYSTEM_ADDRESS           │      │ Authorized adapter       │      │ No reserve withdrawal    │
└─────────────┬────────────┘      └─────────────┬────────────┘      └─────────────┬────────────┘
              │                                 │                                 │
              │                                 │                                 │
              └────────────────┬────────────────┘                                 │
                               │                                                  │ Personal
                               ▼                                                  │ funds only
     ┌──────────────────────────────────────────────────┐                         │
     │ HydrationCircuitBreaker                          │                         │
     │ Global USD + per-asset limits                    │                         │
     │ Rolling window + oracle prices                   │                         │
     │ Emergency pause + journaled state                │                         │
     └─────────────────────────┬────────────────────────┘                         │
                               │  Allow / revert                                  │
                               │                                                  │
              ┌────────────────┴────────────────┐                                 │
              │                                 │                                 │
              ▼                                 ▼                                 │
┌──────────────────────────┐      ┌──────────────────────────┐                    │
│ Native ETH burn          │      │ EEZTransceiver           │                    │
│ Allowed state change     │      │ Resume transport         │                    │
└─────────────┬────────────┘      └─────────────┬────────────┘                    │
              │                                 │                                 │
              │                                 │                                 │
              └─────────────────────────────────┼─────────────────────────────────┘
                                                │
                                                ▼
                 ┌────────────────────────────────────────────────────────────┐
                 │ EEZ composition, verification, settlement                  │
                 │ Actual L1 calls must match the accepted proposal           │
                 └──────────────────────────────┬─────────────────────────────┘
                                                │
                                                │
════════════════════════════════════════════════╪═══════════════════════════════════════════════
ETHEREUM L1 — settlement                        │
                                                │
                                                │
              ┌─────────────────────────────────┼─────────────────────────────────┐
              │                                 │                                 │
              ▼                                 ▼                                 ▼
┌──────────────────────────┐      ┌──────────────────────────┐      ┌──────────────────────────┐
│ EEZ Core                 │      │ Per-asset NTT managers   │      │ EIP-7702 wallet          │
│ Native ETH reserves      │      │ USDT / USDC / WETH       │      │ Alice-owned ETH / tokens │
│ Native ETH payout        │      │ ERC-20 release           │      │ Personal spending        │
└──────────────────────────┘      └──────────────────────────┘      └──────────────────────────┘
```

The ETH gate runs **during** the existing qualifying burn call. The token gate runs before the registered transceiver sends the remote release instruction. The token branch subsequently invokes the EEZ proxy and transport. All protected withdrawals consume the same accounting budget.

A general remote call must not become an alternative way to release protocol reserves. Personal spending is exempt only if it cannot access those reserves under the configured permissions.

## 2. Why two enforcement gates?

| Route | What identifies the amount? | Mandatory enforcement |
|---|---|---|
| Native ETH | Nonzero value in EEZL2's qualifying call to `SYSTEM_ADDRESS` | Native precompile |
| Managed ERC-20 | Actual authenticated NTT release amount and asset identity | Registered EEZTransceiver calls risk precompile |
| Personal Ethereum account | User-authorized wallet action | Wallet policy, not reserve CB |

The native ETH path has a common interception point already. ERC-20 withdrawals can carry **zero native ETH value**. A generic check on `CrossChainProxy.msg.value` cannot identify all token releases. Use a mandatory adapter bound to the custody manager and release message, not generic ERC-20 selector interception.

Ordinary applications continue using standard ERC-20 calls; they do not have to call RiskController themselves. This enforces egress, not all local transfers, DEX operations or issuance.

### 2.1 Exactly where the breaker plugs into each bridge

The existing native ETH route and proposed NTT route have different authoritative egress facts. Both call the same deterministic risk logic. There is no reason to replace the native ETH bridge with an NTT manager, or make every DeFi app call the controller.

| Route | Current contract/entrypoint | Change required | Authoritative L1 custody |
|---|---|---|---|
| Native ETH | EEZL2's CALL with value to SYSTEM_ADDRESS | Add native precompile interception for that **qualifying** call; preserve existing accounting and cleanup | EEZ Core, per-rollup etherBalance |
| ERC-20 NTT | L2 NttManager → proposed EEZTransceiver | Before sending the actual authenticated release message, adapter calls risk precompile for the registered asset/normalized amount; revert on rejection | Per-asset L1 locking-mode manager |
| Local transfer / trading | Standard ERC-20 or native transfer | No egress check unless it invokes a protected reserve exit | Unchanged |
| Remote EOA | EEZ proxy → delegated Ethereum wallet | Personal wallet authorization; no reserve CB charge unless a protected exit is actually invoked | User's own funds |

**Native:** an application can use the existing EEZ interface; the EVM dispatches the qualifying burn call into our native gate. The new check is transparent to individual applications. Preserve the native system transaction and balance cleanup rules.

**ERC-20:** the L2 manager creates an authenticated NTT release message for its counterpart. The EEZTransceiver has to be the mandatory gate, regardless of which new application or user invokes NttManager. In a synchronous route, adapter success means the required remote delivery is completed, not merely acknowledged or queued. No unguarded Wormhole transceiver, direct release method, privileged executor or arbitrary EEZ call may bypass the intended gate for protected reserves. If we later support a separate asynchronous route, its own mandatory egress policy and accounting must be designed explicitly.

These are the relevant contract-to-runtime calls at the boundary:

```text
              EEZL2                      SYSTEM_ADDRESS                 Shared risk logic
                │                               │                               │
                ├─────── CALL{value: v} ───────►│                               │
                │                               │ Qualify direct, non-static    │
                │                               │ call from EEZL2               │
                │                               ├──── Check native ETH, v ─────►│
                │                               │                               │ Read canonical policy;
                │                               │                               │ journal charge if allowed
                │                               │◄────── Allow / revert ────────┤
                │◄───── EVM CALL result ────────┤                               │
                │                               │                               │
```

Native ETH settlement continues only if the protected burn frame succeeds; the actual L1 ETH debit and payout are matched settlement effects.

```text
      L2 NttManager          EEZTransceiver          Risk precompile            EEZ proxy
            │                       │                       │                       │
            │ Authenticated NTT     │                       │                       │
            │ release message       │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Resolve asset,        │                       │
            │                       │ destination and       │                       │
            │                       │ amount                │                       │
            │                       │ checkAndConsume(asset │                       │
            │                       │ Id, baseUnits)        │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       │ Validate adapter;     │
            │                       │                       │ value and charge      │
            │                       │◄── Allow / revert ────┤                       │
            │                       │ Send release using    │                       │
            │                       │ EEZ                   │                       │
            │                       ├───────────────────────┼──────────────────────►│
            │                       │                       │ Matched candidate     │
            │                       │                       │ result                │
            │                       │◄──────────────────────┼───────────────────────┤
            │                       │ Require actual        │                       │
            │                       │ completion semantics  │                       │
            │◄─ Success / revert ───┤                       │                       │
            │                       │                       │                       │
```

The shared library is invoked inside EVM execution, not as a separate server. The charge must be journaled and rolled back with the protected operation if it reverts. The signer replays the same rules; accepted settlement and derivation determine canonical state.

### 2.2 What an application developer sees

An app that only transfers USDT to a local DEX uses ordinary ERC-20. An app that wants its user to withdraw USDT or execute a bridge-and-return swap invokes the approved manager/router. It does not choose whether the CB runs.

The native gate is automatic; the registered token transceiver is the compulsory explicit caller. A standalone optional RiskController called from arbitrary applications is insufficient: a new application, an omitted call or an alternate transport could bypass it. Conversely, blindly intercepting every ERC-20 transfer selector would count local transfers and would miss nonstandard custody movements. Protect the **authoritative exit boundary**, not generic ERC-20 operations.

## 3. Shared implementation: which crates?

```text
HYDRATIONX L2 — Solidity call paths into Rust execution

┌──────────────────────────────────────┐        ┌──────────────────────────────────────┐
│ Native ETH withdrawal                │        │ Managed ERC-20 withdrawal            │
│ EEZL2.sol → SYSTEM_ADDRESS           │        │ NttManager → EEZTransceiver          │
└───────────────────┬──────────────────┘        └───────────────────┬──────────────────┘
                    │                                               │
                    │ Native interception                           │ Explicit risk call
                    │                                               │
┌───────────────────▼───────────────────────────────────────────────▼──────────────────┐
│ eez-evm / EezEvmFactory                                                              │
│ Native precompile dispatch                                                           │
│                   │                                               │                  │
│                   │                                               │                  │
│                   ▼                                               ▼                  │
│  ┌────────────────────────────────────────────────────────────────────────────────┐  │
│  │ hydration-precompiles                                                          │  │
│  │                ▼                                               ▼               │  │
│  │  ┌──────────────────────────┐                    ┌──────────────────────────┐  │  │
│  │  │ Native ETH gate          │                    │ RiskController           │  │  │
│  │  │ SYSTEM_ADDRESS           │                    │ Precompile 0x...0802     │  │  │
│  │  │ 0xff...fe                │                    │ (proposed)               │  │  │
│  │  └─────────────┬────────────┘                    └─────────────┬────────────┘  │  │
│  └────────────────┼───────────────────────────────────────────────┼───────────────┘  │
│                   │                                               │                  │
│                   └───────────────────────┬───────────────────────┘                  │
│                                           │                                          │
│                                           ▼                                          │
│  ┌────────────────────────────────────────────────────────────────────────────────┐  │
│  │ hydration-circuit-breaker (proposed shared library)                            │  │
│  │ Asset registry / USD valuation / per-asset limits                              │  │
│  │ Global rolling limit / emergency pause                                         │  │
│  │ Journaled deterministic risk state                                             │  │
│  │                                                                                │  │
│  └────────────────────────────────────────┬───────────────────────────────────────┘  │
│                                           │                                          │
│                                           │                                          │
│                                           │                                          │
└───────────────────────────────────────────┬──────────────────────────────────────────┘
                                            │
                                            ▼
                                     Allow / revert
```

| Crate | Responsibility | Change |
|---|---|---|
| `hydration-circuit-breaker` | Shared deterministic risk arithmetic and state policy | New proposed library, or module in `hydration-consensus-rules` |
| `hydration-precompiles` | Native ETH gate and risk/admin/view ABI | Extend |
| `eez-evm` | Register gates in active **L2** EVM configuration | Extend |
| `hydration-config` | Active profile, genesis risk policy and validation | Extend |
| `eez-proof-signer` | Replay identical rules; supplementary native hard cap | Extend / verify |
| `eez-composer` | Admission/estimate against current headroom; queue liveness | Advisory |
| `eez-follower` | Derive/replay with identical profile | Verify |

No independent Rust CB server is required. Solidity calls a precompile address; REVM dispatches to native code. Put mutable risk data in journaled L2 state, not an off-chain database or process-global variable. No native asset ledger crate is needed merely for egress protection.

### Interfaces

| Interface | Caller / input | Output |
|---|---|---|
| Native gate, `0xfffffffffffffffffffffffffffffffffffffffe` | Direct non-static, nonzero value call from configured EEZL2 | Allow / revert |
| `checkAndConsume(assetId, baseUnits)` at proposed `0x...0802` | Registered token adapter, actual normalized release amount | Allow / revert |
| `status()`, `assetStatus(id)` | RPC, apps, Composer, monitoring | Effective usage, headroom, pause, price age |
| Governance configuration | Authorized governance | Caps, registry, roles and price policy |
| Emergency pause | Scoped guardian/governance | Pause or bounded extension |

Names and ABI above are architectural proposals. Exact selectors, storage, gas and configuration belong in the implementation spec. The existing counter precompile at `0x...0800` is the integration pattern; the original spec proposes `0x...0802` for CB state.

The ETH gate must preserve existing nonqualifying uses and native system transaction types, including cleanup. The token adapter must derive the amount from the actual message, bind its own asset/route identity, and reject alternate unauthorized custody releases.

### How does Solidity call Rust?

```text
┌────────────────────────────────────┐     ┌────────────────────────────────────┐
│ Existing native exit               │     │ Managed token exit                 │
│ EEZL2 CALL{value: v}               │     │ EEZTransceiver CALL                │
│ SYSTEM_ADDRESS                     │     │ 0x...0802 precompile               │
└──────────────────┬─────────────────┘     └──────────────────┬─────────────────┘
                   │                                          │
                   └────────────────────┬─────────────────────┘
                                        │
                                        ▼
               ┌────────────────────────────────────────────────┐
               │ REVM / EezEvmFactory                           │
               │ Native address dispatch                        │
               └────────────────────────────────────────────────┘

Dispatch continues through shared runtime checks
────────────────────────────────────────────────
┌──────────────────────────────────────────────────────────────────────────────┐
│ hydration-precompiles                                                        │
│ Authenticate call frame                                                      │
│ Charge deterministic gas                                                     │
└───────────────────────────────────────┬──────────────────────────────────────┘
                                        │
                                        ▼
┌──────────────────────────────────────────────────────────────────────────────┐
│ hydration-circuit-breaker                                                    │
│ Evaluate policy                                                              │
└───────────────────────────────────────┬──────────────────────────────────────┘
                                        │
                                        ▼
┌──────────────────────────────────────────────────────────────────────────────┐
│ EVM state journal                                                            │
│ Read current state; update counters on allow                                 │
└───────────────────────────────────────┬──────────────────────────────────────┘
                                        │
                                        ▼
┌──────────────────────────────────────────────────────────────────────────────┐
│ Native CALL result                                                           │
│ Solidity success / revert                                                    │
└──────────────────────────────────────────────────────────────────────────────┘
```

The proposed native gate is automatic for the defined EEZL2 burn path. The token transceiver calls the same risk implementation explicitly because its message may move assets with zero ETH value. The account's risk storage is canonical L2 state. No off-chain ABI call, HTTP request or separate risk DB is required.

For native ETH, qualify only the direct, non-static, nonzero-value call from the configured EEZL2 address. Preserve unrelated SYSTEM_ADDRESS calls and system operations. For managed tokens, restrict the risk caller to a registered adapter and bind its asset/route to the corresponding custody release. Reject unauthorized or inconsistent amount/identity. Charge exactly once for a successful exit.

### Why not enforce it in every application or build a new native asset ledger?

| Design | Application integration | Enforcement |
|---|---|---|
| Shared Solidity controller | Every unguarded app must call it | Opt-in unless enforced at custody |
| Native ETH + mandatory NTT adapter | Apps use standard ERC-20; custody exit must pass gate | Shared consensus-backed egress policy |
| Native managed asset ledger | Apps invoke standard ERC-20 interfaces on registered native assets | Can enforce all authoritative token operations, larger new runtime surface |

The middle solution is our starting point. We do not need to recreate Hydration Substrate's entire asset ledger to protect these reserve exits. If issuance or local trading needs separate limits, those are additional risk policies rather than properties of the egress breaker.

## 4. Accounting model

Use one gross USD withdrawal budget and per-asset caps. Unlike a balance ledger, it records **how much value has left** over a rolling window.

```text
┌───────────────────────────────────────────────────────────────┐
│ Global rolling limit: $100,000                                │
│ Used: $80,000                                                 │
│ Headroom: $20,000                                             │
└───────────────────────────────┬───────────────────────────────┘
                                │
                                ▼
┌───────────────────────────────────────────────────────────────┐
│ New withdrawal: 10 ETH @ $2,500 = $25,000                     │
└───────────────────────────────┬───────────────────────────────┘
                                │
                                ▼
┌───────────────────────────────────────────────────────────────┐
│ $80,000 + $25,000 = $105,000                                  │
│ Would exceed the $100,000 cap                                 │
└───────────────────────────────┬───────────────────────────────┘
                                │
                                ▼
┌───────────────────────────────────────────────────────────────┐
│ REVERT THE EXIT                                               │
└───────────────────────────────────────────────────────────────┘
```

| Operation | Risk accounting |
|---|---|
| Native ETH exit | Book actual outgoing wei × authenticated ETH price |
| Managed token exit | Book actual release amount × authenticated asset price |
| Ingress / L2 mint against valid deposit | No negative credit |
| Local transfer / local DEX operation | No reserve egress charge |
| Personal L1 spending | No reserve egress charge |
| Reverted withdrawal | No committed reserve egress charge |

Use checked integer arithmetic in normalized base units, rounded conservatively upward. Per-asset raw unit caps are useful alongside USD valuation, especially for oracle or depeg risk. A strict booked USD cap does not guarantee that the current market value of historical payouts remains unchanged.

**Gross, not net:** L1 deposits or inflows do not replenish headroom. Otherwise, synchronous borrowing/deposit/withdrawal can manufacture capacity. For example, an atomic USDT withdrawal and WETH return counts the USDT withdrawal even if the user ends up back on L2 with equivalent value.

### Example: native ETH and tokens consume the same budget

Assume a $100,000 global cap, 40 ETH raw cap and 50,000 USDT raw cap over the same window. No pre-existing usage. Prices are illustrative: ETH $2,500; USDT $1.

| Event | Charged USD | Global used | Native ETH used | USDT used | Result |
|---|---:|---:|---:|---:|---|
| Withdraw 10 ETH | 25,000 | 25,000 | 10 | 0 | Allow |
| Release 40,000 USDT | 40,000 | 65,000 | 10 | 40,000 | Allow |
| Deposit 20 ETH | 0 | 65,000 | 10 | 40,000 | No credit |
| Release another 15,000 USDT | 15,000 proposed | 65,000 | 10 | 40,000 | Reject: USDT cap |
| Withdraw 15 ETH | 37,500 proposed | 65,000 | 10 | 40,000 | Reject: global cap |
| Withdraw 14 ETH | 35,000 | 100,000 | 24 | 40,000 | Allow (equality) |

```text
┌────────────────────────────────┐     ┌────────────────────────────────┐
│ Native ETH                     │     │ Managed USDT                   │
│ 24 ETH at $2,500               │     │ 40,000 USDT at $1              │
│ USD charge: $60,000            │     │ USD charge: $40,000            │
└────────────────┬───────────────┘     └────────────────┬───────────────┘
                 │                                      │
                 └──────────────────┬───────────────────┘
                                    │
                                    ▼
           ┌────────────────────────────────────────────────┐
           │ Global used: $100,000 / $100,000               │
           │ Remaining headroom: $0                         │
           └────────────────────────────────────────────────┘
```

The system checks the global budget and the asset's independent limit together. If either check fails, neither counter commits. An inbound return in an atomic swap does not increase headroom. Native ETH and WETH remain distinct custody identities; a shared ETH exposure-family cap is an optional additional policy.

### Rolling window

```text
24-hour window with 1-hour buckets (conservative)

┌────────┬────────┬────────┬────────┬────────┬────────┐
│  j-24  │  j-23  │   ...  │   j-2  │   j-1  │    j   │
└────────┴────────┴────────┴────────┴────────┴────────┘
└────────────────── 25 counted slots ─────────────────┘
 Oldest retained                              Current

Sum retained buckets at validated L2 block time.
```

Reuse the original spec's conservative sliding-window model: k+1 slots for k equal buckets, so a window cannot be bypassed at a bucket boundary. Capacity returns after approximately 24–25h in this example. Governance resets or parameter changes alter the guarantee and require a defined conservative policy.

## 5. Oracle inputs

```text
┌─────────────────────────┐   ┌─────────────────────────┐   ┌─────────────────────────┐
│ Chainlink               │   │ Pyth                    │   │ Other approved feeds    │
└────────────┬────────────┘   └────────────┬────────────┘   └────────────┬────────────┘
             │                             │                             │
             └─────────────────────────────┼─────────────────────────────┘
                                           │
                                           ▼
                  ┌────────────────────────────────────────────────┐
                  │ Price publisher                                │
                  │ Aggregate / validate / sign / submit           │
                  └────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────────────────────┐
│ Canonical L2 price state                                                     │
│ Update committed to L2 state                                                 │
└──────────────────────────────────────────────────────────────────────────────┘

Off-chain execution, witness and verification
─────────────────────────────────────────────
         Mempool             Sequencer / EVM             Witness                Composer
            │                       │                       │                       │
            │ Pending transactions  │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ CB reads canonical    │                       │
            │                       │ prices                │                       │
            │                       ├─ Accessed pre-state ─►│                       │
            │                       ├── Candidate roots ────┼──────────────────────►│
            │                       │                       ├──── Replay data ─────►│
            │                       │                       │                       │

Independent verification
────────────────────────
        Composer              Proof signer            EEZ Core (L1)
            │                       │                       │
            ├─ Proposal + witness ─►│                       │
            │                       │ Authenticate state;   │
            │                       │ replay oracle and CB; │
            │                       │ compare root          │
            │ Verified attestation  │                       │
            │◄──────────────────────┤                       │
            │ Post verified         │                       │
            │ settlement            │                       │
            ├───────────────────────┼──────────────────────►│
            │                       │                       │
```

Select approved feeds and authenticate updates into canonical L2 state. The proof signer must replay the same price and breaker state using witness inputs, rather than retrieve a new price from an external API. Reject stale or invalid prices for affected egress. Define decimals, conservative depeg handling, freshness, bounds and update authority. The existing oracle-updater ordering rules ([HYD-02 and HYD-03](../../hydration.md#feature-inventory)) are a possible integration point; the USD CB oracle is proposed, not already implemented.

## 6. One rule across all executors

```text
One shared Rust risk implementation
───────────────────────────────────
          SEQUENCER                      PROOF SIGNER                      FOLLOWER
┌───────────────────────────┐   ┌───────────────────────────┐   ┌───────────────────────────┐
│ eez-node                  │   │ eez-proof-signer          │   │ eez-follower              │
│ Execute L2 tx             │   │ Replay L2 tx              │   │ Derive L2 tx              │
└─────────────┬─────────────┘   └─────────────┬─────────────┘   └─────────────┬─────────────┘
              │                               │                               │
              ▼                               ▼                               ▼
┌───────────────────────────┐   ┌───────────────────────────┐   ┌───────────────────────────┐
│ Same CB checks            │   │ Same CB checks            │   │ Same CB checks            │
│ Same authenticated        │   │ Same authenticated        │   │ Same authenticated        │
│ context                   │   │ context                   │   │ context                   │
└─────────────┬─────────────┘   └─────────────┬─────────────┘   └─────────────┬─────────────┘
              │                               │                               │
              ▼                               ▼                               ▼
┌───────────────────────────┐   ┌───────────────────────────┐   ┌───────────────────────────┐
│ Resulting root R          │   │ Resulting root R          │   │ Resulting root R          │
└───────────────────────────┘   └───────────────────────────┘   └───────────────────────────┘
```

The producer, signer and follower must use the same active L2 execution profile. Composer simulation uses it too. Ethereum execution and L1 simulation keep their stock rules.

### Accepted withdrawal sequence

```text
Phase A — candidate execution and journaled risk state
──────────────────────────────────────────────────────
        Composer             Sequencer / EVM               CB                State / Witness
            │                       │                       │                       │
            │ Compose transaction   │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       ├─ Check reserve exit ─►│                       │
            │                       │                       │ Read prices and cap   │
            │                       │                       ├──────────────────────►│
            │                       │                       │ Authenticated state   │
            │                       │                       │◄──────────────────────┤
            │                       │                       │ Journal tentative     │
            │                       │                       │ charge                │
            │                       │                       ├──────────────────────►│
            │                       │◄────── Allow ─────────┤                       │
            │                       │ Execute remaining     │                       │
            │                       │ operation             │                       │
            │                       ├───────────────────────┼──────────────────────►│
            │ Candidate roots and   │                       │                       │
            │ txs                   │                       │                       │
            │◄──────────────────────┤                       │                       │
            │◄──────────────────────┼───────────────────────┼── Witness evidence ───┤
            │                       │                       │                       │

Phase B — verification, actual settlement and derivation
────────────────────────────────────────────────────────
        Composer              Proof signer            EEZ Core (L1)              Deriver
            │                       │                       │                       │
            │ Proposal + replay     │                       │                       │
            │ data                  │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Replay same CB;       │                       │
            │                       │ verify settlement     │                       │
            │                       │ data                  │                       │
            │ Verified digest +     │                       │                       │
            │ signature             │                       │                       │
            │◄──────────────────────┤                       │                       │
            │ Post + signatures +   │                       │                       │
            │ blobs                 │                       │                       │
            ├───────────────────────┼──────────────────────►│                       │
            │                       │                       │ Execute actual        │
            │                       │                       │ matched calls         │
            │                       │                       │ Canonical L1 evidence │
            │                       │                       ├──────────────────────►│
            │                       │                       │                       │ Rebuild accepted L2
            │                       │                       │                       │ state
            │                       │                       │                       │
```

Composer admission is advisory: headroom may change between simulation and execution, so final execution decides. The original spec also proposes a separate gross native-ETH bound derived by the signer from validated entries. A per-post hard cap is an additional safeguard, not an independent L1-enforced rolling cap.

### What goes into the witness?

The witness is authenticated pre-execution information, not merely the resulting delta. For this risk rule it must allow the signer to reproduce the actual checks.

```text
┌────────────────────────────────────┐     ┌────────────────────────────────────┐
│ Composer proposal                  │     │ Witness / pre-state                │
│ Previous and new roots             │     │ Oracle price + timestamp           │
│ Ordered transactions               │     │ Asset identity / role config       │
│ Execution context                  │     │ Headroom / bucket state            │
│ Settlement entries                 │     │ Trie nodes / proofs / code         │
└──────────────────┬─────────────────┘     └──────────────────┬─────────────────┘
                   │                                          │
                   └────────────────────┬─────────────────────┘
                                        │
                                        ▼
               ┌────────────────────────────────────────────────┐
               │ Proof signer                                   │
               │ Recompute valuation and check limits           │
               │ Replay state changes, compare roots & entries  │
               │ Sign only if verification succeeds             │
               └────────────────────────────────────────────────┘
```

The signer should never fetch a fresh external price during replay. If an oracle update precedes a withdrawal in the candidate block, replay the update and then the withdrawal using the same ordering and deterministic state. The proof signer has its own replay execution, not a mutable shared CB service.

### Composer admission is not the final authority

```text
┌─────────────────────────────┐   ┌─────────────────────────────┐   ┌─────────────────────────────┐
│ RPC / ADMISSION             │   │ CONCURRENT INCLUSION        │   │ FINAL EXECUTION             │
│ Used: $80k                  │   │ Another exit +$15k          │   │ Used: $95k                  │
│ Request: $10k               │   │ Used becomes $95k           │   │ Request: $10k               │
│ Estimate: pass              │   └─────────────────────────────┘   │ CB: REVERT                  │
└─────────────────────────────┘                                     └─────────────────────────────┘
```

The Composer can reject obviously invalid requests early, but the final check reads current canonical candidate state. Token exit amounts may be known only after simulation. Admission should not stall unrelated transactions. Preserve the advertised rejection reason, with views for native EEZ errors that may otherwise surface generically as a failed transfer.

## 7. Failure and atomic rollback

```text
         NttManager                EEZTransceiver              RiskController
              │                           │                           │
              │ Tentative token burn      │                           │
              ├────── sendMessage ───────►│                           │
              │                           ├────── Charge $25k ───────►│
              │                           │                           │ $80k used; $100k cap
              │                           │◄──────── REVERT ──────────┤
              │◄──────── REVERT ──────────┤                           │
              │ Rollback burn; no payout  │                           │
              │                           │                           │
```

If the exit fails, both the tentative burn and risk charge must roll back with the applicable execution frame or span. If a later Uniswap operation fails, the required atomic swap-and-return flow must propagate failure and not leave a partial custody movement. App code can deliberately catch an error; unrelated entries in a batch can also survive. The breaker does not automatically make every transaction, entry or batch all-or-nothing. Gas fees can still be incurred on failures.

Risk state follows canonical execution on reorg/restart; do not reconcile using a metrics counter or posting receipt alone. Only settled successful exits count on the accepted chain.

### If the CB allows but a later call fails

```text
┌─────────────────────────────┐   ┌─────────────────────────────┐   ┌─────────────────────────────┐
│ BEFORE                      │   │ CANDIDATE                   │   │ NO ACCEPTED CHANGE          │
│ Alice hUSDT: 1000           │   │ Burn hUSDT: 1000            │   │ Alice hUSDT: 1000           │
│ CB used: $80k               │   │ CB used: $81k               │   │ CB used: $80k               │
│ L1 reserve: R               │   │ L1 swap reverts             │   │ L1 reserve: R               │
└─────────────────────────────┘   └─────────────────────────────┘   └─────────────────────────────┘
```

The above is the intended fully atomic flow with required failure propagation and matching settlement. The journal rolls back writes in the reverted frame or span. A router that catches the failure may preserve independent local bookkeeping; it must never mistake an incomplete transfer or empty return for completed payout. Only accepted matched settlement effects should be counted as canonical. Native burn, token mint/burn and risk state must be reconciled together.

## 8. Roles, trust and scope

| Role | Authority |
|---|---|
| Governance | Configure limits, registry, oracle and recovery within defined bounds |
| Emergency guardian (Hydration governance role) | Pause or extend bounded lockdown; cannot raise caps or unpause |
| Oracle publisher | Validated updates only |
| Adapter | Charge its registered asset/route; cannot change limits |
| Signer | Attest valid replay / settlement, reject invalid candidates |

The emergency guardian above is an administration role, not the Wormhole Guardian network and not an EEZ proof signer.

The target threat model is an ordinary application exploit that attempts to drain protocol reserves while the required attestation quorum remains honest. A compromised authorized quorum is a rollup integrity failure, not a compromise of Ethereum consensus. The L2 CB cannot independently constrain false settlement authorized by that quorum. Independent L1 custody caps are a separate optional defense, and remain outside the original native-only spec.

A reserve egress CB does not prevent unbacked issuance, local application losses or arbitrary personal spending. Those are different risks. Per-asset NTT rates and custody controls can complement, but do not replace, the global gross USD policy.

## 9. Original spec vs architecture proposal

| Topic | Original withdrawal spec | Recommended architecture |
|---|---|---|
| ETH enforcement | SYSTEM_ADDRESS gate | Same |
| Token enforcement | Registered egress adapter (phase 2) | NTT EEZTransceiver as mandatory adapter |
| Valuation | Native wei + later fixed weights | Shared USD cap + raw per-asset caps |
| Window | Conservative strict buckets | Same |
| Signer | Same replay + native hard cap | Same |
| Profile | Fresh-genesis rules version 2 | Explicitly version approved new rules; no silent activation |
| L1 independent cap | Out of scope | Separate optional design |

Implement the original ETH gate first, then extend it with the shared USD/accounting policy and mandatory NTT adapters before substantial ERC-20 custody. Preserve the Core pin where possible, and verify engine interception, identical replay, route completion, actual custody amount, rollback and gas recovery with isolated full-stack tests. No changes were implemented here.

## 10. Integration acceptance checklist

Before allowing meaningful custody on either path, test against the actual selected Core, NTT manager and HydrationX execution profile.

| Scenario | Expected result |
|---|---|
| Native deposit, ordinary L2 ETH transfer | No reserve egress charge; native accounting unchanged |
| Native withdrawal | Exact qualifying value charged once; actual matched L1 reserve debit |
| ERC-20 deposit, local ERC-20 transfer or DEX swap | No charge merely for ingress or a local transfer |
| Token withdrawal | Authoritative normalized release amount charged once through registered adapter |
| Combined native + token exits | Both draw from the same gross USD limit |
| Unauthorized adapter, wrong asset ID or route | Reject; no risk charge or release |
| Queued or partial NTT delivery on atomic route | Not successful; required atomic operation reverts |
| Stale or invalid price, stale headroom | Reject affected egress according to policy; unrelated local operations remain usable |
| Revert after successful charge | Journaled CB state and tentative asset changes roll back with failed execution |
| Signer replay, follower derivation and reorg | Same rule/profile, identical state and correct canonical risk counters |
| Emergency pause, governance change | Authorized scope only; deterministic rollback and safe cap/window migration |
| Alternate L1 release mechanism or general remote call | Cannot bypass authenticated custody policy; either forbidden or independently protected |

Reconcile actual accepted L1 payouts and reserve deltas against L2 native/token egress records. Observability and reconciliation are required even when replay passes. The check is not an independent L1-enforced rate limit: a compromised authorized proof quorum is a validity failure, while L1 custody caps are a separate optional design. The [L1 bridge](design.md) document covers proof signer trust and audit status.

**Sources:** supplied `withdraw-circuit-breaker.md` and HydrationX handbook; [HydrationX baseline](https://github.com/galacticcouncil/hydrationX/tree/114b0c7); [pinned EEZ Core](https://github.com/eez-association/eez-core-protocol/tree/84a5b5207880f192a6a5896cbfe0bac5249db47f); [NTT rate limiting](https://wormhole.com/docs/products/token-transfers/native-token-transfers/configuration/rate-limiting/).
