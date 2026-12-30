# L1 remote accounts: EIP-7702 and EEZ

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Draft; not built |
| Audience | Wallet, SDK and contract developers |
| Related | [Bridge design](../bridge/design.md), [circuit breaker](../bridge/circuit-breaker.md) |

Ethereum account execution from HydrationX.

## 1. Architecture

A user already owns assets on Ethereum. They want to make an Ethereum application call from HydrationX without transferring their assets into HydrationX.

Unlike NTT, this is **remote account execution**, not managed token issuance or custody. EEZ provides the cross-chain call; the user must authorize the target-side wallet to spend their assets.

```text
HYDRATIONX L2 — user request
────────────────────────────
┌────────────────────────────────────────────────────────────────┐
│ Alice / L2 application                                         │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 │ signed action
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ CrossChainProxy representing L1 wallet                         │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ EEZL2                                                          │
│ Matched remote call                                            │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ EEZ composition + verification                                 │
│ Candidate, witness and signed proposal                         │
└────────────────────────────────────────────────────────────────┘

ETHEREUM L1 — actual authorized execution
─────────────────────────────────────────
┌────────────────────────────────────────────────────────────────┐
│ EEZ Core / L1 source CrossChainProxy                           │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 │ authenticated L2 caller
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Alice delegated EOA (EIP-7702)                                 │
│ Wallet policy runs in Alice account context                    │
│ Alice-owned ETH and ERC-20 balances                            │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 │ authorized action
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Ethereum token / router / lending contract                     │
│ Spends or receives Alice’s own funds                           │
└────────────────────────────────────────────────────────────────┘
```

No NTT manager or protocol reserve release is needed for ordinary personal spending. The remote wallet is a proposed integration, not an existing HydrationX wallet contract.

## 2. Why does Alice need to authorize the remote account?

Alice has the same EOA address on Ethereum and HydrationX because she uses the same private key. But the two chains have separate state and transaction authorization.

```text
Same address, different account state
─────────────────────────────────────
┌──────────────────────────────────────┐   ┌──────────────────────────────────────┐
│ HydrationX                           │   │ Ethereum                             │
│ Alice: 0x1234                        │   │ Alice: 0x1234                        │
│ Signs L2 transaction                 │   │ Owns actual L1 ETH and tokens        │
└──────────────────────────────────────┘   └──────────────────────────────────────┘

       Alice on L2         L2 CrossChainProxy        L1 source proxy      L1 wallet / contract
            │                       │                       │                       │
            ├─── Signed L2 call ───►│                       │                       │
            │                       ├── EEZ matched call ──►│                       │
            │                       │                       ├──────── CALL ────────►│
            │                       │                       │                       │ msg.sender = L1
            │                       │                       │                       │ source proxy, not
            │                       │                       │                       │ Alice EOA
            │                       │                       │                       │
```

EEZ preserves the source identity via its local proxy representation; it does not grant the proxy the EOA's private key or arbitrary spending authority. Alice's L2 signature is not an Ethereum transaction signature authorizing spending from her normal L1 EOA.

Options to grant authority:

| Approach | What it enables | Limitation |
|---|---|---|
| L1 executor + ERC-20 allowance | Spend an approved token amount | Token approval must be authorized on Ethereum; no native ETH allowance |
| Token permit / Permit2 | Signed token spending authorization | Token/Permit2 setup and L1 domain rules; not universal |
| EIP-7702 delegated EOA | Account-level wallet policy for tokens and native ETH | Requires L1 delegation setup and secure wallet code |
| User-owned proxy custody | Execute using assets actually held by proxy | Changes custody/account arrangement; validate proxy funding and initialization semantics |

## 3. EIP-7702 delegation and permissions

EIP-7702 lets an Ethereum EOA delegate code execution to a wallet implementation. It does not change the account's owner or transfer assets to a separate vault. The wallet code operates in the EOA's account context.

### Phase A — Authorize the delegation (Ethereum setup)

Imagine Alice's Ethereum address is `0xA1…` and the approved wallet implementation is already deployed at `0xW1…`. These are symbolic addresses.

```text
Step 1 — off-chain authorization and submission
───────────────────────────────────────────────
        Alice wallet           Sponsor / L1 submitter            Ethereum L1
              │                           │                           │
              │ Sign chain ID,            │                           │
              │ implementation, nonce     │                           │
              ├──────────────────────────►│                           │
              │                           │ Construct type-4 set-code │
              │                           │ tx with                   │
              │                           │ authorization_list; fund  │
              │                           │ gas                       │
              │                           ├─── Submit Ethereum tx ───►│
              │                           │                           │

Step 2 — Ethereum applies the EIP-7702 authorization
────────────────────────────────────────────────────
┌────────────────────────────────────────────────────────────────┐
│ Ethereum execution engine                                      │
│ Recover Alice authority                                        │
│ Check chain ID, nonce and account eligibility                  │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 │ valid authorization
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Write delegation indicator                                     │
│ Alice.code = 0xef0100 || 0xW1…                                 │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Continue transaction execution                                 │
└────────────────────────────────────────────────────────────────┘
```

