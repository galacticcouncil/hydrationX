// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {EEZBase} from "eez-core-protocol/src/base/EEZBase.sol";
import {PausableUpgradeable} from "native-token-transfers/libraries/PausableUpgradeable.sol";
import {NttManager} from "native-token-transfers/NttManager/NttManager.sol";
import {toWormholeFormat} from "wormhole-solidity-sdk/Utils.sol";

import {EEZTransceiver} from "../../src/ntt/EEZTransceiver.sol";
import {BridgeIntegrationBase} from "../eez/BridgeIntegrationBase.sol";
import {NttRouteFixture} from "./NttRouteFixture.sol";

/// @notice A deposit router shared by many users: the NTT message's sender is the router, so two
///         users depositing the same amount to the same recipient produce identical messages.
contract SharedRouter {
    error Undo();

    function deposit(NttManager manager, IERC20 token, uint256 amount, uint16 toChain, bytes32 to) public {
        token.approve(address(manager), amount);
        manager.transfer(amount, toChain, to);
    }

    function depositThenRevert(NttManager manager, IERC20 token, uint256 amount, uint16 toChain, bytes32 to) external {
        deposit(manager, token, amount, toChain, to);
        revert Undo();
    }
}

/// @notice A successful L1 transaction whose deposit sub-frame reverts: it catches the revert.
contract LookupDepositMaker {
    function run(
        SharedRouter router,
        NttManager manager,
        IERC20 token,
        uint256 amount,
        uint16 toChain,
        bytes32 to
    )
        external
    {
        try router.depositThenRevert(manager, token, amount, toChain, to) {} catch {}
    }
}

/// @notice Calls `redeliver` inside a frame it then reverts, which leaves a lookup-only entry for
///         its own call.
contract RedeliverThenRevert {
    error Undo();

    function inner(EEZTransceiver transceiver, bytes calldata encodedMessage) external {
        transceiver.redeliver(encodedMessage);
        revert Undo();
    }

    function run(EEZTransceiver transceiver, bytes calldata encodedMessage) external {
        try this.inner(transceiver, encodedMessage) {} catch {}
    }
}

/// @notice The NTT route over the real EEZ contracts in one EVM (real `EEZ` behind its proxy, real
///         `EEZL2`, real cross-chain proxies, mock proof system), with the steps the Composer and
///         prover perform for a deposit and a withdrawal. The test writes the execution entries;
///         EEZ fails a step whose real result differs from its entry.
abstract contract NttRouteIntegrationBase is BridgeIntegrationBase, NttRouteFixture {
    Route internal r;
    address internal bob = makeAddr("bob");

    // ── Steps ───────────────────────────────────────────────────────────────────────────────────

    /// @dev Ethereum -> L2: post the entry, run Alice's L1 transfer, then the L2 delivery.
    function _deposit(address from, address to, uint256 amount) internal returns (bytes32 digest) {
        bytes memory call;
        (call, digest) = _depositCall(from, to, amount);
        bytes32 callHash = _l1ToL2Hash(address(r.l1Transceiver), address(r.l2Transceiver), call);
        _postL1Entry(callHash, DELIVERED_RETURN);

        _fundOnL1(r, from, amount);
        vm.prank(from);
        r.l1Manager.transfer(amount, L2_NTT_CHAIN_ID, toWormholeFormat(to));

        _deliverToL2(address(r.l1Transceiver), address(r.l2Transceiver), call, true, DELIVERED_RETURN, callHash);
    }

    /// @dev L2 -> Ethereum: load the table entry, run the L2 transfer, then the L1 execution.
    function _withdraw(address from, address to, uint256 amount) internal returns (bytes32 digest) {
        bytes memory encoded;
        (encoded, digest) = _expectedMessage(r.l2Manager, r.l1Manager, from, to, amount);
        bytes memory call = _receiveCall(encoded);
        bytes32 outgoing = _l2ToL1Hash(address(r.l2Transceiver), address(r.l1Transceiver), call);
        _loadL2Entry(outgoing, DELIVERED_RETURN);

        vm.startPrank(from);
        r.l2Token.approve(address(r.l2Manager), amount);
        r.l2Manager.transfer(amount, ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(to));
        vm.stopPrank();

        _executeOnL1(address(r.l2Transceiver), address(r.l1Transceiver), call, true, DELIVERED_RETURN, outgoing);
    }

    function _depositCall(address from, address to, uint256 amount) internal view returns (bytes memory, bytes32) {
        (bytes memory encoded, bytes32 digest) = _expectedMessage(r.l1Manager, r.l2Manager, from, to, amount);
        return (_receiveCall(encoded), digest);
    }

    function _assertBacked() internal view {
        assertEq(r.l2Token.totalSupply(), r.l1Token.balanceOf(address(r.l1Manager)), "L2 supply == L1 reserve");
    }
}

