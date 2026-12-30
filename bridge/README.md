# Bridge contracts

Solidity for HydrationX's bridges to Ethereum and Hydration, built on EEZ cross-chain calls. The
guides live in [`docs/hydration/`](../docs/hydration/); each feature's status is in the
[Hydration inventory](../docs/hydration.md#feature-inventory).

| Feature | Sources | Guide |
|---|---|---|
| Shared EEZ call helpers | [`src/eez/`](src/eez) | [The rules for cross-chain calls](../docs/hydration/messaging/guide.md#the-rules-for-hydration--l2-messages) |
| Hydration → L2 messages, L2 → Wormhole | [`src/messaging/`](src/messaging) | [Messaging](../docs/hydration/messaging/guide.md); [what the Hydration side needs](../docs/hydration/messaging/hydration-evm.md) |
| Hydration OpenGov on the rollup | [`src/governance/`](src/governance) | [OpenGov](../docs/hydration/governance/opengov.md) |
| ERC-20 bridge (NTT over EEZ) | [`src/ntt/`](src/ntt) | [Specification](../docs/hydration/bridge/spec.md); [design](../docs/hydration/bridge/design.md) |

`script/` and `test/` follow the same folders. [The bridge on a test
network](../docs/hydration/operations/bridge-testnet.md) has the deploy and relay commands.

## Contracts

| Contract | Chain | What it does |
|---|---|---|
| [`DeliveryReceipt`](src/eez/DeliveryReceipt.sol) | Ethereum, L2 | The `DELIVERED` receipt value and the one helper for cross-chain calls |
| [`L1Inbox`](src/messaging/L1Inbox.sol) | Ethereum | Checks a signed Hydration message with the Wormhole contract and calls the L2 target |
| [`HydrationMessageReceiver`](src/messaging/HydrationMessageReceiver.sol) | L2 | Base for L2 apps: accepts calls only from the inbox's EEZ proxy, accepts each message once, returns `DELIVERED` |
| [`HydrationMessage`](src/messaging/HydrationMessage.sol) | Hydration, Ethereum | The message format: `(TAG, L2 chain id, target, data)` |
| [`GovernanceAdapter`](src/governance/GovernanceAdapter.sol) | Ethereum | The L1 governance executor's authority: checks a signed Hydration OpenGov message and passes its `schedule` and `cancel` calls to the executor |
| [`L2GovernanceExecutor`](src/governance/L2GovernanceExecutor.sol) | L2 | Runs each operation the L1 governance executor sends it once, as the owner of the L2 contracts it governs |
| [`EEZTransceiver`](src/ntt/EEZTransceiver.sol) | Ethereum, L2 | NTT transceiver whose transport is an EEZ proxy call; one per NTT manager. Anyone can redeliver a message it sent |
| [`BridgedToken`](src/ntt/BridgedToken.sol) | L2 | An ERC-20's representation on the L2; its NTT manager is the only minter |

`L1Inbox`, `GovernanceAdapter`, `L2GovernanceExecutor` and `EEZTransceiver` are deployed on their
own. `HydrationMessageReceiver` is a base contract that each L2 app receiving Hydration messages
inherits. On test networks, `TestWormholeCore` in [`test/messaging/mocks/`](test/messaging/mocks)
stands in for the Wormhole core, next to the demo L2 contracts the scripts deploy.

## Build and test

Run from the repository root, with Foundry 1.7.1. The NTT managers come from the submodule
`lib/native-token-transfers`; fetch it with
`git submodule update --init --recursive bridge/lib/native-token-transfers`. They build with solc's
legacy pipeline: see the comment in [`foundry.toml`](foundry.toml).

```bash
forge build --root bridge
forge test --root bridge
```

- `test/eez/` – the receipt check on its own, the EEZ proxy rules through the real EEZ contracts,
  and `BridgeIntegrationBase`, the one-EVM setup the other integration tests build on: both chains
  in one EVM, with the test standing in for the Composer and prover.
- `test/messaging/` – the message inbox and publishing to Wormhole from the L2 through the real
  EEZ contracts; the Wormhole publishing ABI, pinned to the real core's selectors and event topic;
  and `SignPublishedMessage` on a stand-in for Hydration's core (Wormhole chain 73). Messages are
  signed by test guardians and checked, or published, by stand-in Wormhole contracts
  (`TestWormholeCore`); the fork suite runs them again on the real core.
- `test/messaging/fork/` – the same against the real Wormhole contract on a copy of Ethereum
  mainnet: a real Hydration message passes its signature check, a tampered or test-signed one
  fails, a full relay reaches the L2 app, an L2 contract publishes a message through the real core,
  and `SignPublishedMessage` rebuilds the exact body the guardians signed for a real Ethereum
  message. These tests are skipped unless `ETH_RPC_URL` points to an Ethereum mainnet RPC that
  serves logs:

  ```bash
  ETH_RPC_URL=<mainnet RPC> forge test --root bridge --match-path 'test/messaging/fork/*'
  ```

- `test/ntt/` – the ERC-20 bridge: the transceiver with real NTT managers and mock EEZ proxies,
  deposits and withdrawals through the real EEZ contracts, the deploy scripts, and the L2 token.