The delegation authorization is signed by Alice, while the outer transaction can be submitted by a funded sponsor. The Ethereum execution client validates and processes the authorization, before executing the outer transaction's destination call. Invalid authorization tuples can be skipped, so check the resulting delegation rather than assuming a successful outer receipt proves that setup succeeded.

This is **Ethereum protocol behavior**. Neither an L2 transaction nor the EEZ contracts can install delegation by making an ordinary contract CALL. A Composer could potentially coordinate setup with an operation only if its transaction/bundling support and execution context permit it; that is unverified in HydrationX. Safest initial architecture: establish and verify delegation on Ethereum beforehand, then use it for subsequent operations.

EIP-7702's processed delegation is not automatically rolled back if the outer transaction's normal execution fails. Revocation or replacement uses the L1 authorization mechanism again.

### Phase B — What has changed in Alice's Ethereum state?

```text
┌──────────────────────────────────────┐   ┌──────────────────────────────────────┐
│ BEFORE                               │   │ AFTER                                │
│ Alice: 0xA1…                         │   │ Alice: 0xA1…                         │
│ ETH balance: 2                       │   │ ETH balance: 2                       │
│ Account code: empty                  │   │ Code: 0xef0100 || W1                 │
└──────────────────────────────────────┘   └──────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────────┐
│ Delegation indicator points to 0xW1…                             │
│ Wallet implementation: execute / authorization                   │
└──────────────────────────────────────────────────────────────────┘

Ethereum USDT contract: balances[Alice] = 1000 (unchanged)
Ethereum WETH contract: balances[Alice] = 0    (unchanged)
```

The account retains its address, balance and storage. ERC-20 balances are still stored in the token contracts under Alice's address. The stored delegation indicator tells Ethereum to load the implementation's bytecode when executing a call to Alice.

### What is the HydrationRemoteWallet implementation?

Proposed: deploy one reviewed, reusable Solidity implementation on Ethereum, for example `HydrationRemoteWallet.sol`. It is **code**, not a shared user vault. Each user independently delegates their own Ethereum EOA to that implementation using EIP-7702. Each account keeps its own ETH, ERC-20 balances, storage and wallet permissions.

```text
ETHEREUM L1 — separate account contexts

┌──────────────────────────────┐    ┌──────────────────────────────┐
│ Alice EOA: 0x1234…           │    │ Bob EOA: 0xB0B…              │
│ ETH and ERC-20 balances      │    │ ETH and ERC-20 balances      │
│ Alice wallet permissions     │    │ Bob wallet permissions       │
│ Delegation → implementation  │    │ Delegation → implementation  │
└───────────────┬──────────────┘    └───────────────┬──────────────┘
                │                                   │
                └─────────────────┬─────────────────┘
                                  ▼
            ┌──────────────────────────────────────────┐
            │ HydrationRemoteWallet.sol                │
            │ Shared implementation code               │
            │ Verify authorization + execute CALL      │
            └──────────────────────────────────────────┘

When Alice is called, code runs with address(this) = Alice.
When Bob is called, code runs with address(this) = Bob.
The implementation address does not hold their funds.
```

The proposed interface would accept a destination, native value, calldata and authorization. A plain native ETH transfer needs an empty calldata argument; an ERC-20 transfer encodes the token's `transfer` call.

```solidity
// Illustrative execution skeleton ONLY, not deployable wallet code.
// Authentication, nonce/expiry, target/value policy, initialization,
// reentrancy, replay and result validation require their own design.
function execute(
    address target,
    uint256 value,
    bytes calldata data,
    bytes calldata authorization
) external returns (bytes memory result) {
    // Resolve the authenticated EEZ caller (and user action).
    // For a direct same-address L2 user, the expected source proxy
    // represents (HydrationX rollup ID, address(this)).
    _authorizeAndConsume(target, value, data, authorization);

    (bool ok, bytes memory out) = target.call{value: value}(data);
    if (!ok) revert ExecutionFailed(out);
    return out;
}
```

The authorization helper is deliberately unspecified: it must verify the configured EEZ manager/proxy, authenticated source identity and action policy, not just compare a caller-supplied address or rely on `tx.origin`. A shared router cannot be given unconditional spending access. A single immutable implementation can serve many users, but any weakness in its code could affect all delegating accounts; the code and its deployment policy need independent review.

