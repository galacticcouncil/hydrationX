// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Script, console} from "forge-std/Script.sol";

import {NttManager} from "native-token-transfers/NttManager/NttManager.sol";
import {toWormholeFormat} from "wormhole-solidity-sdk/Utils.sol";

import {EEZTransceiver} from "../../src/ntt/EEZTransceiver.sol";
import {IProxyRegistry} from "../../src/eez/IProxyRegistry.sol";

/// @title ConfigureNttL1
/// @notice Step 3 of 3 for one asset route: on Ethereum, name the L2 manager and transceiver from
///         `DeployNttL2` as the peers of the L1 ones from `DeployNttL1`, and create the L2
///         transceiver's EEZ proxy on Ethereum. The broadcasting account must own the L1 manager.
/// @dev The L2 token's decimals equal the original token's, as `DeployNttL2` requires, so the
///      manager's own token decimals are the peer's.
///
///      Call shape, from `bridge/`:
///        forge script script/ntt/ConfigureNttL1.s.sol \
///          --sig "run(address,address,address,address,address)" \
///          $EEZ_L1 $L1_NTT_MANAGER $L1_EEZ_TRANSCEIVER $L2_NTT_MANAGER $L2_EEZ_TRANSCEIVER \
///          --rpc-url $L1_RPC [--broadcast --slow --private-key $PK]
contract ConfigureNttL1 is Script {
    function run(
        address eez,
        NttManager l1Manager,
        EEZTransceiver l1Transceiver,
        address l2Manager,
        address l2Transceiver
    )
        external
    {
        require(l1Transceiver.nttManager() == address(l1Manager), "transceiver serves another manager");
        require(address(l1Transceiver.REGISTRY()) == eez, "transceiver uses another EEZ registry");
        require(l2Manager != address(0) && l2Transceiver != address(0), "L2 manager or transceiver missing");
        uint16 l2NttChainId = l1Transceiver.PEER_NTT_CHAIN_ID();
        uint64 l2RollupId = l1Transceiver.PEER_ROLLUP_ID();

        vm.startBroadcast();
        l1Manager.setPeer(l2NttChainId, toWormholeFormat(l2Manager), l1Manager.tokenDecimals(), 0);
        l1Transceiver.setPeerTransceiver(l2Transceiver);
        IProxyRegistry(eez).getOrCreateCrossChainProxy(l2Transceiver, l2RollupId);
        vm.stopBroadcast();

        console.log("L1 route configured: L2 NTT chain %s, rollup %s", l2NttChainId, l2RollupId);
    }
}
