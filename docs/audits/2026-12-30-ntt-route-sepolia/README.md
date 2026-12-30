# NTT ERC-20 route on Sepolia: deployment, deposit and withdrawal

| Field | Value |
| --- | --- |
| Date and status | 2026-12-30 (UTC). Completed: the route was deployed for Circle's Sepolia USDC, and one deposit and one withdrawal went through the live Composer. Both held at the finalized blocks. Remaining work is listed under [Open work](#open-work). |
| Scope | Deploy one [NTT route](../../hydration/bridge/spec.md) with the repository's deployment scripts, deposit 2 USDC from Sepolia to the L2 and withdraw 1 USDC back, through the Composer's public fronts. Check balances, executed digests and L1 reserve against L2 supply after each transfer, also at finalized blocks. Not covered: lookup-only entries and `redeliver`, refusal paths, pause, ownership handover, fee-charging tokens, cross-chain fees (off on Sepolia), more than one transfer each way. |
| Source | `galacticcouncil/hydrationX`, branch `feat/l1-bridge` at `26e554eb5f0cd6e809a63f56bb135ac9901e801a`. The contracts and deployment scripts that ran (`bridge/src/`, `bridge/script/ntt/`, `bridge/foundry.toml`) are unchanged from that commit. The driver [`scripts/bridge/ntt-route-test.sh`](../../../scripts/bridge/ntt-route-test.sh) was not yet committed; the SHA-256 of the version that ran is under [Evidence](#evidence). `DeployTestToken.s.sol` did not run. |
| Protocol | `eez-core-protocol` pinned at `84a5b5207880f192a6a5896cbfe0bac5249db47f`; NTT `c636cc15b07969e4b44de7e466c999c07e7387a9` (`v2.0.0+evm`). The Sepolia network runs Core v0.1.0 (`353a45e`), 34 commits after the pin. The route calls only `getOrCreateCrossChainProxy`, `computeCrossChainProxyAddress`, `authorizedProxies` and `rollups` on it, whose behaviour those commits do not change. |
| Executables | The deployer's own Foundry (version not recorded); solc 0.8.34, legacy pipeline with 200 optimizer runs for the NTT route (the `ntt` compiler profile in [`bridge/foundry.toml`](../../../bridge/foundry.toml)). Off-chain, the Sepolia network's Composer, signers and nodes are those of its deployment (`deployments/sepolia-426942/README.md` on the `sepolia` branch: hydrationX `feeddbb7`); their running revisions were not queried. |
| Environment | L1: Ethereum Sepolia, chain 11155111, front `https://testnet-rpc-l1.x.hydration.cloud`. L2: chain 426942, EEZ rollup ID 1, front `https://testnet-rpc.x.hydration.cloud`. Explorers [Etherscan](https://sepolia.etherscan.io) and [Blockscout](https://testnet-explorer.x.hydration.cloud). EEZ registry `0x4cb384e37d38a4b14ff3d2c294e43f17a8c1a626`, EEZL2 `0x4b2760f84b83d6b3829e30a7573b0172b6d6402c`. Every transaction we sent came from the deployer `0x61b585F214cE7B756289d9a309d794dd8b7A4ecA`, which already held 0.01 ETH on the L2, so the script's L2 gas funding did not run. |
| Related records | [Specification](../../hydration/bridge/spec.md), [runbook section](../../hydration/operations/bridge-testnet.md#erc-20-route), [security review](../2026-12-30-ntt-eez-transceiver/README.md) |

## What happened

The deployment came first. Each transfer then went through the Composer, which held the user's
transaction until it could settle both sides in one L1 block. "L1 transceiver proxy" is the L1
transceiver's EEZ proxy on the L2, and "L2 transceiver proxy" is the L2 transceiver's EEZ proxy
on Sepolia. Each transceiver accepts calls only from its peer's proxy.

```text
Deployment: the deployer's own transactions, passed through the fronts

Sepolia (L1)      DeployNttL1     manager, transceiver                  blocks 12443372–12443379
HydrationX (L2)   DeployNttL2     token, manager, transceiver, peers,   blocks 296947–296961
                                  minter, L1 transceiver's L2 proxy
Sepolia (L1)      ConfigureNttL1  peers, L2 transceiver's L1 proxy      blocks 12443383–12443385
```

```text
Deposit: 2 USDC from Sepolia to HydrationX

Deployer            Composer               Sepolia (L1)             HydrationX (L2)
  │                     │                        │                         │
  ├─ approve(L1 manager, 2 USDC) ───────────────►│                         │
  │                     │                        │                         │
  ├─ transfer 2 USDC ──►│                        │                         │
  │                     │ transfer(2, 4242, me)  │                         │
  │                     │ via L1 front: 0xcaca…  │                         │
  │                     │ simulates both sides,  │                         │
  │                     │ holds the transaction  │                         │
  │                     │                        │                         │
  │                     ├─ L2 block 297012, tx 0x6780… ───────────────────►│
  │                     │                        │                         │ type 0x45: EEZL2
  │                     │                        │                         │ → L1 transceiver proxy
  │                     │                        │                         │ → L2 transceiver
  │                     │                        │                         │ → L2 manager executes
  │                     │                        │                         │ → mint 2 to deployer
  │                     │                        │                         │
  │                     ├─ L1 block 12443387 ───►│                         │
  │                     │                        │ tx 244: post 0x9d33…    │
  │                     │                        │ tx 245: 0xcaca…         │
  │                     │                        │ L1 manager locks 2      │
  │                     │                        │ → L1 transceiver        │
  │                     │                        │ → L2 transceiver proxy  │
  │                     │                        │ → EEZ matches the post  │
  │                     │                        │                         │
  │◄─ Committed ────────┤                        │                         │
  │                     │                        │                         │
```

```text
Withdrawal: 1 USDC from HydrationX to Sepolia

Deployer            Composer               Sepolia (L1)             HydrationX (L2)
  │                     │                        │                         │
  ├─ approve(L2 manager, 1 USDC) ─────────────────────────────────────────►│
  │                     │                        │                         │
  ├─ transfer 1 USDC ──►│                        │                         │
  │                     │ transfer(1, 2, me)     │                         │
  │                     │ via L2 front: 0xdf62…  │                         │
  │                     │ simulates both sides,  │                         │
  │                     │ holds the transaction  │                         │
  │                     │                        │                         │
  │                     ├─ L2 block 297426 ───────────────────────────────►│
  │                     │                        │                         │ tx 0x79e1… (type 0x45)
  │                     │                        │                         │ tx 0xdf62…:
  │                     │                        │                         │ L2 manager burns 1
  │                     │                        │                         │ → L2 transceiver
  │                     │                        │                         │ → L1 transceiver proxy
  │                     │                        │                         │ → EEZL2 matches entry
  │                     │                        │                         │
  │                     ├─ L1 block 12443445 ───►│                         │
  │                     │                        │ post 0x2928… runs the   │
  │                     │                        │ L1 side: L2 transceiver │
  │                     │                        │ proxy → L1 transceiver  │
  │                     │                        │ → L1 manager releases   │
  │                     │                        │ 1 USDC to the deployer  │
  │                     │                        │                         │
  │◄─ Committed ────────┤                        │                         │
  │                     │                        │                         │
```

## Findings

- **The deposit and the withdrawal both completed in one L1 block each.** The Composer reports
  both as `terminal`, `Committed`.
  - **Deposit.** The deposit and the Composer's post landed in the same L1 block, 12443387, as
    transactions 244 and 245. The L2 mint ran in L2 block 297012, in a native cross-chain
    transaction (type `0x45`) from the reserved system sender to EEZL2.
  - **Withdrawal.** The user's L2 transaction and a Composer cross-chain transaction ran in L2
    block 297426. The release on Sepolia ran inside the Composer's post in L1 block 12443445.
  - **Waiting.** Neither transfer needed a relay or redeem step. Neither waited for finality.
- **Balances and supply match on both sides.**

  | Point | Deployer, L1 USDC | Deployer, L2 USDC | L1 reserve | L2 supply |
  | --- | --- | --- | --- | --- |
  | Before deposit | 20 | 0 | 0 | 0 |
  | After deposit | 18 | 2 | 2 | 2 |
  | After withdrawal | 19 | 1 | 1 | 1 |

  The L2 manager reports the deposit's digest executed, and the L1 manager the withdrawal's.
  The script checked the deposit again at the L2's finalized block, once L1 finality reached
  block 12443387. The L2's `finalized` tag is derived from L1 finality: it is the last L2 block of
  the highest batch posted at or below the finalized L1 block, capped at safe
  (`on_l1_finalized` in `crates/eez-deriver/src/deriver.rs`). It reached exactly 297012, the
  deposit's L2 block.
- **Sepolia charges several times more for contract creation than Forge's local EVM.** The first
  deployment attempt reverted: transaction `0xb357…c90d` in block 12443343 used 1,980,839 of its
  2,193,670 gas limit. Forge had set the limit from its own simulation. The node's
  `eth_estimateGas` for the same call was 10,706,133. Measured against the node at block
  12443352:

  | Cost | Sepolia node | Earlier schedule (Forge 1.5.1) |
  | --- | --- | --- |
  | Per byte of deployed code | about 1,540 gas | 200 |
  | Contract creation, base | about 210,000 | about 53,000 |
  | Value transfer to a new account | 207,391 | 21,000 |

  The L2 still charged the earlier rates: a 1,000-byte creation was estimated at 256,367. The
  script now passes `--skip-simulation`, so Forge asks the node for each limit. The next attempt
  succeeded. The 21 KB manager implementation used 32,782,546 gas, which Sepolia accepted above the
  16,777,216 per-transaction cap. The runbook tells operators to add the flag on Sepolia.
- **The managers and transceivers have the same addresses on both chains.** The deployer used the
  same nonces for them on both chains (CREATE addresses depend only on deployer and nonce). They
  are distinct contracts. The `TransceiverStructs` library differs: Forge deployed it through the
  CREATE2 factory on Sepolia, and with plain CREATE on the L2.

## Contracts

| Name | Chain | Address |
| --- | --- | --- |
| Original token: Circle USDC (FiatToken v2 proxy, 6 decimals) | L1 | [`0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238`](https://sepolia.etherscan.io/address/0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238) |
| NTT manager (LOCKING), ERC1967 proxy | L1 | [`0xf1133063cf5868c62F08774011B0A76D65DC3867`](https://sepolia.etherscan.io/address/0xf1133063cf5868c62F08774011B0A76D65DC3867) |
| `EEZTransceiver`, ERC1967 proxy | L1 | [`0x10A0AaaA73F975458618C21b3f3AA4615F976A73`](https://sepolia.etherscan.io/address/0x10A0AaaA73F975458618C21b3f3AA4615F976A73) |
| Manager implementation (`NttManagerNoRateLimiting`) | L1 | [`0xa409ecad2932f3c61b822332d60bb4821266ee4e`](https://sepolia.etherscan.io/address/0xa409ecad2932f3c61b822332d60bb4821266ee4e) |
| Transceiver implementation | L1 | [`0x256b3c6545f016b564c51fa9906ed1ef2046aa76`](https://sepolia.etherscan.io/address/0x256b3c6545f016b564c51fa9906ed1ef2046aa76) |
| `TransceiverStructs` library | L1 | [`0x06EAb11e1e0772d373913F0a0FB9Bd1C2131Ecd2`](https://sepolia.etherscan.io/address/0x06EAb11e1e0772d373913F0a0FB9Bd1C2131Ecd2) |
| Representation token: `BridgedToken` "USDC", 6 decimals | L2 | [`0xe1e690038c13cb1296c35Ea50723B9536aa8bFBD`](https://testnet-explorer.x.hydration.cloud/address/0xe1e690038c13cb1296c35Ea50723B9536aa8bFBD) |
| NTT manager (BURNING), ERC1967 proxy, the token's minter | L2 | [`0xf1133063cf5868c62F08774011B0A76D65DC3867`](https://testnet-explorer.x.hydration.cloud/address/0xf1133063cf5868c62F08774011B0A76D65DC3867) |
| `EEZTransceiver`, ERC1967 proxy | L2 | [`0x10A0AaaA73F975458618C21b3f3AA4615F976A73`](https://testnet-explorer.x.hydration.cloud/address/0x10A0AaaA73F975458618C21b3f3AA4615F976A73) |
| Manager implementation | L2 | [`0xa409ecad2932f3c61b822332d60bb4821266ee4e`](https://testnet-explorer.x.hydration.cloud/address/0xa409ecad2932f3c61b822332d60bb4821266ee4e) |
| Transceiver implementation | L2 | [`0x256b3c6545f016b564c51fa9906ed1ef2046aa76`](https://testnet-explorer.x.hydration.cloud/address/0x256b3c6545f016b564c51fa9906ed1ef2046aa76) |
| `TransceiverStructs` library | L2 | [`0xcab9f157b535631d42084eb2c14e98178e242d5d`](https://testnet-explorer.x.hydration.cloud/address/0xcab9f157b535631d42084eb2c14e98178e242d5d) |

The deployer owns both managers, and through them the transceivers, and the L2 token. It holds
the managers' pauser role. NTT chain IDs: Ethereum 2, the L2 4242.

## Transactions

Deployment, on L1 blocks 12443372–12443385 and L2 blocks 296947–296961, all successful:

| Step | Chain | Transactions |
| --- | --- | --- |
| `DeployNttL1` | L1 | library `0xb470763f…ba04`, implementation `0x826179c9…bc5e`, manager proxy `0xa5640d4d…6973` and its initialization `0xa71407ed…2d44`, transceiver implementation `0xab7c13e8…d8d9`, transceiver proxy `0x543731c1…681e` and its initialization `0xd6948600…1de4`, `setTransceiver` `0xf37e652c…6847` |
| `DeployNttL2` | L2 | library `0x440aa527…8d1f`, token `0x9263dac2…7209`, implementation `0x233a9479…55cd`, manager proxy `0x83d1f28d…96b1` and its initialization `0x11625c6b…d961`, transceiver implementation `0x258afadf…9a92`, transceiver proxy `0x16b3be18…e0a4` and its initialization `0xbe5db40c…0847`, `setTransceiver` `0x164755f8…f341`, `setPeer` `0x802c114f…c93d`, `setPeerTransceiver` `0xdaf7a5ad…0db6`, `setMinter` `0xc418ac33…b692`, L1 transceiver's L2 proxy `0x51808e4f…055e` |
| `ConfigureNttL1` | L1 | `setPeer` `0x489ee543…44de`, `setPeerTransceiver` `0x3d0a417f…790a`, L2 transceiver's L1 proxy `0x5d04abcd…80f6` |

Transfers:

| Transfer | Role | Chain | Block | Transaction |
| --- | --- | --- | --- | --- |
| Deposit, 2 USDC | User's `transfer` | L1 | 12443387 | [`0xcacac5604e0c38f11d7dab9396dae926502cbb860d49e2f1c5eab8a4643cfdef`](https://sepolia.etherscan.io/tx/0xcacac5604e0c38f11d7dab9396dae926502cbb860d49e2f1c5eab8a4643cfdef) |
| | Composer's post | L1 | 12443387 | [`0x9d33d4feeb7f4d5ec28ffe6d45d4dd0d05b8171fd8deda160d84c3c185e56c29`](https://sepolia.etherscan.io/tx/0x9d33d4feeb7f4d5ec28ffe6d45d4dd0d05b8171fd8deda160d84c3c185e56c29) |
| | Mint (type `0x45`) | L2 | 297012 | [`0x67808afe9ec3eb654b26d9d4b2474e6306023811b9d99be7ae308af942e82494`](https://testnet-explorer.x.hydration.cloud/tx/0x67808afe9ec3eb654b26d9d4b2474e6306023811b9d99be7ae308af942e82494) |
| Withdrawal, 1 USDC | User's `transfer` | L2 | 297426 | [`0xdf621bfeb2273f9905acdc7f49ca6f7775034c7327b5909fa06c812f089fd5b6`](https://testnet-explorer.x.hydration.cloud/tx/0xdf621bfeb2273f9905acdc7f49ca6f7775034c7327b5909fa06c812f089fd5b6) |
| | Composer cross-chain transaction (type `0x45`) | L2 | 297426 | [`0x79e1ea2ed9eabd54299b7ea32756a3873d5a80ff8a01989516f57fb0209837b9`](https://testnet-explorer.x.hydration.cloud/tx/0x79e1ea2ed9eabd54299b7ea32756a3873d5a80ff8a01989516f57fb0209837b9) |
| | Composer's post, which releases the tokens | L1 | 12443445 | [`0x2928767706f691a35a0f55841059b996c02b8a595d0601234073823979e866d1`](https://sepolia.etherscan.io/tx/0x2928767706f691a35a0f55841059b996c02b8a595d0601234073823979e866d1) |

NTT digests: deposit `0x7cae24fa2cd71047920ad0d670b56947a34ada72c9caeb8e2ad367984306eaab`,
withdrawal `0x4a6a307b8d391a7a1b52154bf820bdfcf4796bc81bd46a08e8cb21c41d15d6d8`.

## Executed checks

The deployer ran `scripts/bridge/ntt-route-test.sh` from the repository root with
`L1_TOKEN=0x1c7D…7238`, `AMOUNT=2000000` and the default `L2_NTT_CHAIN_ID=4242`. Each rerun
resumed from the script's progress file:

1. Stopped in the deployment: the deployer had no Sepolia ETH. No transaction was sent. The
   script then gained a preflight check of the L1 ETH and token balances.
2. Stopped in the deployment: the library transaction ran out of gas, as described above. The
   script then gained `--skip-simulation`.
3. Deployed and configured the route, then deposited and withdrew. Every check passed,
   including those at the finalized blocks, and the script printed `PASS`.

| Question | Check | Evidence | Result |
| --- | --- | --- | --- |
| The scripts deploy a working route on a live network | `DeployNttL1`, `DeployNttL2` and `ConfigureNttL1` and their built-in checks: threshold 1, minter, proxies | Live | Pass after the gas-limit fix (attempt 3) |
| A deposit through the L1 front completes | Composer status; L2 balance +2 USDC; `isMessageExecuted` on the L2 manager | Live | Pass |
| The deposit holds at finality | The same checks at the L2's finalized block | Live | Pass |
| A withdrawal through the L2 front completes | Composer status; L1 balance +1 USDC; `isMessageExecuted` on the L1 manager | Live | Pass |
| Reserve equals supply | L1 manager's USDC balance equals the L2 token's supply, after each transfer | Live | Pass (2 = 2, then 1 = 1) |
| The withdrawal holds at finality | The same checks at the finalized blocks | Live | Pass. Read again at L1 finalized block 12443468 and L2 finalized block 297426: deployer 19 USDC on L1 and 1 on the L2, withdrawal digest executed, reserve 1 = supply 1 |

These were read again independently after the run, from both fronts: the balances and supply in
the table above, both executed digests, and both Composer statuses. The script was rehearsed
before the run on local anvil forks of both fronts, where a scratch relay stood in for the
Composer. That rehearsal could not show the gas-schedule difference, because anvil uses the same
schedule as Forge.

## Evidence

| ID | Contents | Location and digest | Availability |
| --- | --- | --- | --- |
| E1 | Driver script that ran | `scripts/bridge/ntt-route-test.sh`, SHA-256 `a8dc734b5219fb141ea652fb04454bad2d96361a6a7f0851edcd583d3e785428` | Checked in with this record |
| E2 | Addresses, hashes and receipts above | Sepolia and L2 chain state; Forge broadcast files `bridge/broadcast/{DeployNttL1,ConfigureNttL1}.s.sol/11155111/` and `DeployNttL2.s.sol/426942/` | On chain. The broadcast files are local to the deployer's checkout |
| E3 | Composer statuses | `eez_getCrossChainTransaction` on the L1 front (deposit) and the L2 front (withdrawal) | Retrievable while the Composer keeps them. It keeps a bounded number of terminal records, which a restart drops |

## Open work

| Item | Impact | Next step |
| --- | --- | --- |
| One transfer each way, happy path only | Says nothing about failure handling or recovery live | Exercise a refused delivery and `redeliver` on the route ([spec §7](../../hydration/bridge/spec.md#7-failure-semantics)) |
| The deployer holds ownership and the pauser role | Test deployment only | Ownership handover is not scripted ([spec §8](../../hydration/bridge/spec.md#8-deployment)) |
| Running Composer and signer revisions not recorded | Ties the result to the network's deployment only by its documentation | Record the revisions with the network's operators |