For an ordinary direct same-address remote action, current EEZ documentation exposes `computeCrossChainProxyAddress(originalAddress, originalRollupId)`. The expected L1 caller can be derived using the user's own EOA address and HydrationX routing ID, **provided** the pinned implementation and registered manager enforce that origin. Confirm exact ABI and trusted deployment; do not make deterministic address derivation alone the entire wallet security policy.

### Phase C — Where exactly is EIP-7702 enforced on subsequent calls?

```text
┌────────────────────────────────────────────────────────────────────┐
│ EEZ Core                                                           │
│ Execute on behalf of authenticated L2 caller                       │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ L1 source CrossChainProxy                                          │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   │ CALL Alice: execute(...)
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ Ethereum execution engine                                          │
│ Read code at Alice                                                 │
│ Recognize 0xef0100 indicator                                       │
│ Load code at 0xW1…                                                 │
│ Execute in Alice account context                                   │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ Wallet implementation                                              │
│ address(this) = Alice on Ethereum                                  │
│ msg.sender = L1 source proxy                                       │
│ Validate signature, nonce, deadline, target                        │
│ Validate amount, recipient and call value                          │
└──────────────────────────────────┬─────────────────────────────────┘
                                   │
                                   │ authorized CALL
                                   ▼
┌────────────────────────────────────────────────────────────────────┐
│ Ethereum token / router                                            │
│ Sees Alice as caller                                               │
└────────────────────────────────────────────────────────────────────┘
```

The EVM enforces delegation resolution. The wallet code enforces the spending policy. The destination token or router sees a call from Alice's account, not the L1 source proxy, if the wallet makes a normal CALL.

If Alice has no delegation, an ordinary zero-value CALL to her empty-code EOA can succeed without executing any wallet logic. A successful low-level CALL is therefore not sufficient evidence that the desired swap took place. The application must verify authorized delegation/context and the expected execution result. The composer must simulate against the correct L1 code and state.

### Phase D — Can we just accept every call from 0x1234?

Yes, **as a deliberate wallet policy**, Alice could authorize a particular trusted HydrationX identity to initiate actions in her Ethereum account. But EIP-7702 is the delegation mechanism, not the authorization rule. There is no built-in `origin == 0x1234` cross-chain privilege.

Example: Alice's L2 identity and Ethereum account are both `0x1234…`. Upon first-use onboarding, she installs a reviewed wallet implementation and authorizes a particular EEZ source identity:

- **Source rollup:** the registered HydrationX routing ID, not merely an EVM chain ID.
- **Source account:** Alice's HydrationX address `0x1234…` for direct account control, or a deliberately approved L2 router with additional action authorization.
- **L1 caller:** the authentic EEZ source proxy corresponding to that remote identity. Resolve and verify this through the pinned EEZ scheme. Do not trust an arbitrary caller-supplied address or claimed chain ID.
- **Destination:** Alice's delegated EOA on Ethereum. The wallet verifies its own configuration and the authenticated origin, then checks the specific action policy.

At runtime, the wallet sees:

| Field / identity | Value in our remote action | What it means |
|---|---|---|
| L2 authenticated source | HydrationX + Alice (or an L2 router) | Source preserved by the EEZ transport |
| L1 `msg.sender` inside Alice's wallet | Authentic L1 source proxy | Immediate L1 caller, not necessarily Alice |
| L1 `tx.origin` | L1 transaction's outer sender (e.g. funded poster) | Not the authenticated HydrationX user |
| L1 `address(this)` executing wallet code | Alice's EOA `0x1234…` | Native ETH and token balances remain Alice's |
| `msg.sender` inside downstream token/router | Alice's EOA when she makes a normal CALL | Allows action from her own account |

**Do not authorize on `tx.origin`.** It is the Ethereum transaction sender, which may be the EEZ poster, and it is not a trusted representation of the L2 origin.

```text
       Alice on L2         L1 EEZ source proxy     Alice delegated EOA         L1 Uniswap
            │                       │                       │                       │
            │ Authenticated remote  │                       │                       │
            │ action                │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Source = HydrationX + │                       │
            │                       │ Alice                 │                       │
            │                       │ CALL execute(action)  │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       │ EVM loads delegate    │
            │                       │                       │ code; msg.sender =    │
            │                       │                       │ proxy                 │
            │                       │                       │ Verify authorized     │
            │                       │                       │ origin and action     │
            │                       │                       │ policy                │
            │                       │                       │ Authorized swap CALL  │
            │                       │                       ├──────────────────────►│
            │                       │                       │                       │ msg.sender = Alice
            │                       │                       │◄──── Amount out ──────┤
            │                       │◄── Matched result ────┤                       │
            │                       │                       │                       │
```

An implementation can support either of these policy modes:

