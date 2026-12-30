// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Script, console} from "forge-std/Script.sol";

import {IManagerBase} from "native-token-transfers/interfaces/IManagerBase.sol";
import {NttManager} from "native-token-transfers/NttManager/NttManager.sol";

import {EEZTransceiver} from "../../src/ntt/EEZTransceiver.sol";
import {IProxyRegistry} from "../../src/eez/IProxyRegistry.sol";
import {IEEZRollups} from "../../src/eez/IEEZRollups.sol";
import {NttDeployment} from "./NttDeployment.sol";

/// @title DeployNttL1
/// @notice Step 1 of 3 for one asset route: on Ethereum, the LOCKING manager that holds the
///         original token and its `EEZTransceiver`, both owned by the broadcasting account.
/// @dev Then run `DeployNttL2` on the L2 and `ConfigureNttL1` back here. Until `ConfigureNttL1`
///      names the L2 peers, the manager can send nowhere. See `docs/hydration/bridge/spec.md`.
///
///      Outputs: L1_NTT_MANAGER=<addr>, L1_EEZ_TRANSCEIVER=<addr>
///
///      Call shape, from `bridge/`:
///        forge script script/ntt/DeployNttL1.s.sol \
///          --sig "run(address,address,uint64,uint16)" $EEZ_L1 $TOKEN $L2_ROLLUP_ID $L2_NTT_CHAIN_ID \
///          --rpc-url $L1_RPC [--broadcast --slow --private-key $PK]
contract DeployNttL1 is Script {
    function run(
        address eez,
        address token,
        uint64 l2RollupId,
        uint16 l2NttChainId
    )
        external
        returns (NttManager manager, EEZTransceiver transceiver)
    {
        require(eez.code.length > 0, "EEZ address has no code");
        require(token.code.length > 0, "token address has no code");
        require(l2RollupId != NttDeployment.ETHEREUM_ROLLUP_ID, "L2 rollup ID must not be Ethereum's");
        require(
            l2NttChainId != 0 && l2NttChainId != NttDeployment.ETHEREUM_NTT_CHAIN_ID,
            "L2 NTT chain ID must be nonzero and not Ethereum's"
        );
        // Fails if `eez` is not an EEZ registry.
        IProxyRegistry(eez).computeCrossChainProxyAddress(address(1), l2RollupId);
        (address rollupContract,,) = IEEZRollups(eez).rollups(l2RollupId);
        require(rollupContract != address(0), "rollup not registered on this EEZ registry");

        vm.startBroadcast();
        manager = NttDeployment.manager(token, IManagerBase.Mode.LOCKING, NttDeployment.ETHEREUM_NTT_CHAIN_ID);
        transceiver = NttDeployment.transceiver(manager, eez, l2NttChainId, l2RollupId);
        vm.stopBroadcast();

        console.log("L1_NTT_MANAGER=%s", address(manager));
        console.log("L1_EEZ_TRANSCEIVER=%s", address(transceiver));
    }
}
