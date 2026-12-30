# The bridge contracts on a test network

| Field | Value |
| --- | --- |
| Type | Runbook |
| Status | Implemented; run status at the end |
| Audience | Operators deploying the messaging, OpenGov and ERC-20 route contracts |
| Code | `bridge/script/`, `scripts/bridge/` |
| Related | [Messaging guide](../messaging/guide.md), [OpenGov](../governance/opengov.md), [ERC-20 route](../bridge/spec.md) |

This runbook deploys the [messaging](../messaging/guide.md) and [OpenGov](../governance/opengov.md) contracts from
[`bridge/`](../../../bridge/README.md) and sends messages through them. The
[ERC-20 route](#erc-20-route) section deploys an NTT route and moves a token both ways.

These steps rehearse the mainnet flow on a test network. On mainnet the same scripts and calls
run against Ethereum's Wormhole core, and the guardians sign the messages. On a test network the
stand-in core takes the real core's place, and a test key signs in the guardians' place. The
contracts, the calls through the Composer's fronts, the relay and the checks are the same.

| Step | Test network | Mainnet |
|---|---|---|
| 1 | Deploy the stand-in core for Wormhole chain 2 | Skip it: `WORMHOLE` is Ethereum's core, `0x98f3c9e6E3fAce36bAAd05FE09d375Ef1464288B` |
| 1b, 2 | Deploy the inbox, the demo app and the inbox's L2 proxy | The same on the real core, with your own app in place of the demo |
| 3 | `SignTestMessage` makes a message from a made-up Hydration sender and signs it with the test key | A Hydration contract publishes the message on Hydration's core ([How a message works](../messaging/guide.md#how-a-message-works)). Once Hydration has finalized it, the guardians sign it: fetch it by (73, the contract, its sequence), as below |
| 4, 5 | Relay the message through the L1 front, then check the app on the L2 | The same; relaying is a relayer's job |
| 6–9 | Deploy the demo sender, publish through the L2 front and follow it until it is posted | The same on the real core, with your own L2 contract in place of the demo |
| 10 | `SignPublishedMessage` signs the published message with the test key | Once Ethereum has finalized the post's block, the guardians sign it: fetch it by (2, `EMITTER`, `SEQUENCE`), as below. Its id is the one step 10 prints |
| 11, 12 | Deploy the governance adapter and rotate the governance executor's authority to it | The same on Ethereum's core. For an executor not yet deployed, deploy the adapter first and pass it to the executor ([Deployment order](../governance/opengov.md#deployment-order)) |
| 13 | Deploy the L2 governance executor and the L1 executor's L2 proxy | The same |

On mainnet, fetch a signed message from Wormholescan's public API as hex, for example for step 10.
It sets `VAA` only once Wormholescan has the signed message:

```bash
VAA_B64=$(curl -fsS "https://api.wormholescan.io/api/v1/vaas/2/$(cast to-uint256 $EMITTER | cut -c3-)/$SEQUENCE" \
  | jq -er .data.vaa) && [ -n "$VAA_B64" ] \
  && export VAA=0x$(printf '%s' "$VAA_B64" | base64 -d | od -An -v -tx1 | tr -d ' \n')
```

A test network cannot show the guardians signing, anything on Hydration, or a Wormhole fee
(Ethereum's is 0, as on the stand-in). A test-signed message fails on a real core with
`InvalidMessage`, and anyone with the test key can sign messages the stand-in accepts, so use the
stand-in and the inbox on it for tests only. `DeployTestWormholeCore` refuses Ethereum mainnet and
Hydration, which have real cores, and `DeployL1Inbox` accepts only the real core there.

The scripts in [`script/`](../../../bridge/script) take every address and URL as an argument. Each one prints its
results as `NAME=value` lines; copy them into your shell before the next step.

On Sepolia, add `--skip-simulation` to each broadcasting `forge script` command. Without it, Forge
sets gas limits from its own EVM, whose contract-creation costs can be far below the chain's. On
Sepolia at block 12,443,352, a deployment cost about 1,540 gas per byte of code, and Forge 1.5.1
charges 200, so a deployment runs out of gas. With the flag, Forge asks the node for each limit
just before sending.

The relay is an L1 → L2 call, so it must go through the Composer's L1 front. A front passes
contract creations and ordinary transactions on to its chain, so deploys and reads can use the
same URLs. The commands assume the Composer charges no cross-chain fees. Where it does
([fee configuration](../../configurable-settlement-policy.md#cross-chain-fee-configuration)),
quote the relay in step 4 and the send in step 8 with `eez_quoteFee` on the same front and sign
them with the quoted fee fields, or the front refuses them. Run the commands from `bridge/`:

```bash
export L1_FRONT=<the Composer's L1 front>
export L2_FRONT=<the Composer's L2 front>
export EEZ_L1=<EEZ registry on L1> EEZ_L2=<EEZL2 on the L2>
# The inbox keeps both ids for good, so read them from the L2 it serves.
export L2_CHAIN_ID=$(cast chain-id --rpc-url $L2_FRONT)
export L2_ROLLUP_ID=$(cast call --rpc-url $L2_FRONT $EEZ_L2 "ROLLUP_ID()(uint64)")
export PK=<the deployer's key>; export ME=$(cast wallet address --private-key $PK)
export TEST_GUARDIAN_KEY=$(cast keccak "<any test phrase>")
export TEST_GUARDIAN=$(cast wallet address --private-key $TEST_GUARDIAN_KEY)
```

```bash
# 1. L1: the stand-in Wormhole core, for Wormhole chain 2. Prints TEST_WORMHOLE_CORE.
forge script script/messaging/DeployTestWormholeCore.s.sol \
  --sig "run(uint16,address)" 2 $TEST_GUARDIAN \
  --rpc-url $L1_FRONT --broadcast --slow --private-key $PK
export WORMHOLE=$TEST_WORMHOLE_CORE

# 1b. L1: the inbox on that core. Prints L1_INBOX.
forge script script/messaging/DeployL1Inbox.s.sol \
  --sig "run(address,address,uint64,uint256)" $WORMHOLE $EEZ_L1 $L2_ROLLUP_ID $L2_CHAIN_ID \
  --rpc-url $L1_FRONT --broadcast --slow --private-key $PK

# 2. L2: a demo app that records each message, and the inbox's L2 proxy if it is missing
#    (see rule 1). Prints DEMO_RECEIVER, L1_INBOX_PROXY_ON_L2.
forge script script/messaging/DeployMessageReceiverL2.s.sol \
  --sig "run(address,address)" $EEZ_L2 $L1_INBOX \
  --rpc-url $L2_FRONT --broadcast --slow --private-key $PK

# 3. Sign a message from a made-up Hydration sender. Sends nothing. Prints VAA, MESSAGE_ID.
#    Use a new sequence number for each message.
forge script script/messaging/SignTestMessage.s.sol \
  --sig "run(address,uint256,bytes32,uint64,bytes)" \
  $DEMO_RECEIVER $L2_CHAIN_ID $(cast to-uint256 0xa11c) 1 $(cast from-utf8 hello)

# 4. Relay it through the L1 front (this is the relayer's job). The estimate returns the gas
#    to use, or the reason the relay would fail (decode it with `cast decode-error`).
cast estimate --rpc-url $L1_FRONT --from $ME $L1_INBOX "relayMessage(bytes)" $VAA
cast send --async --rpc-url $L1_FRONT --private-key $PK --gas-limit <estimate plus a margin> \
  $L1_INBOX "relayMessage(bytes)" $VAA

# 5. Follow the relay until the Composer posts it, then check on the L2: true once the app has
#    the message. It is done only when the second read, at the L2's finalized block, is true.
cast rpc --rpc-url $L1_FRONT eez_getCrossChainTransaction <tx hash>
cast call --rpc-url $L2_FRONT $DEMO_RECEIVER "delivered(bytes32)(bool)" $MESSAGE_ID
cast call --rpc-url $L2_FRONT --block finalized $DEMO_RECEIVER "delivered(bytes32)(bool)" $MESSAGE_ID
```

To test a retry, first make the app refuse with
`cast send --rpc-url $L2_FRONT --private-key $PK $DEMO_RECEIVER "setRefusing(bool)" true`. The
relay then fails. Switch it back to `false` and relay the same message again. Relaying a message
that was already delivered fails with `AlreadyDelivered`.

If the relay estimate fails with `NotFromL1Inbox()`, the inbox's L2 proxy is missing. Create it
with
`cast send --rpc-url $L2_FRONT --private-key $PK $EEZ_L2 "getOrCreateCrossChainProxy(address,uint64)" $L1_INBOX 0`.

## L2 → Wormhole

With the variables above and the core from step 1. The send is an L2 → L1 call, so it goes
through the Composer's L2 front.

```bash
# 6. L2: the demo sender. Prints WORMHOLE_SENDER, WORMHOLE_PROXY_ON_L2. The script cannot see the
#    L1, so first check that WORMHOLE is a core there: the call returns 2.
cast call --rpc-url $L1_FRONT $WORMHOLE "chainId()(uint16)"
forge script script/messaging/DeployWormholeSenderL2.s.sol \
  --sig "run(address,address)" $EEZ_L2 $WORMHOLE \
  --rpc-url $L2_FRONT --broadcast --slow --private-key $PK

# 7. Its emitter on the L1, and the sequence its next message gets.
export EMITTER=$(cast call --rpc-url $L1_FRONT $EEZ_L1 \
  "computeCrossChainProxyAddress(address,uint64)(address)" $WORMHOLE_SENDER $L2_ROLLUP_ID)
export SEQUENCE=$(cast call --rpc-url $L1_FRONT $WORMHOLE "nextSequence(address)(uint64)" $EMITTER)

# 8. Publish through the L2 front.
cast estimate --rpc-url $L2_FRONT --from $ME $WORMHOLE_SENDER "send(uint32,bytes)" 0 $(cast from-utf8 hello)
cast send --async --rpc-url $L2_FRONT --private-key $PK --gas-limit <estimate plus a margin> \
  $WORMHOLE_SENDER "send(uint32,bytes)" 0 $(cast from-utf8 hello)

# 9. Follow it until the Composer reports `lifecycle` `terminal` and `ownership.reason`
#    `Committed`. The core's event is in the post's L1 block, `ownership.canonical.number`.
#    (Before that, `transactions.l1` is only the proposed post and can change.)
cast rpc --rpc-url $L2_FRONT eez_getCrossChainTransaction <tx hash>
export L1_BLOCK=<ownership.canonical.number>

# 10. Sign the message as the test guardian, in the guardians' place. Sends nothing.
#     Prints VAA, MESSAGE_ID and VALID_ON_CORE (true when the stand-in accepts the signature).
forge script script/messaging/SignPublishedMessage.s.sol \
  --sig "run(address,uint256,address,uint64)" $WORMHOLE $L1_BLOCK $EMITTER $SEQUENCE \
  --rpc-url $L1_FRONT
```

The signed message is what a relayer would hand to the Hydration side. With the real core,
skip step 10 and fetch the guardians' signed message by (2, `EMITTER`, `SEQUENCE`) instead, as
shown at the start of this runbook.

## Governance

The [OpenGov guide](../governance/opengov.md) explains the two contracts. Where the L1 governance executor
already exists, the adapter is installed by rotating the executor's authority to it: the current
authority schedules the rotation, and it runs after the executor's delay unless the committee
executes it earlier. With the variables above and the core from step 1:

```bash
# Once governance is installed, its executor owns the rollup manager.
export MANAGER=$(cast rpc --rpc-url $L1_FRONT eez_composerInfo | jq -r .eezContracts.eezRollupManagerAddress)
export EXECUTOR=$(cast call --rpc-url $L1_FRONT $MANAGER "owner()(address)")
export DISPATCHER=0x00302167F9597b9d90Bd342311c5c4be39BF0Fa0   # Hydration's GovernanceDispatcher

# 11. L1: the adapter for that executor. Prints GOVERNANCE_ADAPTER, ADAPTER_SOURCE_DOMAIN,
#     AUTHORITY_REGISTRY and ROTATE_AUTHORITY_DATA.
forge script script/governance/DeployGovernanceAdapter.s.sol \
  --sig "run(address,address,address)" $WORMHOLE $DISPATCHER $EXECUTOR \
  --rpc-url $L1_FRONT --broadcast --slow --private-key $PK

# 12. Install it with the rotation commands in opengov.md, "Deployment order", using
#     L1_RPC=$L1_FRONT and the executor's current authority's key as AUTHORITY_KEY.

# 13. L2: the L2 executor, and the L1 executor's L2 proxy if it is missing. Prints
#     L2_GOVERNANCE_EXECUTOR, L1_EXECUTOR_PROXY_ON_L2. The script cannot see the L1, so first
#     check that EXECUTOR is the governance executor there: the call returns its registry.
cast call --rpc-url $L1_FRONT $EXECUTOR "AUTHORITY_REGISTRY()(address)"
forge script script/governance/DeployL2GovernanceExecutor.s.sol \
  --sig "run(address,address)" $EEZ_L2 $EXECUTOR \
  --rpc-url $L2_FRONT --broadcast --slow --private-key $PK
```

No script here signs a governance message, so a test network cannot yet send one to the adapter.
Nothing can deliver to the L2 executor yet either: the L1 executor has no way to relay to it
([OpenGov guide](../governance/opengov.md#not-built-yet)).

## ERC-20 route

[`ntt-route-test.sh`](../../../scripts/bridge/ntt-route-test.sh) deploys one
[NTT route](../bridge/spec.md) for an L1 token, deposits it through the Composer's L1 front and
withdraws half through its L2 front. It runs the three [deployment scripts](../bridge/spec.md#8-deployment)
and checks the result after each transfer. Run it from the repository root, with Foundry and
`jq` installed. It refuses Ethereum mainnet. Like the commands above, it assumes the Composer
charges no cross-chain fees.

Pick an L1 token the signing account holds. On Sepolia, use one of these:

| Token | Address | How to get it |
| --- | --- | --- |
| Circle's USDC, 6 decimals | `0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238` | Circle's testnet faucet |
| WETH9, 18 decimals (Uniswap's Sepolia WETH) | `0x7b79995e5f793A07Bc00c21412e50Ecae098E7f9` | `cast send --rpc-url $L1_FRONT --private-key $PK --value 0.01ether <address> "deposit()"` |

Without `L1_TOKEN`, the script deploys a mintable test token
([`DeployTestToken`](../../../bridge/script/ntt/DeployTestToken.s.sol)) and mints the amount.

```bash
L1_FRONT=<the Composer's L1 front> L2_FRONT=<the Composer's L2 front> \
L1_TOKEN=0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238 AMOUNT=2000000 \
PK=<the deployer's key> bash scripts/bridge/ntt-route-test.sh
```

`ACCOUNT=<Foundry keystore name>` can replace `PK`. Set `ETH_PASSWORD` to a file that holds the
keystore password, or each transaction prompts for it. `AMOUNT` is in base units. It defaults to
one whole token. For a token with more than 8 decimals, NTT moves only 8, so `AMOUNT` and its half
must have no smaller digits (with WETH, a multiple of `20000000000`). The script header lists the
other inputs and their defaults.

The script takes these steps:

1. **Preflight.** It reads the chain IDs, the EEZ registry and EEZL2 from `eez_composerInfo`, and
   the rollup ID. If the account has less than `L2_GAS_MIN` on the L2, it creates the account's
   cross-chain proxy on L1 and sends `L2_GAS_FUND` to it through the L1 front. That pays for L2
   gas, since the L2 has no prefunded accounts.
2. **Deploy.** It runs `DeployNttL1` and `ConfigureNttL1` on L1 and `DeployNttL2` on the L2, with
   `--skip-simulation` for the reason above. The L2 token copies the L1 token's name, symbol and
   decimals.
3. **Deposit.** It approves, estimates and sends `transfer(amount, L2_NTT_CHAIN_ID, me)` on the L1
   manager. It follows `eez_getCrossChainTransaction` until the Composer reports `terminal` and
   `Committed`. Then it checks three things on the L2: the account's balance rose by the amount,
   the L2 manager executed the digest of the deposit's `TransferSent` event, and the L1 manager's
   token balance equals the L2 token's supply. It repeats the balance and digest checks at the
   L2's finalized block.
4. **Withdrawal.** It sends half back to the account on chain 2 through the L2 front. It makes the
   same checks on L1, and checks again at the finalized blocks.

Each step prints `NAME=value` lines and appends them to `OUT`
(`bridge/broadcast/ntt-route-test.env` by default, ignored by Git). A rerun with the same `OUT`
resumes after the last completed step. It refuses different inputs, such as another signer, token
or amount. Delete the file to start over.

Read failures this way:

- **`estimate failed`.** The front would reject the transaction. Decode the revert with
  `cast decode-error`. `ExecutionNotInCurrentBlock` means the URL is not a Composer front.
- **`ended without being committed`.** The script prints the Composer's status, which has the
  reason (for example `SimulationFailed` with its diagnostic, or `AttemptsExhausted`).
- **`committed, but ...`.** The Composer settled the transaction but the far side did not pay out.
  Keep the output and `OUT`. This is the case `redeliver` exists for
  ([failure semantics](../bridge/spec.md#7-failure-semantics)).

## Status

Run on a test network: three messages reached the demo app on the L2 (transactions and results in the [run record](../../audits/2026-12-14-hydration-bridge-lark/README.md)). That run used the one-step script [`DeployMessageInboxL1`](https://github.com/galacticcouncil/hydrationX/blob/d2aef973d2c11fdfb505415912b8af134b92bad2/bridge/script/DeployMessageInboxL1.s.sol). Step 2's proxy creation and `DeployL1Inbox` came after it and have only been simulated. Steps 1 and 6–10 ran in the [L2 → Wormhole run](../../audits/2026-12-14-l2-to-wormhole-lark/README.md), in the form they had then (the record lists the differences).

ERC-20 route: run on Sepolia on 2026-12-30 for Circle's USDC. It deployed the route, deposited
2 USDC and withdrew 1 USDC through the live Composer, and the balances, executed digests and
reserve matched supply after each transfer, also at the finalized blocks (addresses,
transactions and results in the [run record](../../audits/2026-12-30-ntt-route-sepolia/README.md)).