| Mode | Authorization | Recommendation |
|---|---|---|
| Direct remote control | Trust only Alice's authenticated EEZ source identity on the specific rollup; require the call to be attributable to Alice's direct authorized transaction | Can provide a simple one-signature remote action after onboarding, if the full source-identity guarantee is verified |
| Application/router control | A registered router is the actual L2 caller, so any Alice-specific action must be independently authorized and bound to Alice, target, amount, nonce, deadline and recipient | Preferred for shared routers; never make a public router an unrestricted wallet controller |
| Session permission | Alice pre-authorizes bounded target/selector/value/recipient rules and expiry; wallet enforces them | Useful for frequent operations; support revocation and strict bounds |

An EIP-7702 delegation by itself allows an account's delegate code to be invoked by anyone; that is why the wallet must reject unauthorized actions. A blanket permission to a trusted source can deliberately grant broad spending control, but if that source is a public application or has upgrade/bypass vulnerabilities, it can expose Alice's personal funds. Even direct remote control depends on the integrity of the rollup attestation and EEZ source-authentication path. Do not give an arbitrary source unlimited wallet access.

Illustrative wallet-side interface and policy (not a finished Solidity implementation):

```text
execute(action, authorization):
    authenticate immediate EEZ caller against trusted proxy policy
    bind source to expected HydrationX rollup and approved identity
    authorize action:
        direct user-authorized source OR
        valid account signature / scoped session permission
    verify destination account, chain, target, value, calldata,
           nonce, expiry, recipient and execution limits
    consume replay protection in journaled wallet state
    execute CALL from Alice's account, propagate failure
    validate expected result where required
```

Actual source identity resolution must use the audited EEZ contracts/semantics and the selected deployment's registration. If the wallet receives a call from an unauthorized or forged proxy, it rejects it; if the request is valid, the downstream contract sees Alice as caller. An ordinary unauthenticated CALL to Alice's account does not become an authorized action merely because code is installed.

When using an L2 router in our SDK, verify which source address actually becomes the L1 proxy. The router's address may be the authenticated identity rather than Alice's. Bind the user action separately instead of confusing the end user with the immediate contract caller.

### Four authorization layers (do not mix them)

| Authorization | Signed / authenticated by | Checked by | Purpose |
|---|---|---|---|
| L2 transaction | Alice's L2 wallet | L2 execution engine | Authorize the HydrationX operation |
| Delegation authorization | Alice, with L1 chain ID and account nonce | Ethereum EIP-7702 rules | Install or replace code delegation |
| Wallet action authorization | Alice or authorized session policy | Delegated wallet code | Authorize spending a particular amount or action |
| EEZ settlement attestation | Configured proof signer quorum | EEZ L1 verifier | Authorize verified rollup execution / matching settlement |

The delegation signature is not an unlimited spending authorization for all future messages. An action may be independently signed or permitted by a tightly scoped previously installed wallet policy. Bind the action to the intended L1 chain/account, target, calldata, value, recipient, nonce and deadline. Authenticate the expected EEZ source identity (which may be an L2 router, not Alice directly), not just an arbitrary caller.

## 4. Hydration SDK — First-use onboarding and subsequent remote execution

The SDK must orchestrate the Ethereum delegation setup before attempting an EEZ operation that depends on the delegated account. In the normal case, this setup is a one-time transaction on Ethereum. The user can later initiate remote execution through HydrationX without installing the same delegation again.

### 4.1 First interaction: two operations across two chains

```text
                     ┌────────────────────────────────────────────────┐
                     │ Hydration SDK                                  │
                     │ eth_getCode(Alice, Ethereum block)             │
                     │ Check expected code + wallet policy            │
                     └────────────────────────┬───────────────────────┘
                                              │
                                              │
                     ┌────────────────────────┴───────────────────────┐
                     │                                                │
                     ▼                                                ▼
┌────────────────────────────────────────┐       ┌────────────────────────────────────────┐
│ NO DELEGATION / APPROVED REPLACEMENT   │       │ EXPECTED DELEGATION ACTIVE             │
│ Alice signs EIP-7702 authorization     │       │ Verify wallet policy                   │
└────────────────────┬───────────────────┘       └────────────────────┬───────────────────┘
                     │                                                │
                     ▼                                                ▼
┌────────────────────────────────────────┐       ┌────────────────────────────────────────┐
│ Funded L1 submitter                    │       │ No new type-4 transaction              │
│ Submit type-4 Ethereum tx              │       │ Use existing authorized wallet         │
└────────────────────┬───────────────────┘       └────────────────────┬───────────────────┘
                     │                                                │
                     ▼                                                │
┌────────────────────────────────────────┐                            │
│ Ethereum execution                     │                            │
│ Install delegation                     │                            │
│ Initialize wallet policy safely        │                            │
└────────────────────┬───────────────────┘                            │
                     │                                                │
                     ▼                                                │
┌────────────────────────────────────────┐                            │
│ Verify actual code and wallet policy   │                            │
└────────────────────┬───────────────────┘                            │
                     │                                                │
                     │                                                │
                     │                                                │
                     └────────────────────────┬───────────────────────┘
                                              │
                                              ▼
    ┌──────────────────────────────────────────────────────────────────────────────────┐
    │ SDK builds the remote action                                                     │
    │ Alice signs wallet action + L2 transaction                                       │
    └─────────────────────────────────────────┬────────────────────────────────────────┘
                                              │
                                              ▼
    ┌──────────────────────────────────────────────────────────────────────────────────┐
    │ HYDRATIONX L2: submit signed L2 request                                          │
    │ CrossChainProxy → EEZL2 → compose / verify / settle                              │
    └─────────────────────────────────────────┬────────────────────────────────────────┘
                                              │
                                              ▼
    ┌──────────────────────────────────────────────────────────────────────────────────┐
    │ ETHEREUM L1: source proxy calls Alice EOA                                        │
    │ Wallet validates action and executes                                             │
    └──────────────────────────────────────────────────────────────────────────────────┘
```

