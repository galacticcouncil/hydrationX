# Sepolia rollup stacks

These are the four Swarmpit stacks for [chain 426942](../../../../deployments/sepolia-426942/README.md).
They depend on the existing external volumes, Swarm secrets, configs and overlays.
Resolve `__NODE_ID__` to the current data node and `__NODE_IMAGE__` and
`__SIGNER_IMAGE__` to the corresponding digest-pinned images from the
verified deployment manifest. Check the release hashes against the V0 pins.

| Stack | Definition | Purpose |
| --- | --- | --- |
| `eez-sepolia-sync` | [sync.yml](sync.yml) | Composer with embedded Reth and the existing Lighthouse |
| `eez-sepolia-426942` | [signers.yml](signers.yml) | Three signers with distinct keys and mTLS identities |
| `eez-sepolia-426942-rpc` | [rpc.yml](rpc.yml) | Filtered HTTPS RPCs behind Traefik |
| `eez-sepolia-426942-explorer` | [explorer.yml](explorer.yml) | L2 Blockscout, PostgreSQL, contract verifier and gateway |

The [public RPC names](../../../../deployments/sepolia-426942/README.md) route through
the gateway to Composer on `execution:18999` for Ethereum Sepolia (L1) and
`execution:18998` for hydrationX (L2). After a hostname change, check TLS,
`eth_chainId` and `eez_composerInfo` on each name. Both fronts must still reject
`debug_traceTransaction` and `eez_executionWitnessByBlockHash`.

The parent [sync.yml](../sync.yml) is for initial standalone L1 sync only.
After handoff, keep Composer as the sole writer. Preserve all external volumes
and the existing sync overlay. Stop the explorer and RPC gateways, explorer
workers and database, then execution, signers and beacon. Start beacon and
signers, then execution, RPC and the explorer.
Check [L1 readiness and L2 commitments](../../README.md#sepolia-l1-sync).
Do not generate replacement credentials on restart.

Blockscout indexes the internal L2 RPC at `execution:18688`. Only its gateway
joins the public ingress network. The [database initializer](postgres-init.sh)
runs once on an empty explorer volume. Start PostgreSQL before the backend,
then verify the [latest indexed blocks](https://testnet-explorer.x.hydration.cloud/api/v2/blocks)
against `eth_blockNumber` on the public L2 RPC. Check settlement separately.
