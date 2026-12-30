// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ConfigureNttL1} from "../../script/ntt/ConfigureNttL1.s.sol";
import {DeployNttL1} from "../../script/ntt/DeployNttL1.s.sol";
import {DeployNttL2} from "../../script/ntt/DeployNttL2.s.sol";
import {TestToken} from "./mocks/TestToken.sol";
import {NttRouteIntegrationBase} from "./NttRouteIntegration.t.sol";

/// @notice The three deploy scripts, run against the real EEZ contracts in one EVM, produce a
///         route that deposits and withdraws.
contract NttDeployScriptsTest is NttRouteIntegrationBase {
    address internal deployer;

    function setUp() public override {
        super.setUp();
        deployer = tx.origin; // the account `vm.startBroadcast()` uses in a test
        r.l1Token = new TestToken("USDT", 6);

        (r.l1Manager, r.l1Transceiver) =
            new DeployNttL1().run(address(rollups), address(r.l1Token), L2_ROLLUP_ID, L2_NTT_CHAIN_ID);
        DeployNttL2.Deployed memory l2 = new DeployNttL2()
            .run(
                address(managerL2),
                "Hydration USDT",
                "hUSDT",
                6,
                L2_NTT_CHAIN_ID,
                address(r.l1Manager),
                address(r.l1Transceiver)
            );
        (r.l2Token, r.l2Manager, r.l2Transceiver) = (l2.token, l2.manager, l2.transceiver);
        new ConfigureNttL1()
            .run(address(rollups), r.l1Manager, r.l1Transceiver, address(r.l2Manager), address(r.l2Transceiver));
    }

    function test_scriptsBuildAWorkingRoute() public {
        _deposit(alice, bob, 1000e6);
        assertEq(r.l2Token.balanceOf(bob), 1000e6);
        _withdraw(bob, alice, 400e6);
        assertEq(r.l1Token.balanceOf(alice), 400e6);
        _assertBacked();
    }

    function test_scriptsLeaveTheBroadcasterOwningEverything() public view {
        assertEq(r.l1Manager.owner(), deployer);
        assertEq(r.l2Manager.owner(), deployer);
        assertEq(r.l1Transceiver.owner(), deployer);
        assertEq(r.l2Transceiver.owner(), deployer);
        assertEq(r.l2Token.owner(), deployer);
        assertEq(r.l2Token.minter(), address(r.l2Manager));
    }

    function test_scriptsConfigureOneTransceiverAtThresholdOneAndBothPeers() public view {
        assertEq(r.l1Manager.getThreshold(), 1);
        assertEq(r.l2Manager.getThreshold(), 1);
        assertEq(r.l1Manager.getTransceivers().length, 1);
        assertEq(r.l2Manager.getTransceivers().length, 1);
        assertEq(r.l1Manager.getPeer(L2_NTT_CHAIN_ID).peerAddress, bytes32(uint256(uint160(address(r.l2Manager)))));
        assertEq(
            r.l2Manager.getPeer(ETHEREUM_NTT_CHAIN_ID).peerAddress, bytes32(uint256(uint160(address(r.l1Manager))))
        );
        assertEq(r.l1Transceiver.peerTransceiver(), address(r.l2Transceiver));
        assertEq(r.l2Transceiver.peerTransceiver(), address(r.l1Transceiver));
        (bool isProxy,,) = managerL2.authorizedProxies(
            managerL2.computeCrossChainProxyAddress(address(r.l1Transceiver), MAINNET_ROLLUP_ID)
        );
        assertTrue(isProxy, "L1 transceiver proxy on L2");
        (isProxy,,) =
            rollups.authorizedProxies(rollups.computeCrossChainProxyAddress(address(r.l2Transceiver), L2_ROLLUP_ID));
        assertTrue(isProxy, "L2 transceiver proxy on L1");
    }

    function test_deployNttL1_refusesBadInputs() public {
        DeployNttL1 script = new DeployNttL1();
        vm.expectRevert("L2 rollup ID must not be Ethereum's");
        script.run(address(rollups), address(r.l1Token), 0, L2_NTT_CHAIN_ID);
        vm.expectRevert("L2 NTT chain ID must be nonzero and not Ethereum's");
        script.run(address(rollups), address(r.l1Token), L2_ROLLUP_ID, ETHEREUM_NTT_CHAIN_ID);
        vm.expectRevert("rollup not registered on this EEZ registry");
        script.run(address(rollups), address(r.l1Token), 77, L2_NTT_CHAIN_ID);
        vm.expectRevert("token address has no code");
        script.run(address(rollups), makeAddr("no token"), L2_ROLLUP_ID, L2_NTT_CHAIN_ID);
    }

    function test_configureNttL1_refusesAMismatchedTransceiver() public {
        ConfigureNttL1 script = new ConfigureNttL1();
        vm.expectRevert("transceiver serves another manager");
        script.run(address(rollups), r.l2Manager, r.l1Transceiver, address(r.l2Manager), address(r.l2Transceiver));
        vm.expectRevert("transceiver uses another EEZ registry");
        script.run(address(managerL2), r.l1Manager, r.l1Transceiver, address(r.l2Manager), address(r.l2Transceiver));
    }
}