If Alice delegates to a different or unsupported implementation, stop and request explicit authorization for any replacement. A nonempty account code is insufficient to establish the wallet's compatibility. Check the expected delegation indicator, implementation and any required initialization or session permissions. For safe setup, the SDK and wallet must prevent unauthorized initialization and bind the policy to Alice's consent.

For the initial rollout, use the sequential approach. Wait for the delegation to appear in an Ethereum state that the Composer can simulate against. Recheck the delegation and relevant wallet policy immediately before preparing the L2 operation. A failed setup must not lead to an unchecked call to an empty-code EOA.

### 4.2 First interaction versus subsequent interactions

| Step | First interaction, no delegation | Subsequent interaction, valid delegation |
|---|---|---|
| Check Ethereum delegation and wallet state | Yes | Yes |
| Request EIP-7702 authorization | Yes | No |
| Submit Ethereum type-4 setup transaction | Yes | No |
| Initialize or configure wallet policy | If required | If changed, expired or missing |
| Authorize remote action | Yes | Yes (or valid scoped session policy) |
| Sign and submit L2 operation | Yes | Yes |
| EEZ simulation and settlement | Yes | Yes |

Delegation remains installed until replaced or revoked using Ethereum's authorization mechanism. It is independent of the permissions for individual swaps or transfers. A delegation authorization grants the implementation code execution in Alice's account context, while the wallet's action authorization restricts what that code may execute. The L2 transaction signature authenticates the HydrationX transaction.

### 4.3 Can the SDK batch setup and the first EEZ action?

The SDK can present both operations via a single application workflow. A possible optimization is for the Composer to receive the setup and remote action together and propose an ordered same-block Ethereum bundle.

```text
┌────────────────────────────────────────┐     ┌────────────────────────────────────────┐
│ Alice signs EIP-7702 authorization     │     │ Alice signs remote wallet action       │
│ L1 implementation, chain ID, nonce     │     │ + HydrationX L2 transaction            │
└────────────────────┬───────────────────┘     └────────────────────┬───────────────────┘
                     │                                              │
                     └──────────────────────┬───────────────────────┘
                                            │
                                            ▼
                   ┌────────────────────────────────────────────────┐
                   │ Hydration SDK                                  │
                   │ Composer / funded L1 submitter (proposed)      │
                   └────────────────────────────────────────────────┘

Proposed ordered same-block execution — not one transaction
───────────────────────────────────────────────────────────
┌──────────────────────────────────────────────────────────────────────────────────┐
│ Simulate in order: setup → remote action                                         │
└─────────────────────────────────────────┬────────────────────────────────────────┘
                                          │
                                          ▼
┌──────────────────────────────────────────────────────────────────────────────────┐
│ Ethereum block: TX1 (type 4)                                                     │
│ Install delegation; initialize wallet policy                                     │
└─────────────────────────────────────────┬────────────────────────────────────────┘
                                          │
                                          ▼
┌──────────────────────────────────────────────────────────────────────────────────┐
│ Ethereum block: TX2 (EEZ settlement)                                             │
│ L1 proxy invokes delegated EOA                                                   │
│ Wallet verifies action and executes swap                                         │
└──────────────────────────────────────────────────────────────────────────────────┘
```

