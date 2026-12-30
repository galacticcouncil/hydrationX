// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Script, console} from "forge-std/Script.sol";

import {TestToken} from "../../test/ntt/mocks/TestToken.sol";

/// @title DeployTestToken
/// @notice Test networks only. Deploys an ERC-20 to bridge in place of a real asset, and mints
///         `amount` to `recipient`. Anyone can mint it, so it has no value.
/// @dev Refuses Ethereum mainnet. The token is the test suite's `TestToken`: symbol "USDT",
///      6 decimals, no transfer fee unless someone sets one.
///
///      Outputs: L1_TOKEN=<addr>
///
///      Call shape, from `bridge/`:
///        forge script script/ntt/DeployTestToken.s.sol \
///          --sig "run(address,uint256)" $RECIPIENT $AMOUNT \
///          --rpc-url $L1_RPC [--broadcast --private-key $PK]
contract DeployTestToken is Script {
    function run(address recipient, uint256 amount) external returns (TestToken token) {
        require(block.chainid != 1, "test token: not on Ethereum mainnet");
        require(recipient != address(0), "recipient missing");

        vm.startBroadcast();
        token = new TestToken("USDT", 6);
        token.mint(recipient, amount);
        vm.stopBroadcast();

        console.log("L1_TOKEN=%s", address(token));
    }
}
