# hydrationX on Sepolia

Use the L2 endpoint for wallets and apps. Use the L1 endpoint to submit an inbound
cross-chain transaction through Composer. Both use test ETH.

| Network | Chain ID | HTTPS RPC | Explorer |
| --- | ---: | --- | --- |
| hydrationX | 426942 | `https://testnet-rpc.x.hydration.cloud` | [Blockscout](https://testnet-explorer.x.hydration.cloud) |
| Ethereum Sepolia | 11155111 | `https://testnet-rpc-l1.x.hydration.cloud` | [Etherscan](https://sepolia.etherscan.io) |

Both endpoints serve [Composer discovery](../../docs/proposals/composer-wallet-discovery.md).
Existing clients can keep using `https://rpc.eez.x.hydration.cloud` for L2 and
`https://rpc-l1.eez.x.hydration.cloud` or `https://testnet-composer.x.hydration.cloud` for L1.

L2 started with [no prefunded accounts](genesis.json). An ordinary Sepolia ETH
transfer stays on L1. To fund a specific L2 address, use the EEZ registry's
cross-chain proxy for that address and rollup ID `1`. The chain ID and rollup ID
serve different purposes. The [first deposit](https://sepolia.etherscan.io/tx/0xf2da33d169bba096ffd29e9c28ac4eefc38140fd2d22256587b603d36ecd155f)
followed the [batch](https://sepolia.etherscan.io/tx/0xdbc7dcb0b9b07672757b0e44479a919b1dc306015dda3781b8a977f80ac9af38)
in the same block. Its proxy belongs to that recipient only.

## Deployment

The [registration](https://sepolia.etherscan.io/tx/0xdbc754e4d8a57e6de3ccde6a0b1edb0fb4b889a90e8683cf64fb519cfd876051)
at L1 block 12,397,670 binds rollup 1 to the [genesis profile](genesis.profile.json).
This deployment uses [hydrationX feeddbb7](https://github.com/galacticcouncil/hydrationX/commit/feeddbb7f4d4340a83aa31e707d10935a2d5b574),
Core v0.1.0, and a threshold of two out of three ECDSA attesters. The signers
run on one host. The test committee also uses a 2-of-3 Safe. Its keys and
the temporary governance authority are operator-managed. OpenGov is not connected.

| Sepolia contract | Address |
| --- | --- |
| Registry | [`0x4cb384e37d38a4b14ff3d2c294e43f17a8c1a626`](https://sepolia.etherscan.io/address/0x4cb384e37d38a4b14ff3d2c294e43f17a8c1a626) |
| Rollup manager | [`0x8c7d69fdea635235a0bbade49d31177135ea1e50`](https://sepolia.etherscan.io/address/0x8c7d69fdea635235a0bbade49d31177135ea1e50) |
| GovernanceExecutor | [`0x76a8bb8a217ebe6f8f52b57abda9f861d3d2b4bf`](https://sepolia.etherscan.io/address/0x76a8bb8a217ebe6f8f52b57abda9f861d3d2b4bf) |
| RuntimeUpgrades | [`0x59b5f0d76dfd91585d8858b8986468201890fc77`](https://sepolia.etherscan.io/address/0x59b5f0d76dfd91585d8858b8986468201890fc77) |

The executor owns the rollup manager and its ProxyAdmin. The deployer retains
the registry and L2 ProxyAdmins. The [V0 reader pins](governance-pins.json)
record the initial release. See [governance](../../docs/hydration/governance.md)
for enforcement limits.

## Verify settlement

Read the block hash committed on Sepolia and resolve it on L2. Repeat later to
check advancement. Ordinary activity uses a five-minute posting interval. An
idle chain can wait 300 L2 blocks. Inclusion also depends on the builder.

```bash
L1=https://testnet-rpc-l1.x.hydration.cloud
L2=https://testnet-rpc.x.hydration.cloud
registry=0x4cb384e37d38a4b14ff3d2c294e43f17a8c1a626
hash=$(cast call --rpc-url "$L1" "$registry" 'rollups(uint64)(address,bytes32,uint256)' 1 | sed -n '2p')
cast block --rpc-url "$L2" "$hash" --json | jq '{number,hash}'
cast block-number --rpc-url "$L2"
```

[Swarm operations](../../deploy/swarm/README.md#sepolia-l1-sync)
