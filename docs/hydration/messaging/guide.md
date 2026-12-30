# Hydration messaging

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Implemented: contracts and fork tests, test-network runs; relayer not built |
| Audience | Developers of L2 receivers and of the Hydration side |
| Code | `bridge/src/messaging/`, `bridge/src/eez/` |
| Related | [Hydration EVM side](hydration-evm.md), [bridge on a test network](../operations/bridge-testnet.md) |

Contracts in [`bridge/`](../../../bridge/README.md) deliver messages from Hydration to contracts on
our EEZ L2. The other way, an L2 contract can publish a Wormhole message on Ethereum: see
[From the L2 to Wormhole](#from-the-l2-to-wormhole). Nothing on Hydration receives those yet.
[What the Hydration side needs](hydration-evm.md) lists the other side's work for both
directions. Where there is no Wormhole, a stand-in core takes the real one's place; see
[Plugging in the real Wormhole](#plugging-in-the-real-wormhole).
[The bridge on a test network](../operations/bridge-testnet.md) has the deploy and relay commands.

## The route

A Hydration message goes Hydration → Ethereum → L2. Each hop uses a different mechanism.

```
  HYDRATION
    Hydration contract   publishes the message
        |
        |   Wormhole leg (already live, not ours)
        |   - Wormhole guardians sign every message
        |
  ETHEREUM (L1)
    Wormhole core        checks the guardians' signatures
    L1Inbox              a relayer hands it the signed message
        |
        |   EEZ leg (built in this project)
        |   - an L1 contract calls an L2 contract through an EEZ proxy
        |   - the Composer and proofs make both sides happen together
        |   - no guardians
        |
  OUR L2
    L2 apps              receive Hydration messages
```

## How a message works

A Hydration contract sends a message to a contract on the L2. No tokens move.

```
  Hydration contract
      |  1. publishes a Wormhole message:
      |     (TAG, L2 chain id, L2 target, data)
      v
  Wormhole guardians
      |  2. sign it once Hydration has finalized it
      v
  Relayer (anyone, through the Composer's L1 front)
      |  3. relayMessage(signed message)
      v
  L1Inbox (Ethereum)
      |  4. checks the signatures with the real Wormhole
      |     contract, and that the message is from Hydration,
      |     finalized and for our L2
      |  5. calls onHydrationMessage(id, sender, data) on
      |     the target through the EEZ proxy
      v
  L2 app (L2)
      |  6. records `id`, refusing one it has seen before
      |  7. checks `sender`, handles `data`
      |  8. returns DELIVERED (the delivery receipt)
      v
  L1Inbox
         9. gets DELIVERED back
```

- **`sender` is the Hydration contract that published the message** (Wormhole's 32-byte emitter
  address). The inbox passes on messages from any Hydration contract, so each L2 app checks
  `sender` itself.
- **The L2 app's record is the proof of delivery.** `delivered(id)` on the L2 app turns true only
  when the message really arrives. The L1 transaction and its `MessageRelayed` event are not proof:
  EEZ can hand an L1 caller a `DELIVERED` that was predicted for a call it never applied on L2
  (see rule 3). That is also why the inbox keeps no "already relayed" record of its own.
- **If the L2 app fails, the relay fails** and the message stays undelivered. Relaying the same
  signed message again later is the retry.
- **L2 → Ethereum needs nothing new.** An L2 contract calls an L1 contract through its EEZ proxy.
  That includes the Wormhole core: see [From the L2 to Wormhole](#from-the-l2-to-wormhole).

Sending on Hydration (the Wormhole core charges `messageFee()`):

```solidity
bytes memory payload = HydrationMessage.encode(l2ChainId, l2Target, data);
wormhole.publishMessage{value: wormhole.messageFee()}(
    nonce, payload, HydrationMessage.FINALIZED
);
```

Receiving on the L2:

```solidity
contract MyApp is HydrationMessageReceiver {
    // The Hydration contract allowed to send, as Wormhole's 32 bytes.
    bytes32 constant SENDER = bytes32(uint256(uint160(0x1234)));

    constructor(address eezL2, address l1Inbox)
        HydrationMessageReceiver(eezL2, l1Inbox)
    {}

    function _onHydrationMessage(
        bytes32 id,
        bytes32 sender,
        bytes calldata data
    ) internal override {
        require(sender == SENDER, "unknown sender");
        // handle data; reverting rejects the message
    }
}
```

## The rules for Hydration → L2 messages

Every bridge contract here follows them. The Wormhole core is not ours and returns its own value;
calls to it follow [From the L2 to Wormhole](#from-the-l2-to-wormhole) instead.

1. **Only accept calls from the inbox.** An L2 app accepts `onHydrationMessage` only from the EEZ
   proxy of `L1Inbox`, nothing else. Create that proxy on the L2 once, before the first message
   (`EEZL2.createCrossChainProxy(L1Inbox, 0)`; anyone can do it). The current Composer checks a
   relay by simulating the delivery with the proxy as the caller, and does not create a missing
   proxy in that simulation, so until the proxy exists every relay fails with `NotFromL1Inbox`.
2. **Return a delivery receipt on success.** Every function that receives a cross-chain call
   returns a fixed 32-byte value, `DeliveryReceipt.DELIVERED`.
3. **Require the receipt, never swallow a failure.** The sending side requires `DELIVERED` back and
   never wraps the call in try/catch. A call to a proxy that was never created "succeeds" with
   nothing returned, and a caught failure would let EEZ settle the transaction without delivering
   anything; both are rejected this way. `DeliveryReceipt.callAndCheck` does both.
   A receipt is still not proof of delivery. If a transaction makes a cross-chain call inside a
   frame that it reverts afterwards, EEZ treats the call as a lookup: it predicts the return and
   applies nothing on the far side. Another transaction later in the same L1 block can make the
   identical call and receive that predicted `DELIVERED`. So "done" records belong on the
   receiving side.
4. **Each message has an ID,** and the L2 app accepts each ID only once.

## From the L2 to Wormhole

An L2 contract can publish a Wormhole message on Ethereum without any bridge contract there. It
calls the Ethereum Wormhole core through the core's EEZ proxy on the L2, like any other L2 → Ethereum
call, and EEZ runs the call on Ethereum in the Composer's next post.

```
  L2 contract
      |  1. publishMessage(nonce, payload, 202) on the Wormhole core's
      |     EEZ proxy on the L2, sent through the Composer's L2 front
      v
  The L2 contract's EEZ proxy (Ethereum)
      |  2. EEZ has it make the same call on the real Wormhole core
      v
  Wormhole core (Ethereum)
         3. publishes the message with that proxy as the emitter;
            the guardians sign it once the Ethereum block is final
```

- **The emitter is the L2 contract's EEZ proxy on Ethereum,** not the L2 contract's own address.
  Get it with `computeCrossChainProxyAddress(<L2 contract>, <L2 rollup id>)` on the EEZ registry.
  Only EEZ can make that proxy call anything, and only for a proven call by that L2 contract, so a
  receiver that checks emitter chain 2 (Ethereum) and this address knows which L2 contract sent
  the message.
- **That rests on EEZ's own trust, on top of the guardians'.** "Proven" means signed by the L2's
  registered attester key(s). The owners who can upgrade the EEZ registry, or change the L2's
  `Rollup` contract and its proof system, can change what counts as proven. A receiver on
  Hydration trusts all of them. An EEZ upgrade can also change the proxy address an L2 contract
  gets, so check the emitter again after one.
- **The L2 contract gets the message's sequence number back.** It is the Composer's prediction.
  If the core returns anything else, EEZ skips that call on Ethereum: nothing is published, and
  the L2 state in which the contract saw the wrong number is not settled.
- **Use a typed call and never catch it.** A call to a proxy that does not exist returns nothing,
  and decoding the sequence then reverts.
- **Fee:** the core requires exactly `messageFee()`, which is 0 on Ethereum today, and the example
  sends none. If Wormhole sets a fee, sending fails until the L2 contract pays it.
- **Nothing on Hydration receives these messages yet.**

```solidity
import {IProxyRegistry} from "src/eez/IProxyRegistry.sol";
import {IWormholePublisher, WORMHOLE_FINALIZED} from "src/messaging/IWormholePublisher.sol";

contract MyL2App {
    // The Ethereum Wormhole core's EEZ proxy on this L2.
    IWormholePublisher immutable WORMHOLE;

    constructor(address eezL2, address wormholeOnEthereum) {
        WORMHOLE = IWormholePublisher(
            IProxyRegistry(eezL2).getOrCreateCrossChainProxy(wormholeOnEthereum, 0)
        );
    }

    function send(bytes calldata payload) external returns (uint64 sequence) {
        return WORMHOLE.publishMessage(0, payload, WORMHOLE_FINALIZED);
    }
}
```

[`WormholeSender`](../../../bridge/test/messaging/mocks/WormholeSender.sol) is this as a demo contract. On a test network
it publishes on the stand-in core; see [L2 → Wormhole](../operations/bridge-testnet.md#l2--wormhole).

## Plugging in the real Wormhole

Each contract that uses Wormhole takes the core's address when it is deployed, and the deploy
scripts take it as an argument. On a chain without Wormhole,
[`TestWormholeCore`](../../../bridge/test/messaging/mocks/TestWormholeCore.sol) stands in for it at one address: it checks
signed messages and publishes messages like the real core, but trusts a test guardian key instead
of the guardians, and nothing watches what it publishes. Moving to the real Wormhole
means passing the real core's address instead and getting signed messages from Wormhole.

| What takes a core | Test network | Real network |
|---|---|---|
| `L1Inbox` ([`DeployL1Inbox`](../../../bridge/script/messaging/DeployL1Inbox.s.sol)) | `TestWormholeCore` on the L1, chain id 2 ([`DeployTestWormholeCore`](../../../bridge/script/messaging/DeployTestWormholeCore.s.sol)) | Ethereum's core, `0x98f3c9e6E3fAce36bAAd05FE09d375Ef1464288B` |
| L2 senders ([`DeployWormholeSenderL2`](../../../bridge/script/messaging/DeployWormholeSenderL2.s.sol), or the app's constructor) | The same stand-in on the L1 | Ethereum's core |
| Hydration contracts ([what the Hydration side needs](hydration-evm.md)) | On a fresh Hydration dev chain, `TestWormholeCore` with chain id 73. A fork of Hydration mainnet keeps the real core (see below). Not run yet | Hydration's core, `0x3792a6d63c31941B2805181771795D9176fA82A1` |
| Signed messages | [`SignTestMessage`](../../../bridge/script/messaging/SignTestMessage.s.sol) (Hydration → L2) and [`SignPublishedMessage`](../../../bridge/script/messaging/SignPublishedMessage.s.sol) (L2 → Wormhole) sign as the test guardian | The guardians sign. Fetch the signed message by (chain, emitter, sequence), for example from Wormholescan: `https://api.wormholescan.io/api/v1/vaas/<chain>/<emitter as 32 bytes>/<sequence>` |

- **The scripts guard the switch on the chains they know.** [`WormholeCores`](../../../bridge/script/messaging/WormholeCores.sol)
  lists the real cores of Ethereum mainnet and Hydration: `DeployTestWormholeCore` refuses those
  two chains, and `DeployL1Inbox` accepts only the real core there. Other chains with a real core,
  such as Ethereum testnets, are not listed. On any chain, `DeployL1Inbox` also requires an
  address that answers like a core (`chainId()`, `getCurrentGuardianSetIndex()`) and a rollup that
  is registered on the EEZ registry.
- **Hydration test networks.** A fork of Hydration mainnet keeps EVM chain id 222222 and the real
  core, so the stand-in is refused there; a test needs the real core's guardian set replaced in
  the fork's storage, and messages signed for that set's index. Also, `forge script` (Foundry
  1.7.1) cannot run against Hydration's EVM, whose blocks have no `prevrandao`; deploy there with
  `forge create` instead.
- **Each contract keeps its core for good** (no owner, no setter), so switching means deploying
  again. A new `L1Inbox` has a new EEZ proxy on the L2, which must be created once (rule 1), and
  each `HydrationMessageReceiver` takes the inbox's address in its constructor, so L2 apps are
  redeployed too. A new L2
  sender is a new emitter, so whatever trusts its emitter on Hydration must be updated.
- **Signatures do not carry over.** Messages signed by the test guardian fail on a real core, and
  the stand-in rejects the guardians' signatures. A message's id does not depend on who signed
  it: `SignPublishedMessage` builds the same body the guardians sign, which the fork tests check
  against a real Ethereum message.

## Status

| Part | State |
|---|---|
| Hydration → L2 messages (`L1Inbox`, `HydrationMessageReceiver`) | Built, tested, including against the real Wormhole contract on a copy (fork) of Ethereum mainnet |
| Relayer for Hydration messages | Next: picks up each signed message and calls `relayMessage` |
| L2 → Ethereum messages | Nothing to build: a plain EEZ call |
| L2 → Wormhole messages | Nothing to deploy where Wormhole exists. Tested against the real Wormhole core on a copy (fork) of Ethereum mainnet. Run on a test network with the stand-in core: one message published and signed as a test guardian ([run record](../../audits/2026-12-14-l2-to-wormhole-lark/README.md)). Nothing on Hydration receives them yet |

The test-network rehearsal and its runs are in [the bridge on a test network](../operations/bridge-testnet.md#status).