This is a proposed bundling path. EEZ upstream describes coordinating L1 transactions and settlement in a single block ([eez-rollup0](https://github.com/eez-association/eez-rollup0)). Support for EIP-7702 setup in the HydrationX Composer, ordered simulation of its state changes, the necessary pre-state for proof replay and builder inclusion guarantees must be verified before depending on this approach.

Same-block execution does not, by itself, guarantee atomic rollback across the two Ethereum transactions. If TX1 succeeds and TX2 fails, delegation can remain installed. Even if a type-4 transaction combines authorization and ordinary execution, Ethereum's processed delegation is retained when the later execution reverts. The wire transaction types also matter: a type-4 authorization transaction and a type-3 blob transaction are distinct transaction formats. Do not assume a blob-carrying settlement post can simply include an authorization list. Default to the separate, verified setup flow until the integration is tested.

### 4.4 Proposed SDK interface

Expose a single high-level SDK operation to the UI (illustrative API):

```typescript
await sdk.remoteAccount.execute({
  account: alice,
  chain: ethereum,
  target: uniswapRouter,
  data: swapCalldata,
});
```

The implementation should resolve and verify the wallet implementation, prompt for delegation only when actually required, safely initialize or validate authorization policy, arrange L1 gas sponsorship or user-paid setup, construct the authorized remote call, and submit it through HydrationX's EEZ path. Return separate setup and execution status, including whether delegation was installed if execution subsequently failed. Retrying an unsuccessful swap should discover the existing delegation instead of blindly submitting another setup transaction.

**Result:** one first-use onboarding workflow, followed by ordinary remote L2 interactions. One SDK operation can involve multiple chain transactions and signatures. The initial sequential SDK flow does not require the Composer to gain new type-4 bundling support.

---

## 5. Example: Ethereum USDT → Uniswap → WETH on Ethereum

Alice has 1,000 original USDT on Ethereum. Her L1 delegation is already active. From the HydrationX app, she wants to swap to WETH and keep the result on Ethereum.

### 5.1 Preparation, simulation and replay (off-chain)

```text
Phase A — candidate composition (not Ethereum settlement)
─────────────────────────────────────────────────────────
          Alice              Composer front          Sequencer / EVM             Witness
            │                       │                       │                       │
            │ Signed remote request │                       │                       │
            │ + wallet auth         │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Simulate L2 request   │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       │ Router / proxy calls  │
            │                       │                       │ EEZL2                 │
            │                       │ Remote call           │                       │
            │                       │ encountered           │                       │
            │                       │◄──────────────────────┤                       │
            │                       │ Simulate L1 proxy →   │                       │
            │                       │ Alice; resolve        │                       │
            │                       │ delegation; simulate  │                       │
            │                       │ swap                  │                       │
            │                       │ Prepared call table   │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       │ Execute candidate     │
            │                       │                       ├─ Accessed pre-state ─►│
            │                       │◄─ Block and roots ────┤                       │
            │                       │◄──────────────────────┼─── Witness inputs ────┤
            │                       │                       │                       │

Phase B — independent verification
──────────────────────────────────
            Composer                      Proof signer
                │                               │
                │ Proposal + transactions +     │
                │ witness                       │
                ├──────────────────────────────►│
                │                               │ Replay L2 rules; verify
                │                               │ settlement data
                │ Verified digest + signature   │
                │◄──────────────────────────────┤
                │                               │
```

The Composer front receives and holds the signed cross-chain request. The L2 proxy does not directly make a network RPC to the Composer. The off-chain simulation observes the requested remote call and prepares its execution-table result; the proof signer checks the L2 replay and settlement data. Actual L1 execution has not occurred yet.

### 5.2 Real execution on Ethereum

```text
Actual Ethereum settlement (delegation already active)
──────────────────────────────────────────────────────
    Composer / poster           EEZ Core             L1 source proxy            Alice EOA
            │                       │                       │                       │
            │ L1 post + verified    │                       │                       │
            │ signatures            │                       │                       │
            ├──────────────────────►│                       │                       │
            │                       │ Verify entries        │                       │
            │                       │ Execute matched call  │                       │
            │                       ├──────────────────────►│                       │
            │                       │                       ├─ CALL execute(...) ──►│
            │                       │                       │                       │ EVM resolves
            │                       │                       │                       │ EIP-7702; wallet
            │                       │                       │                       │ verifies auth and
            │                       │                       │                       │ calls target
            │                       │                       │◄────── Result ────────┤
            │                       │◄────── Result ────────┤                       │
            │                       │ Check and consume     │                       │
            │                       │ matched entry         │                       │
            │◄──── L1 receipt ──────┤                       │                       │
            │                       │                       │                       │

┌──────────────────────────────────────────────────────────────────────────────────┐
│ Deriver / follower                                                               │
│ Reconcile canonical L1 settlement with accepted L2 state                         │
└──────────────────────────────────────────────────────────────────────────────────┘
```

*Expand the wallet's action calls:

```text
     Alice delegated EOA             Original USDT               Uniswap Router
              │                            │                            │
              ├── approve(router, 1000) ──►│                            │
              │◄──────── Success ──────────┤                            │
              │ swap(1000, minOut, Alice)  │                            │
              ├────────────────────────────┼───────────────────────────►│
              │                            │ transferFrom Alice to pool │
              │                            │◄───────────────────────────┤
              │                            ├───────── Success ─────────►│
              │                            │                            │ Swap via pool; pay WETH to
              │                            │                            │ Alice
              │◄───────────────────────────┼─── amountOut / result ─────┤
              │                            │                            │
```

The L1 source proxy is the caller into the account. The actual ERC-20 approval and swap occur **from Alice's Ethereum account** under the delegated wallet policy, not from HydrationX's vaults. The user may authorize an exact or bounded approval and the required swap/recipient, including minimum output and deadline. The actual outcome must match the candidate/settlement conditions.

### 5.3 Accounting before and after

Illustrative 0.4 WETH output, ignoring gas, fees and slippage:

| Ledger | Before | After |
|---|---:|---:|
| Alice's original Ethereum USDT | 1,000 | 0 |
| Alice's original Ethereum WETH | 0 | 0.4 |
| Managed hUSDT supply | Unchanged | Unchanged |
| Hydration L1 USDT/WETH reserves | Unchanged | Unchanged |
| CB reserve egress usage | Unchanged | Unchanged |

No hUSDT is minted or burned and no NTT vault is involved. If Alice only wants an Ethereum-to-Ethereum swap, a direct L1 transaction may be simpler.

### 5.4 Can Alice also spend native ETH?

Yes, once authorized wallet code is running in Alice's own L1 context, it can send her native ETH using a normal value call. This is different from withdrawing native ETH that is held in EEZ Core's rollup reserve.

```text
┌──────────────────────────────────────────────────────────────────┐
│ Alice signed L2 request                                          │
│ EEZ action may carry zero ETH                                    │
└─────────────────────────────────┬────────────────────────────────┘
                                  │
                                  ▼
┌──────────────────────────────────────────────────────────────────┐
│ Alice delegated Ethereum account                                 │
│ Wallet verifies action permission                                │
└─────────────────────────────────┬────────────────────────────────┘
                                  │
                                  │ CALL{value: 1 ETH}
                                  ▼
┌──────────────────────────────────────────────────────────────────┐
│ Recipient receives Alice’s actual L1 ETH                         │
│ No L2 burn, NTT, or reserve debit                                │
└──────────────────────────────────────────────────────────────────┘
```

#### Example: Alice sends 1 ETH on Ethereum from a HydrationX transaction

Assume Alice's EOA is `0x1234…` on both chains. Her Ethereum account has 10 ETH and has already installed an approved wallet delegation. She wants to pay Bob 1 ETH on Ethereum. The user signs the L2 call to the proxy representing her own Ethereum account, whose calldata requests the wallet action `execute(Bob, 1 ether, emptyBytes, authorization)`. The **cross-chain call itself carries zero native value** because the wallet pays out of Alice's existing L1 balance; it is not an ETH withdrawal from the rollup.

```text
HYDRATIONX L2 — candidate execution
────────────────────────────────────────────────────────────────────────────
    Alice (L2)            L1-account proxy             EEZL2
        │                        │                        │
        │ execute(Bob, 1 ETH,    │                        │
        │ empty data, auth)      │                        │
        │ outer msg.value = 0    │                        │
        ├───────────────────────►│                        │
        │                        │ Remote call to Alice   │
        │                        ├───────────────────────►│
        │                        │  Matched candidate     │
        │                        │◄───────────────────────┤
        │◄── Candidate result ───┤                        │
        │                        │                        │

              Composer prepares L1-state simulation
              Witness → proof signer quorum → L1 post

════════════════════════════════════════════════════════════════════════════

ETHEREUM L1 — actual matched settlement
────────────────────────────────────────────────────────────────────────────
    EEZ Core            L1 source proxy          Alice EOA             Bob
        │                       │                     │                 │
        │ Execute matched call  │                     │                 │
        ├──────────────────────►│                     │                 │
        │                       │ CALL execute(...)   │                 │
        │                       ├────────────────────►│                 │
        │                       │                     │ Resolve code    │
        │                       │                     │ Verify policy   │
        │                       │                     │ CALL{1 ETH}     │
        │                       │                     ├────────────────►│
        │                       │                     │◄──── Success ───┤
        │                       │◄────── Result ──────┤                 │
        │◄───── Matched result ─┤                     │                 │
        │                       │                     │                 │
```

The source proxy on Ethereum represents the **actual authenticated L2 caller**. The target proxy on HydrationX represents Alice's **L1 account**. These are different proxy identities. During real L1 execution, the wallet code runs at Alice's address, so the final CALL spends Alice's L1 ETH. No remote proxy takes custody of the 1 ETH.

| Ledger (ignoring gas and fees) | Before | After |
|---|---:|---:|
| Alice's original Ethereum ETH | 10 ETH | 9 ETH |
| Bob's Ethereum ETH | 0 ETH | 1 ETH |
| Alice's HydrationX ETH | Unchanged | Unchanged |
| EEZ native ETH rollup reserve | Unchanged | Unchanged |
| NTT supply and custody | Unchanged | Unchanged |
| Reserve egress CB usage | Unchanged | Unchanged |

For USDT on Ethereum, invoke the same wallet interface with the original L1 USDT contract as the target, value = 0 and encoded `transfer(Bob, amount)` calldata. The wallet must validate the appropriate token return/result semantics. For native ETH use a normal CALL with enough gas, not a fixed-stipend transfer to a cross-chain proxy.

This direct account path is separate from L2 bridging. No new EIP-7702 delegation transaction is needed for each action while the authorized implementation and permissions remain valid.

## 6. Gas and fees

```text
┌────────────────────────────────────────────────────────────────┐
│ Alice authorizes L2 transaction and fee                        │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Composer                                                       │
│ Estimate remote execution                                      │
│ Post via funded Ethereum account                               │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Ethereum                                                       │
│ Actual L1 transaction consumes gas                             │
└────────────────────────────────┬───────────────────────────────┘
                                 │
                                 ▼
┌────────────────────────────────────────────────────────────────┐
│ Alice wallet execution                                         │
│ Pays from personal funds only if authorized                    │
└────────────────────────────────────────────────────────────────┘
```

The L1 poster pays actual Ethereum gas for its submitted transaction; L2 execution and fee recovery are separate. If Alice or a sponsor directly submits an L1 transaction, its funded sender pays that transaction's gas.

For example, at an illustrative 20 Gwei on L1, 150,000 gas costs 0.003 ETH; 100,000 gas at 0.01 Gwei on L2 costs 0.000001 ETH, before overhead and data fees. L1 computation does not become cheap because it is invoked from L2. Exact HydrationX reimbursement mechanisms must be verified; bound remote gas and recover costs so the posting account cannot be drained by cheap L2 requests.

## 7. Interfaces

| Component | Purpose | Status |
|---|---|---|
| `CrossChainProxy` | Represent remote chain/address identity | Existing EEZ Core |
| EIP-7702 authorization | Install/revoke delegated code on Ethereum | Ethereum standard |
| `HydrationRemoteWallet.sol` | Shared implementation code; authorized execution in each delegating EOA context | Proposed |
| L2 action router | Compose calls with expected result and fee limits | Proposed |
| Wallet execution interface | `execute(target, value, data, authorization)` | Illustrative, not final ABI |

The wallet is not a protocol asset manager. It must not be given unrestricted access to Hydration custody, or become an alternate path to release protected reserves without the [circuit breaker](../bridge/circuit-breaker.md). Native ETH in a user's Ethereum account is their own ETH; native ETH withdrawn from the rollup reserve uses the separate [EEZ native ETH path](../bridge/design.md#2-native-eth--existing-eez-path).

## 8. Security and implementation decisions

EIP-7702 is an Ethereum standard, not an audit of Hydration's delegated wallet. The proposed wallet, its immutable/upgrade policy, SDK initialization, authenticated EEZ proxy verification, scoped permissions and fee settlement must be independently reviewed. A standard EIP does not guarantee safe code deployed behind the delegation. Verify state after a setup receipt, avoid unauthorized initialization and require a deliberate authorization for replacement. Treat an authorized EEZ quorum and the configured proxy rules as part of the trust model; use the least wallet authority needed.

| Component | Status / work |
|---|---|
| EEZ remote call + source proxy | Upstream Core audited by Nethermind, final report 10 Dec 2026; verify exact HydrationX dependency pin, caller derivation and entry checks |
| EIP-7702 | Ethereum-level delegation; no automatic cross-chain spending policy |
| Hydration remote wallet | Proposed wallet implementation and permission model |
| SDK | Proposed first-use type-4 setup, verified delegation, action building and submission |
| Shared application router | Proposed; never trust it as equivalent to Alice without a verified user policy |
| Bridge breaker | Protects protocol reserves, not Alice's independent personal balance |

The bridge design and its audit status are described in [L1 bridge](../bridge/design.md). Its shared reserve protection belongs in [Circuit breaker](../bridge/circuit-breaker.md), not in every delegated personal wallet.

**Sources:** HydrationX handbook and design discussion; [Nethermind EEZ Core security review, 10 December 2026](https://www.nethermind.io/audits/eez-core-protocol); [EEZ Core protocol](https://github.com/eez-association/eez-core-protocol); [EIP-7702](https://eips.ethereum.org/EIPS/eip-7702).
