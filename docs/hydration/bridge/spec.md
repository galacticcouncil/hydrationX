# ERC-20 bridge over EEZ: NTT route specification

| Field | Value |
| --- | --- |
| Type | Specification |
| Status | Draft; one test route on Sepolia, none in production |
| Audience | Contract, keeper and deployment developers |
| Code | `bridge/src/ntt/`, `bridge/script/ntt/`, `bridge/test/ntt/` |
| Verified at | `114b0c76` plus working tree; forge tests only |
| Related | [Design](design.md), [lookup-only entries](../architecture/lookup-only-entries.md), [circuit breaker](circuit-breaker.md), [security review](../../audits/2026-12-30-ntt-eez-transceiver/README.md), [Sepolia run](../../audits/2026-12-30-ntt-route-sepolia/README.md) |

The contracts and tests exist. One test route runs on Sepolia
([run record](../../audits/2026-12-30-ntt-route-sepolia/README.md)). The
route is not ready for production custody. The [open items](#11-open-items)
list what must happen first. The [design](design.md) gives the
rationale; this document specifies what the code in `bridge/` must do.

Requirement keywords (MUST, MUST NOT, SHOULD) are used as in RFC 2119. Because
the document is a draft, they record the intended contract, not an accepted
one.

## 1. Scope

The route moves standard ERC-20 tokens between Ethereum and the HydrationX L2:

- **Ethereum** holds the original tokens. Each asset has its own NTT manager in
  LOCKING mode.
- **The L2** holds a representation token for each asset (hUSDT, hUSDC, ...).
  Each has its own NTT manager in BURNING mode, which is the token's only
  minter.
- **Transport** is EEZ: each manager has exactly one `EEZTransceiver`, which
  sends NTT messages to its counterpart through an EEZ cross-chain proxy call.
  No Wormhole guardians, VAAs or relayers are involved.

Out of scope:
- native ETH, which stays on the existing EEZ path;
- the circuit breaker;
- application routers;
- fee-on-transfer, rebasing and hook-bearing tokens, except USDT's optional
  transfer fee, whose cost the recipient bears;
- a route that combines EEZ with another NTT transport.

## 2. Components

| Component | Source | Per asset, per side |
| --- | --- | --- |
| `NttManagerNoRateLimiting` | Upstream NTT, unmodified ([pin](#9-dependency-and-build)) | One, behind an ERC1967 proxy |
| `EEZTransceiver` | [bridge/src/ntt/](../../../bridge/src/ntt/): `EEZTransceiver.sol`, `EEZTransceiverState.sol`, `IEEZTransceiver.sol` | One, behind an ERC1967 proxy |
| `BridgedToken` | [bridge/src/ntt/BridgedToken.sol](../../../bridge/src/ntt/BridgedToken.sol) | L2 only |
| Deployment steps | [bridge/script/ntt/](../../../bridge/script/ntt/) | — |

The route **MUST** use `NttManagerNoRateLimiting`, not the standard
`NttManager`.
- Its queue functions revert and its rate-limit checks never queue, which atomic
  delivery requires ([section 6](#6-atomic-completion)).
- The standard manager is 26,919 bytes at runtime with this project's settings,
  over the 24,576-byte EIP-170 limit. `NttManagerNoRateLimiting` is 20,979
  bytes.

There is no on-chain asset registry. A route is the set of addresses the
deployment records:
- original token and L1 manager,
- L2 token and L2 manager,
- both transceivers,
- token decimals,
- the L2's NTT chain ID and EEZ rollup ID.

`EEZTransceiver` follows NTT's split of the Wormhole transceiver:
- `EEZTransceiverState` holds the immutables, the peer transceiver, the
  sent-message record and the upgrade checks;
- `EEZTransceiver` sends, receives and redelivers.

`IEEZTransceiver` declares the external functions, events and errors of both.
The shared EEZ call helpers (`DeliveryReceipt`, `IProxyRegistry`) are in
`bridge/src/eez/`.

## 3. Wire format

The sending transceiver calls `receiveMessage(bytes)` on its peer through
the peer's EEZ proxy. The argument is NTT's `TransceiverMessage`, encoded by
`TransceiverStructs.encodeTransceiverMessage`:

| Field | Size | Value |
| --- | --- | --- |
| prefix | 4 | `0x9945455A` (`0x99` + "EEZ") |
| source manager | 32 | Sending manager, left-padded address |
| recipient manager | 32 | Peer manager, left-padded address |
| manager payload length | 2 | Big-endian |
| manager payload | variable | `NttManagerMessage`: sequence, sender, `NativeTokenTransfer` |
| transceiver payload length | 2 | 0 on a first send, 20 on a redelivery |
| transceiver payload | 0 or 20 | Empty on a first send; the `redeliver` caller's address on a redelivery |

The receiving transceiver ignores the transceiver payload, and NTT's message
digest does not cover it. It exists only to make each redelivery's proxy call
unique to its caller ([section 7](#7-failure-semantics)).

The receiving transceiver **MUST** reject:
- another prefix,
- trailing bytes,
- a manager payload that is not an NTT token transfer,
- a recipient that is not an EVM address.

The manager enforces the last two when it executes the transfer.

It **MUST** return `DeliveryReceipt.DELIVERED` on success. The sender **MUST**
require that receipt and **MUST NOT** catch a failure (bridge
[rules 2 and 3](../messaging/guide.md#the-rules-for-hydration--l2-messages)).

Before calling its peer, the sending transceiver **MUST**:
- record `keccak256` of the encoded message, so `redeliver` accepts it
  ([section 7](#7-failure-semantics));
- emit `MessageSent(messageHash, encodedMessage)`, which gives anyone the bytes
  to redeliver. `messageHash` and `encodedMessage` describe the first send,
  whose transceiver payload is empty.

NTT's per-manager sequence number makes every encoded message distinct.

## 4. Chain identifiers

NTT names chains with a `uint16` chain ID. It is the manager's own routing
namespace:
- it is part of the message digest,
- it is the peer map's key,
- it is checked as the transfer's destination.

It is not a Wormhole construct. EEZ names rollups with a `uint64` rollup ID.
The two namespaces are separate, and each transceiver maps one to the other
explicitly with the immutables `PEER_NTT_CHAIN_ID` and `PEER_ROLLUP_ID`.

| Side | NTT chain ID | EEZ rollup ID |
| --- | --- | --- |
| Ethereum | `2` | `0` |
| HydrationX L2 | Chosen per network; see the open items | The registered rollup ID |

- NTT reserves chain ID 0 (`InvalidPeerChainIdZero`). That is one reason the
  rollup ID cannot be reused directly.
- Ethereum keeps 2, its Wormhole value. This costs nothing and keeps the L1
  managers usable if another NTT transport is ever designed.
- The L2's ID **MUST** be nonzero and differ from 2. It **MUST** be the same in
  the L2 manager's constructor, the L1 transceiver's `PEER_NTT_CHAIN_ID` and
  the L1 manager's peer entry. Every deployment records it.

## 5. Authentication

A transfer is accepted only through this chain of checks:

1. **EEZ.** Only EEZ makes a cross-chain proxy call, and only for a proven call
   from the contract that proxy represents. "Proven" means accepted by the
   rollup's configured proof system (see [L1 bridge section 5](design.md)).
2. **Transceiver.** `receiveMessage` accepts a caller only if the local EEZ
   registry reports it as the proxy of `peerTransceiver()` on
   `PEER_ROLLUP_ID`. A missing peer reverts.
3. **Transceiver.** The recipient manager in the message **MUST** be this
   transceiver's manager.
4. **Manager.** The source manager **MUST** be the manager's peer for
   `PEER_NTT_CHAIN_ID`. The manager also checks the transfer's destination
   chain, its threshold and replay.

The managers, transceivers and L2 token are owned by the deployer until
ownership is handed over (see the open items). Their owners can:
- change peers,
- add transceivers,
- upgrade implementations,
- change the L2 token's minter.

They are part of the bridge's trust, as are the owners of EEZ, the rollup
contract and its proof system.

## 6. Atomic completion

EEZ settles a cross-chain call and its source-side effects together. The route
is atomic only if a returned receipt means the far side really paid out. The
following **MUST** hold:

- **No queue.** Managers are `NttManagerNoRateLimiting`. `EEZTransceiver`
  **MUST** refuse a manager whose `rateLimitDuration` is not 0
  (`ManagerCanQueue`); NTT's upgrade check keeps that value fixed. A queue, if
  any, belongs in the circuit-breaker layer before the manager
  ([L1 bridge design §4.5](design.md#why-the-route-has-no-rate-limits-or-queue)).
- **One transceiver, threshold 1.** The deployment registers only the EEZ
  transceiver. Below threshold, the manager records an attestation and returns
  without paying.
- **Executed check.** `receiveMessage` **MUST** revert with
  `TransferNotCompleted` unless the manager executes the message during the
  call: `isMessageExecuted(digest)` is false before it hands the message to the
  manager and true after.
  - Below threshold, the message is not executed, so the check after the call
    catches it.
  - The flag is permanent. The digest leaves out the source manager address,
    and replay protection is per transceiver. After a manager or transceiver
    replacement, a byte-identical message can reach a manager that already
    executed its digest; the manager returns without paying, and the check
    before the call catches it. The source transfer reverts, so the sender keeps
    the tokens.
  - A replacement **SHOULD NOT** restart a manager's sequence against a peer
    that keeps its executed set: until the sequence passes the old one, any
    transfer that repeats an old message reverts.
  - NTT marks a message executed before it decides to queue it. The check is
    sufficient only because the manager cannot queue (above).
  - An executed transfer has paid out: a failed release or mint reverts.
  - With a fee-charging token, such as USDT with its fee enabled, the reserve
    releases the full amount and the recipient receives it minus the token's
    fee. Reserve and supply still match.
- **Duplicates revert.** The check before the call rejects a duplicate of an
  executed message with `TransferNotCompleted`. NTT's
  `TransceiverAlreadyAttestedToMessage` rejects an attestation the same
  transceiver already recorded.
- **No value.** Delivery is free: the transceiver quotes 0 and rejects a
  nonzero payment.

**Pausing** is the manager's. NTT transceivers expose no pause. A paused
manager rejects both `transfer` and `attestationReceived`, which stops its
route in both directions. `redeliver` does not call the local manager, so it
checks the local manager's pause itself (`ManagerPaused`).

## 7. Failure semantics

| Event | Result |
| --- | --- |
| Far side reverts: paused, wrong peer, duplicate, executed check | The Composer composes a failed entry. The source transfer reverts with the far-side error, so nothing locks or burns. |
| Peer proxy never created on the source side | The call returns no data. The source transfer reverts with `MissingDeliveryReceipt`. |
| L1 transceiver's proxy missing on the L2 | The Composer cannot simulate the delivery, so deposits fail until it exists. `DeployNttL2` creates it. |
| Deposit inside an L1 frame that reverts afterwards | Lookup-only entry; see below. Recoverable with `redeliver`. |

**The lookup-only deposit hazard.** EEZ composes an L1→L2 call inside a frame
that later reverts as a lookup: it predicts the receipt and applies nothing on
L2. The source frame's lock and its sequence number roll back with it. A later
transaction in the same L1 block that makes the identical call consumes the
leftover entry. It gets the receipt, locks real tokens and mints nothing.

- "Identical" requires the same sender and the same sequence. Only the sender can
  repeat a plain EOA's deposit. Anyone can repeat a deposit made by a router
  anyone can call, or by an account that executes signed operations (Safe,
  ERC-4337, EIP-7702). See [Lookup-only entries](../architecture/lookup-only-entries.md).
- The L1 transceiver recorded the message, and the L2 manager never saw it.
- Until someone redelivers, the depositor is unpaid and the reserve keeps a
  surplus.

A send can complete without the far side only by consuming an entry composed
for an identical call. The contracts cannot prevent this. A reverted frame
rolls back any record of it, and the EVM offers no per-transaction value that
would make two identical calls differ. The route recovers instead:

- **Redelivery.** `redeliver(encodedMessage)` on the sending transceiver resends
  a recorded message to the peer through its EEZ proxy, with the same receipt
  requirement. It is permissionless: it moves no funds on the sending side, and
  the far manager pays out only a message it never received.
  - It **MUST** set the transceiver payload to its caller's 20-byte address.
    Another account's reverted redelivery then leaves an entry for a different
    call, which the caller's own redelivery cannot consume: that call is
    delivered or reverts, and never gets a receipt without the far side.
  - It reverts with `UnknownMessage` for a message this transceiver did not
    send, with `ManagerPaused` while the local manager is paused, and with
    `PeerNotSet` without a peer.
  - For a message already delivered, the far transceiver reverts with
    `TransferNotCompleted`, the receipt is missing, and the redelivery reverts.
    This holds after a far-side transceiver change too. It **MUST NOT** pay out twice.
  - It uses the current peer transceiver. Because the message names the
    recipient manager, a changed peer can deliver it only to that manager.
  - It needs no circuit-breaker gate: the message already passed `_sendMessage`.
  - The caller binding protects only a caller whose call nobody else can
    reproduce: an EOA, or a contract only its operator can call. A redelivery
    from an account that executes signed operations, or from a contract anyone
    can call, can still consume a leftover entry, move nothing and need
    repeating. Keepers **MUST** use such a caller
    ([Lookup-only entries](../architecture/lookup-only-entries.md#what-the-route-relies-on)).
- The same mechanism applies to withdrawals (L2→L1) if a lookup-only entry is
  consumed there.

Consequences:
- The far manager's `isMessageExecuted(digest)` is the proof of delivery.
  Source-side events and receipts are not.
- Monitoring **SHOULD** reconcile each route's L1 reserve against the L2 supply.
  It **SHOULD** redeliver each `MessageSent` whose digest the far manager has not
  executed.
- Routers **SHOULD NOT** deposit inside frames that can revert after the deposit.

L1→L2 deposits and their redeliveries **MUST** be submitted through the
Composer's L1 front, which composes the matching L2 delivery.

## 8. Deployment

Run these from `bridge/`. Each script documents its arguments and outputs.

1. **`script/ntt/DeployNttL1.s.sol`** on Ethereum: deploys the LOCKING manager
   and the transceiver, and registers the transceiver at threshold 1. Takes the
   EEZ registry, original token, L2 rollup ID and L2 NTT chain ID. Checks that
   the rollup is registered.
2. **`script/ntt/DeployNttL2.s.sol`** on the L2: deploys the token, the BURNING
   manager and the transceiver, then:
   - registers the transceiver at threshold 1,
   - sets the L1 peers,
   - sets the token's minter,
   - creates the L1 transceiver's proxy on the L2.
3. **`script/ntt/ConfigureNttL1.s.sol`** on Ethereum: sets the L2 peers and
   creates the L2 transceiver's proxy on Ethereum.

All scripts share
[NttDeployment](../../../bridge/script/ntt/NttDeployment.sol). The broadcasting
account owns everything afterwards. Handing ownership to governance is not yet
scripted:
- transfer each manager, which also transfers its transceivers;
- transfer the L2 token's owner.

`test/ntt/NttDeployScripts.t.sol` runs the three scripts against the one-EVM
EEZ fixture and moves funds both ways. That is not a broadcast.

On a test network,
[`scripts/bridge/ntt-route-test.sh`](../../../scripts/bridge/ntt-route-test.sh)
runs the three scripts for an existing L1 token, or for a test token from
`script/ntt/DeployTestToken.s.sol`. It then deposits and withdraws through the
Composer's fronts and checks balances, executed digests and reserve against
supply ([runbook](../operations/bridge-testnet.md#erc-20-route)). On Sepolia it
deployed a route for Circle's USDC and moved 2 USDC in and 1 USDC back through
the live Composer on 2026-12-30 ([run record](../../audits/2026-12-30-ntt-route-sepolia/README.md)).

## 9. Dependency and build

- **Pin.** `bridge/lib/native-token-transfers` is a git submodule pinned to
  upstream `v2.0.0+evm`, `c636cc15b07969e4b44de7e466c999c07e7387a9`. It follows
  the repository's convention for Solidity dependencies, like
  `eez-core-protocol`. NTT's sources are used unmodified.
- **Audit coverage.** Wormhole's published EVM NTT audits are the April 2024
  Cyfrin and Cantina reviews and the July 2024 Cyfrin v1.1.0 diff review (see
  [L1 bridge section 5.3](design.md)). No public audit of v2.0.0 was found.
- **Imports.** `bridge/foundry.toml` remaps NTT's import prefixes to its own
  nested dependencies:
  - `native-token-transfers/` to `evm/src`;
  - `openzeppelin-contracts/` to its OpenZeppelin **4.8.1**;
  - `wormhole-solidity-sdk/`.

  This project's own code imports OpenZeppelin 5 only, through
  `@openzeppelin/contracts/`.
- **OpenZeppelin 4.8.1 in deployed bytecode.** The OZ 4 files compiled into
  NTT's deployed contracts are:
  - `ERC1967Upgrade`, `ERC1967Proxy`, `Proxy`, `IBeacon`, `draft-IERC1822`,
    `StorageSlot`, `Address`, `Context`;
  - `ERC20`, `IERC20`, `IERC20Metadata`, `ERC20Burnable`, `SafeERC20`,
    `draft-IERC20Permit`, `SafeCast`.

  None of the published OpenZeppelin advisories that affect 4.8.1 concern these
  files (checked 29 December 2026). New advisories **MUST** be checked against
  this list, because dependency scanners do not see nested submodules.
- **Compiler settings.** The NTT managers do not compile under via_ir with solc
  0.8.34: stack too deep at every optimizer setting tried. So `compilation_restrictions`
  builds `lib/native-token-transfers/evm/src/**` and `src/ntt/**` with solc's
  legacy pipeline and 200 optimizer runs. Those are the settings upstream runs
  its tests with, apart from the compiler version (upstream uses 0.8.19).
  - The restriction spreads to every file that imports these sources: the NTT
    tests, the scripts, and the EEZ one-EVM fixture they use.
  - None of this bytecode is shared with `contracts/` or the genesis.
  - Deployed bytecode therefore differs from upstream builds, and audit
    references are to source, not bytecode.
- **Library linking.** `TransceiverStructs` has public functions, so the managers
  and transceivers link to a deployed copy of it. Forge scripts deploy and link
  it automatically.

## 10. Tests

All tests are in `bridge/test/ntt/`. Run them with `forge test --root bridge
--match-path 'test/ntt/*'`.

| Suite | Covers |
| --- | --- |
| `EEZTransceiver.t.sol` | Real managers, mock EEZ proxies: both directions; 6- and 18-decimal tokens and dust; missing proxy; payment, chain and peer checks on send; caller, prefix, recipient-manager and source-manager checks on receive; duplicate delivery; refusal below threshold; refusal of a digest executed before the call, after a manager and transceiver replacement and on redelivery after a transceiver replacement; refusal of a manager that can queue; withdrawal of a fee-charging token; manager pause; sent-message record and event; redelivery carries its caller; redelivery of a deposit and a withdrawal that skipped the far side (mock lookup-only proxy); redelivery refuses unknown and delivered messages and stops while either manager is paused; peer administration; constructor checks; upgrade immutables check; initializer guard |
| `NttRouteIntegration.t.sol` | Real `EEZ`/`EEZL2` and proxies: deposit and withdrawal with supply equal to reserve; proxy identities; far-side refusal in each direction leaves both sides unchanged; the lookup-only deposit hazard and its recovery by redelivery; another caller's reverted redelivery cannot complete the keeper's |
| `NttDeployScripts.t.sol` | The three scripts produce a working route with the expected ownership, threshold, peers and proxies; script input checks |
| `BridgedToken.t.sol` | Minter-only mint, burn, minter administration, two-step ownership |

Validation snapshot:
- **Revision.** Branch `feat/l1-bridge` from `114b0c76`, Core `84a5b520`, NTT
  `c636cc15`.
- **Tools.** Foundry 1.5.1 locally; the repository specifies 1.7.1.
- **Result.** 48 NTT tests pass, and the whole `bridge/` suite passes: 85 passed,
  5 fork tests skipped.
- **Not covered.**
  - CI does not run `bridge/` tests.
  - The withdrawal-side lookup-only case is covered only with a mock proxy.
  - No Composer, signer or process test exercises the route. One live Sepolia
    run did: a deposit and a withdrawal, happy path only
    ([run record](../../audits/2026-12-30-ntt-route-sepolia/README.md)).

## 11. Open items

These items block production custody:

1. **Circuit breaker.** The L2 transceiver's `_sendMessage` is where the
   reserve-egress gate goes ([Circuit breaker](circuit-breaker.md)). Until then,
   nothing on L2 limits withdrawals.
2. **L2 NTT chain ID.** Choose and record the value per network.
3. **Ownership.** Script and document the handover to governance, and isolate
   per-asset administration as [L1 bridge section 4.2](design.md) requires.
4. **Review.** NTT v2.0.0, the transceiver, the token and their integration need
   an independent review. Inherited audits do not cover them.
5. **Process coverage.** Run deposits and withdrawals through the Composer and
   signers, including Composer handling of `receiveMessage` simulation,
   redelivery and the missing-proxy case.
6. **CI.** Add `bridge/` to CI, including the recursive submodule.
7. **Reconciliation.** Monitor reserve against supply per route, and redeliver
   sent messages the far manager has not executed.