contract NttRouteIntegrationTest is NttRouteIntegrationBase {
    function setUp() public override {
        super.setUp();
        r = _deployRoute(address(rollups), address(managerL2), L2_ROLLUP_ID, 6);
        // Deployment step: the L1 transceiver's proxy on the L2 must exist before the first
        // deposit is composed (docs/hydration/messaging/guide.md, rule 1).
        managerL2.createCrossChainProxy(address(r.l1Transceiver), MAINNET_ROLLUP_ID);
    }

    // ── Both directions ─────────────────────────────────────────────────────────────────────────

    function test_depositThenWithdraw_keepsSupplyEqualToTheReserve() public {
        bytes32 depositDigest = _deposit(alice, bob, 1000e6);
        assertEq(r.l1Token.balanceOf(address(r.l1Manager)), 1000e6, "locked on L1");
        assertEq(r.l2Token.balanceOf(bob), 1000e6, "minted on L2");
        assertTrue(r.l2Manager.isMessageExecuted(depositDigest));
        _assertBacked();

        bytes32 withdrawDigest = _withdraw(bob, alice, 300e6);
        assertEq(r.l2Token.balanceOf(bob), 700e6, "burned on L2");
        assertEq(r.l1Token.balanceOf(alice), 300e6, "released on L1");
        assertTrue(r.l1Manager.isMessageExecuted(withdrawDigest));
        _assertBacked();
    }

    /// @dev The L2 transceiver accepts the call only from the L1 transceiver's proxy that EEZ
    ///      created; the L1 one only from the L2 transceiver's proxy on L1.
    function test_theTransceiversAuthenticateEachOthersEEZProxies() public {
        _deposit(alice, bob, 1e6);
        _withdraw(bob, alice, 1e6);

        address l1ProxyOnL2 = managerL2.computeCrossChainProxyAddress(address(r.l1Transceiver), MAINNET_ROLLUP_ID);
        (bool isProxy, address original, uint64 rollupId) = managerL2.authorizedProxies(l1ProxyOnL2);
        assertTrue(isProxy);
        assertEq(original, address(r.l1Transceiver));
        assertEq(rollupId, MAINNET_ROLLUP_ID);

        address l2ProxyOnL1 = rollups.computeCrossChainProxyAddress(address(r.l2Transceiver), L2_ROLLUP_ID);
        (isProxy, original, rollupId) = rollups.authorizedProxies(l2ProxyOnL1);
        assertTrue(isProxy);
        assertEq(original, address(r.l2Transceiver));
        assertEq(rollupId, L2_ROLLUP_ID);
    }

    // ── Failures stay on both sides ─────────────────────────────────────────────────────────────

    /// @dev If the L2 side refuses (here: its manager is paused), the Composer composes a failed
    ///      entry and Alice's L1 transfer reverts with the L2 error, so nothing is locked.
    function test_deposit_anL2RefusalRevertsTheL1Transfer() public {
        (bytes memory call,) = _depositCall(alice, bob, 1000e6);
        r.l2Manager.pause();
        bytes memory refusal = abi.encodeWithSelector(PausableUpgradeable.RequireContractIsNotPaused.selector);

        vm.prank(managerL2.computeCrossChainProxyAddress(address(r.l1Transceiver), MAINNET_ROLLUP_ID));
        (bool ok, bytes memory ret) = address(r.l2Transceiver).call(call);
        assertFalse(ok);
        assertEq(ret, refusal, "the L2 side's real result");

        _postL1Entry(_l1ToL2Hash(address(r.l1Transceiver), address(r.l2Transceiver), call), false, refusal);
        _fundOnL1(r, alice, 1000e6);
        vm.prank(alice);
        vm.expectRevert(refusal);
        r.l1Manager.transfer(1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        assertEq(r.l1Token.balanceOf(alice), 1000e6);
        _assertBacked();
    }

    /// @dev If the L1 side refuses, the L2 transfer reverts with the L1 error, so nothing burns.
    function test_withdraw_anL1RefusalRevertsTheL2Transfer() public {
        _deposit(alice, bob, 1000e6);
        (bytes memory encoded,) = _expectedMessage(r.l2Manager, r.l1Manager, bob, alice, 300e6);
        bytes memory call = _receiveCall(encoded);
        r.l1Manager.pause();
        bytes memory refusal = abi.encodeWithSelector(PausableUpgradeable.RequireContractIsNotPaused.selector);

        _loadL2Entry(_l2ToL1Hash(address(r.l2Transceiver), address(r.l1Transceiver), call), false, refusal);
        vm.startPrank(bob);
        r.l2Token.approve(address(r.l2Manager), 300e6);
        vm.expectRevert(refusal);
        r.l2Manager.transfer(300e6, ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(alice));
        vm.stopPrank();
        assertEq(r.l2Token.balanceOf(bob), 1000e6);
        _assertBacked();
    }

    // ── The lookup-only deposit hazard ──────────────────────────────────────────────────────────

    /// @dev EEZ composes a deposit made inside an L1 frame that reverts afterwards as a lookup-only
    ///      entry: it predicts the receipt and applies nothing on L2. A later identical deposit in
    ///      the same L1 block consumes that leftover entry, locks real tokens and mints nothing.
    ///      Identical means same sender and same sequence: here, a shared router reused after the
    ///      reverted frame rolled the sequence back. The reserve keeps a surplus until someone
    ///      redelivers; the L2 manager's `isMessageExecuted` is the only proof of delivery.
    function test_deposit_aLookupEntryConsumedByAnIdenticalDepositLocksWithoutMinting() public {
        (, bytes32 digest) = _lockWithoutMinting();
        assertEq(r.l1Token.balanceOf(address(r.l1Manager)), 1000e6, "locked on L1");
        assertEq(r.l2Token.totalSupply(), 0, "nothing minted");
        assertFalse(r.l2Manager.isMessageExecuted(digest), "the L2 record shows no delivery");
    }

    /// @dev Anyone resends the recorded message in a later L1 block; the Composer composes it like
    ///      any deposit and the L2 side mints. The deposit's own sequence keeps it unique on L2.
    function test_deposit_redeliveryRecoversALookupLockedDeposit() public {
        (bytes memory encoded, bytes32 digest) = _lockWithoutMinting();
        _redeliverAsKeeper(encoded);

        assertEq(r.l2Token.balanceOf(bob), 1000e6, "minted on L2");
        assertTrue(r.l2Manager.isMessageExecuted(digest));
        _assertBacked();
    }

    /// @dev An attacker redelivers inside a frame it reverts, so the Composer composes a
    ///      lookup-only entry for the attacker's call. The redelivery carries its caller, so the
    ///      keeper's call in the same block cannot consume that entry: it fails instead of
    ///      reporting a delivery that did not happen. The keeper's redelivery in a later block
    ///      delivers.
    function test_redeliver_anotherCallersRevertedRedeliveryCannotCompleteTheKeepers() public {
        (bytes memory encoded, bytes32 digest) = _lockWithoutMinting();
        address attacker = makeAddr("attacker");
        address keeper = makeAddr("keeper");
        RedeliverThenRevert attack = new RedeliverThenRevert();

        bytes memory attackerCall = _receiveCall(_redelivered(encoded, address(attack)));
        _postLookupOnlyEntry(
            _l1ToL2Hash(address(r.l1Transceiver), address(r.l2Transceiver), attackerCall), DELIVERED_RETURN
        );
        vm.prank(attacker);
        attack.run(r.l1Transceiver, encoded);

        vm.prank(keeper);
        vm.expectRevert(EEZBase.ExecutionNotFound.selector);
        r.l1Transceiver.redeliver(encoded);
        assertEq(r.l2Token.totalSupply(), 0, "nothing minted");
        assertFalse(r.l2Manager.isMessageExecuted(digest), "still undelivered");

        _redeliverAsKeeper(encoded);
        assertEq(r.l2Token.balanceOf(bob), 1000e6, "minted on L2");
        assertTrue(r.l2Manager.isMessageExecuted(digest));
        _assertBacked();
    }

    /// @dev A keeper's redelivery in a new block, composed like any deposit: its entry, the L1
    ///      call and the L2 delivery.
    function _redeliverAsKeeper(bytes memory encoded) internal {
        address keeper = makeAddr("keeper");
        bytes memory call = _receiveCall(_redelivered(encoded, keeper));
        bytes32 callHash = _l1ToL2Hash(address(r.l1Transceiver), address(r.l2Transceiver), call);

        _postL1Entry(callHash, DELIVERED_RETURN);
        vm.prank(keeper);
        r.l1Transceiver.redeliver(encoded);
        _deliverToL2(address(r.l1Transceiver), address(r.l2Transceiver), call, true, DELIVERED_RETURN, callHash);
    }

    /// @dev Runs the hazard: [post lookup-only entry, tx1 deposit in a reverted frame] then tx2,
    ///      the identical deposit, in the same L1 block.
    function _lockWithoutMinting() internal returns (bytes memory encoded, bytes32 digest) {
        SharedRouter router = new SharedRouter();
        (encoded, digest) = _expectedMessage(r.l1Manager, r.l2Manager, address(router), bob, 1000e6);
        bytes32 callHash = _l1ToL2Hash(address(r.l1Transceiver), address(r.l2Transceiver), _receiveCall(encoded));
        r.l1Token.mint(address(router), 1000e6);

        // Composer bundle [post, tx1]: tx1's deposit frame is reverted afterwards.
        _postLookupOnlyEntry(callHash, DELIVERED_RETURN);
        bytes32 rootBefore = _getRollupState(L2_ROLLUP_ID);
        new LookupDepositMaker().run(router, r.l1Manager, r.l1Token, 1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        assertEq(rollups.entryQueueIndex(L2_ROLLUP_ID), 0, "tx1's consumption rolled back");
        assertEq(r.l1Manager.nextMessageSequence(), 0, "tx1's sequence rolled back");

        // tx2, same L1 block, straight to L1: the identical deposit gets the predicted receipt.
        router.deposit(r.l1Manager, r.l1Token, 1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        assertEq(_getRollupState(L2_ROLLUP_ID), rootBefore, "nothing applied on L2");
    }
}
