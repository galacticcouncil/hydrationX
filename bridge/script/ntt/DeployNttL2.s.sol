// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Script, console} from "forge-std/Script.sol";

import {IManagerBase} from "native-token-transfers/interfaces/IManagerBase.sol";
import {NttManager} from "native-token-transfers/NttManager/NttManager.sol";
import {toWormholeFormat} from "wormhole-solidity-sdk/Utils.sol";

import {EEZTransceiver} from "../../src/ntt/EEZTransceiver.sol";
import {BridgedToken} from "../../src/ntt/BridgedToken.sol";
import {IProxyRegistry} from "../../src/eez/IProxyRegistry.sol";
import {NttDeployment} from "./NttDeployment.sol";

/// @title DeployNttL2
/// @notice Step 2 of 3 for one asset route: on the L2, the representation token, its BURNING
///         manager and `EEZTransceiver`, all owned by the broadcasting account, wired to the
///         Ethereum side from `DeployNttL1`.
/// @dev Also creates the L1 transceiver's EEZ proxy on the L2, the only caller the L2 transceiver
///      accepts: the Composer simulates a deposit's L2 delivery from that proxy without creating
///      it, so every deposit fails until it exists. `decimals` must equal the original token's.
///
///      Outputs: L2_TOKEN=<addr>, L2_NTT_MANAGER=<addr>, L2_EEZ_TRANSCEIVER=<addr>
///
///      Call shape, from `bridge/`:
///        forge script script/ntt/DeployNttL2.s.sol \
///          --sig "run(address,string,string,uint8,uint16,address,address)" \
///          $EEZ_L2 "$NAME" "$SYMBOL" $DECIMALS $L2_NTT_CHAIN_ID $L1_NTT_MANAGER $L1_EEZ_TRANSCEIVER \
///          --rpc-url $L2_RPC [--broadcast --slow --private-key $PK]
contract DeployNttL2 is Script {
    struct Deployed {
        BridgedToken token;
        NttManager manager;
        EEZTransceiver transceiver;
    }

    function run(
        address eezL2,
        string calldata name,
        string calldata symbol,
        uint8 decimals,
        uint16 l2NttChainId,
        address l1Manager,
        address l1Transceiver
    )
        external
        returns (Deployed memory d)
    {
        require(eezL2.code.length > 0, "EEZL2 address has no code");
        require(l1Manager != address(0) && l1Transceiver != address(0), "L1 manager or transceiver missing");
        require(decimals != 0, "decimals must be nonzero");

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        d.token = new BridgedToken(name, symbol, decimals, deployer);
        d.manager = NttDeployment.manager(address(d.token), IManagerBase.Mode.BURNING, l2NttChainId);
        d.transceiver = NttDeployment.transceiver(
            d.manager, eezL2, NttDeployment.ETHEREUM_NTT_CHAIN_ID, NttDeployment.ETHEREUM_ROLLUP_ID
        );
        d.manager.setPeer(NttDeployment.ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(l1Manager), decimals, 0);
        d.transceiver.setPeerTransceiver(l1Transceiver);
        d.token.setMinter(address(d.manager));
        IProxyRegistry(eezL2).getOrCreateCrossChainProxy(l1Transceiver, NttDeployment.ETHEREUM_ROLLUP_ID);
        vm.stopBroadcast();

        _check(eezL2, l1Transceiver, d);
        console.log("L2_TOKEN=%s", address(d.token));
        console.log("L2_NTT_MANAGER=%s", address(d.manager));
        console.log("L2_EEZ_TRANSCEIVER=%s", address(d.transceiver));
    }

    function _check(address eezL2, address l1Transceiver, Deployed memory d) internal view {
        address proxy = IProxyRegistry(eezL2).computeCrossChainProxyAddress(l1Transceiver, 0);
        (bool isProxy, address original, uint64 rollupId) = IProxyRegistry(eezL2).authorizedProxies(proxy);
        require(isProxy && original == l1Transceiver && rollupId == 0, "L1 transceiver proxy not registered");
        require(d.manager.getThreshold() == 1, "threshold must be 1");
        require(d.token.minter() == address(d.manager), "minter not set");
    }
}
