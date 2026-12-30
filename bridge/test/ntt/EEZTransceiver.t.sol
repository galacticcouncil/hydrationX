// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC1967Proxy} from "openzeppelin-contracts/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {NttManager} from "native-token-transfers/NttManager/NttManager.sol";
import {IManagerBase} from "native-token-transfers/interfaces/IManagerBase.sol";
import {INttManager} from "native-token-transfers/interfaces/INttManager.sol";
import {ITransceiver} from "native-token-transfers/interfaces/ITransceiver.sol";
import {PausableUpgradeable} from "native-token-transfers/libraries/PausableUpgradeable.sol";
import {TransceiverStructs} from "native-token-transfers/libraries/TransceiverStructs.sol";
import {OwnableUpgradeable} from "native-token-transfers/libraries/external/OwnableUpgradeable.sol";
import {toWormholeFormat} from "wormhole-solidity-sdk/Utils.sol";

import {NttDeployment} from "../../script/ntt/NttDeployment.sol";
import {DeliveryReceipt} from "../../src/eez/DeliveryReceipt.sol";
import {EEZTransceiver} from "../../src/ntt/EEZTransceiver.sol";
import {IEEZTransceiver} from "../../src/ntt/IEEZTransceiver.sol";
import {MockEezProxy, MockEezRegistry} from "./mocks/MockEez.sol";
import {NttRouteFixture} from "./NttRouteFixture.sol";

/// @notice `EEZTransceiver` with real NTT managers and mock EEZ proxies in one EVM: each proxy
///         replays its caller's call on the peer transceiver, and each registry reports which
///         remote transceiver a proxy represents.
contract EEZTransceiverTest is NttRouteFixture {
    uint64 internal constant L2_ROLLUP_ID = 1;

    MockEezRegistry internal l1Registry;
    MockEezRegistry internal l2Registry;
    Route internal r;
    MockEezProxy internal toL2;
    MockEezProxy internal toL1;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        l1Registry = new MockEezRegistry();
        l2Registry = new MockEezRegistry();
        r = _deployRoute(address(l1Registry), address(l2Registry), L2_ROLLUP_ID, 6);
        (toL2, toL1) = _connect(r);
    }

    /// @dev Register the mock proxies both ways: the L1 transceiver reaches the L2 one through
    ///      `toL2`, which the L2 registry attributes to the L1 transceiver, and the reverse.
    function _connect(Route memory route) internal returns (MockEezProxy l1ToL2, MockEezProxy l2ToL1) {
        l1ToL2 = new MockEezProxy(address(route.l1Transceiver), address(route.l2Transceiver));
        l1Registry.setProxy(address(route.l2Transceiver), L2_ROLLUP_ID, address(l1ToL2));
        l2Registry.authorize(address(l1ToL2), address(route.l1Transceiver), 0);

        l2ToL1 = new MockEezProxy(address(route.l2Transceiver), address(route.l1Transceiver));
        l2Registry.setProxy(address(route.l1Transceiver), 0, address(l2ToL1));
        l1Registry.authorize(address(l2ToL1), address(route.l2Transceiver), L2_ROLLUP_ID);
    }

    function _deposit(Route memory route, address from, address to, uint256 amount) internal returns (uint64) {
        _fundOnL1(route, from, amount);
        vm.prank(from);
        return route.l1Manager.transfer(amount, L2_NTT_CHAIN_ID, toWormholeFormat(to));
    }

    function _depositMessage(address from, address to, uint256 amount) internal view returns (bytes memory, bytes32) {
        return _expectedMessage(r.l1Manager, r.l2Manager, from, to, amount);
    }

    // ── Both directions ─────────────────────────────────────────────────────────────────────────

    function test_deposit_locksOnL1AndMintsOnL2() public {
        (, bytes32 digest) = _depositMessage(alice, bob, 1000e6);

        uint64 sequence = _deposit(r, alice, bob, 1000e6);

        assertEq(sequence, 0);
        assertEq(r.l1Token.balanceOf(alice), 0);
        assertEq(r.l1Token.balanceOf(address(r.l1Manager)), 1000e6, "locked on L1");
        assertEq(r.l2Token.balanceOf(bob), 1000e6, "minted on L2");
        assertEq(r.l2Token.totalSupply(), r.l1Token.balanceOf(address(r.l1Manager)), "supply == reserve");
        assertTrue(r.l2Manager.isMessageExecuted(digest));
    }

    function test_withdraw_burnsOnL2AndReleasesOnL1() public {
        _deposit(r, alice, alice, 1000e6);
        (, bytes32 digest) = _expectedMessage(r.l2Manager, r.l1Manager, alice, bob, 300e6);

        vm.startPrank(alice);
        r.l2Token.approve(address(r.l2Manager), 300e6);
        r.l2Manager.transfer(300e6, ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(bob));
        vm.stopPrank();

        assertEq(r.l2Token.balanceOf(alice), 700e6);
        assertEq(r.l2Token.totalSupply(), 700e6, "burned on L2");
        assertEq(r.l1Token.balanceOf(bob), 300e6, "released on L1");
        assertEq(r.l1Token.balanceOf(address(r.l1Manager)), 700e6, "supply == reserve");
        assertTrue(r.l1Manager.isMessageExecuted(digest));
    }

    /// @dev 18 decimals travel as NTT's 8: amounts below 1e-8 cannot cross, and the manager
    ///      refuses them instead of keeping the dust.
    function test_deposit_eighteenDecimalsTrimsAndRefusesDust() public {
        Route memory weth = _deployRoute(address(l1Registry), address(l2Registry), L2_ROLLUP_ID, 18);
        _connect(weth);

        _deposit(weth, alice, bob, 1.5 ether);
        assertEq(weth.l2Token.balanceOf(bob), 1.5 ether);

        _fundOnL1(weth, alice, 1 ether + 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(INttManager.TransferAmountHasDust.selector, 1 ether + 1, 1));
        weth.l1Manager.transfer(1 ether + 1, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
    }

    // ── Sending ─────────────────────────────────────────────────────────────────────────────────

    /// @dev A proxy that EEZ never created returns nothing; the missing receipt fails the
    ///      transfer, so nothing is locked.
    function test_send_aMissingProxyFailsTheTransfer() public {
        l1Registry.setProxy(address(r.l2Transceiver), L2_ROLLUP_ID, address(0));
        _fundOnL1(r, alice, 1000e6);

        vm.prank(alice);
        vm.expectRevert(DeliveryReceipt.MissingDeliveryReceipt.selector);
        r.l1Manager.transfer(1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        assertEq(r.l1Token.balanceOf(alice), 1000e6);
    }

    function test_send_rejectsDeliveryPayment() public {
        vm.deal(address(r.l1Manager), 1);
        vm.prank(address(r.l1Manager));
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.DeliveryPaymentNotSupported.selector, 1));
        r.l1Transceiver.sendMessage{value: 1}(
            L2_NTT_CHAIN_ID, _noInstruction(), "", toWormholeFormat(address(r.l2Manager)), bytes32(uint256(1))
        );
    }

    function test_send_rejectsOtherChains() public {
        vm.prank(address(r.l1Manager));
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.UnexpectedRecipientChain.selector, 77));
        r.l1Transceiver.sendMessage(77, _noInstruction(), "", toWormholeFormat(address(r.l2Manager)), bytes32(0));
    }

    function test_send_requiresThePeer() public {
        EEZTransceiver fresh =
            _deployTransceiver(address(r.l1Manager), address(l1Registry), L2_NTT_CHAIN_ID, L2_ROLLUP_ID);
        vm.prank(address(r.l1Manager));
        vm.expectRevert(IEEZTransceiver.PeerNotSet.selector);
        fresh.sendMessage(L2_NTT_CHAIN_ID, _noInstruction(), "", toWormholeFormat(address(r.l2Manager)), bytes32(0));
    }

    function test_send_onlyFromTheManager() public {
        vm.expectRevert(abi.encodeWithSelector(ITransceiver.CallerNotNttManager.selector, address(this)));
        r.l1Transceiver.sendMessage(L2_NTT_CHAIN_ID, _noInstruction(), "", bytes32(0), bytes32(0));
    }

    // ── Receiving: who may call ─────────────────────────────────────────────────────────────────

    function test_receive_acceptsOnlyThePeerTransceiversProxyFromThePeerRollup() public {
        (bytes memory encoded,) = _depositMessage(alice, bob, 1);

        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.NotFromPeerTransceiver.selector, stranger));
        r.l2Transceiver.receiveMessage(encoded);

        address otherSource = makeAddr("proxy of another L1 contract");
        l2Registry.authorize(otherSource, makeAddr("another L1 contract"), 0);
        vm.prank(otherSource);
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.NotFromPeerTransceiver.selector, otherSource));
        r.l2Transceiver.receiveMessage(encoded);

        address otherRollup = makeAddr("proxy of the L1 transceiver's address on rollup 5");
        l2Registry.authorize(otherRollup, address(r.l1Transceiver), 5);
        vm.prank(otherRollup);
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.NotFromPeerTransceiver.selector, otherRollup));
        r.l2Transceiver.receiveMessage(encoded);
    }

    function test_receive_requiresThePeer() public {
        EEZTransceiver fresh = _deployTransceiver(address(r.l2Manager), address(l2Registry), ETHEREUM_NTT_CHAIN_ID, 0);
        vm.prank(address(toL2));
        vm.expectRevert(IEEZTransceiver.PeerNotSet.selector);
        fresh.receiveMessage("");
    }

    // ── Receiving: what is accepted ─────────────────────────────────────────────────────────────

    function test_receive_rejectsAnotherPrefix() public {
        (bytes memory encoded,) = _depositMessage(alice, bob, 1);
        encoded[0] = 0x00;
        vm.prank(address(toL2));
        vm.expectRevert(abi.encodeWithSelector(TransceiverStructs.IncorrectPrefix.selector, bytes4(0x0045455A)));
        r.l2Transceiver.receiveMessage(encoded);
    }

    function test_receive_rejectsAMessageForAnotherManager() public {
        bytes memory encoded = _rewrapped(address(r.l1Manager), makeAddr("another manager"));
        vm.prank(address(toL2));
        vm.expectRevert(
            abi.encodeWithSelector(
                ITransceiver.UnexpectedRecipientNttManagerAddress.selector,
                toWormholeFormat(address(r.l2Manager)),
                toWormholeFormat(makeAddr("another manager"))
            )
        );
        r.l2Transceiver.receiveMessage(encoded);
    }

    /// @dev The transceiver authenticates the transport; the manager authenticates the source
    ///      manager against its peer for that chain.
    function test_receive_rejectsAnotherSourceManager() public {
        address impostor = makeAddr("impostor manager");
        bytes memory encoded = _rewrapped(impostor, address(r.l2Manager));
        vm.prank(address(toL2));
        vm.expectRevert(
            abi.encodeWithSelector(INttManager.InvalidPeer.selector, ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(impostor))
        );
        r.l2Transceiver.receiveMessage(encoded);
    }

    function test_receive_aDuplicateDeliveryReverts() public {
        (bytes memory encoded, bytes32 digest) = _depositMessage(alice, bob, 1000e6);
        _deposit(r, alice, bob, 1000e6);

        vm.prank(address(toL2));
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.TransferNotCompleted.selector, digest));
        r.l2Transceiver.receiveMessage(encoded);
        assertEq(r.l2Token.totalSupply(), 1000e6);
    }

    // ── Receiving: only an executed transfer is delivered ───────────────────────────────────────

    /// @dev With a second transceiver and threshold 2, the manager records the attestation and
    ///      returns without minting. The transceiver refuses to report that as delivered, so the
    ///      L1 transfer reverts and nothing is locked.
    function test_receive_refusesAnAttestationBelowThreshold() public {
        EEZTransceiver second = _deployTransceiver(address(r.l2Manager), address(l2Registry), ETHEREUM_NTT_CHAIN_ID, 0);
        r.l2Manager.setTransceiver(address(second));
        r.l2Manager.setThreshold(2);
        (, bytes32 digest) = _depositMessage(alice, bob, 1000e6);
        _fundOnL1(r, alice, 1000e6);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.TransferNotCompleted.selector, digest));
        r.l1Manager.transfer(1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        assertEq(r.l1Token.balanceOf(alice), 1000e6);
        assertEq(r.l2Token.totalSupply(), 0);
    }

    /// @dev Replace the L2 transceiver with a new one at the next manager index whose peer is
    ///      `l1Peer`, and connect the two through a new mock proxy pair.
    function _replaceL2Transceiver(EEZTransceiver l1Peer) internal returns (EEZTransceiver t) {
        t = NttDeployment.transceiver(r.l2Manager, address(l2Registry), ETHEREUM_NTT_CHAIN_ID, 0);
        r.l2Manager.removeTransceiver(address(r.l2Transceiver));
        t.setPeerTransceiver(address(l1Peer));
        l1Peer.setPeerTransceiver(address(t));
        MockEezProxy proxy = new MockEezProxy(address(l1Peer), address(t));
        l1Registry.setProxy(address(t), L2_ROLLUP_ID, address(proxy));
        l2Registry.authorize(address(proxy), address(l1Peer), 0);
    }

    /// @dev After governance replaces the L1 manager (its sequence restarts) and the L2
    ///      transceiver (new index), repeating an earlier deposit produces the same digest. The L2
    ///      manager already executed it and returns without minting; the transceiver refuses to
    ///      report that as delivered, so the deposit reverts and alice keeps her tokens.
    function test_receive_refusesADigestExecutedBeforeTheCall() public {
        (, bytes32 digest) = _depositMessage(alice, bob, 1000e6);
        _deposit(r, alice, bob, 1000e6);

        NttManager newL1Manager = _deployManager(address(r.l1Token), IManagerBase.Mode.LOCKING, ETHEREUM_NTT_CHAIN_ID);
        EEZTransceiver newL1Transceiver =
            NttDeployment.transceiver(newL1Manager, address(l1Registry), L2_NTT_CHAIN_ID, L2_ROLLUP_ID);
        _replaceL2Transceiver(newL1Transceiver);
        newL1Manager.setPeer(L2_NTT_CHAIN_ID, toWormholeFormat(address(r.l2Manager)), 6, 0);
        r.l2Manager.setPeer(ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(address(newL1Manager)), 6, 0);
        (, bytes32 repeated) = _expectedMessage(newL1Manager, r.l2Manager, alice, bob, 1000e6);
        assertEq(repeated, digest, "same digest from the new manager");

        r.l1Token.mint(alice, 1000e6);
        vm.startPrank(alice);
        r.l1Token.approve(address(newL1Manager), 1000e6);
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.TransferNotCompleted.selector, digest));
        newL1Manager.transfer(1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        vm.stopPrank();

        assertEq(r.l1Token.balanceOf(alice), 1000e6, "alice keeps her tokens");
        assertEq(r.l1Token.balanceOf(address(newL1Manager)), 0);
        assertEq(r.l2Token.totalSupply(), 1000e6, "no second mint");
    }

    /// @dev A redelivery of a delivered message through a replaced L2 transceiver passes NTT's
    ///      per-transceiver replay protection, and the manager returns early. The executed check
    ///      fails it, so it is not reported as redelivered.
    function test_redeliver_refusesAMessageExecutedBeforeATransceiverReplacement() public {
        (bytes memory encoded, bytes32 digest) = _depositMessage(alice, bob, 1000e6);
        _deposit(r, alice, bob, 1000e6);
        _replaceL2Transceiver(r.l1Transceiver);

        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.TransferNotCompleted.selector, digest));
        r.l1Transceiver.redeliver(encoded);
        assertEq(r.l2Token.totalSupply(), 1000e6);
    }

    /// @dev A standard rate-limited manager would queue an inbound transfer over its limit and
    ///      mark it executed, which the executed check cannot tell from a payout. The transceiver
    ///      refuses such a manager.
    function test_constructor_refusesAManagerThatCanQueue() public {
        address limited =
            address(_deployRateLimitedManager(address(r.l2Token), IManagerBase.Mode.BURNING, L2_NTT_CHAIN_ID));
        vm.expectRevert(IEEZTransceiver.ManagerCanQueue.selector);
        new EEZTransceiver(limited, address(l2Registry), ETHEREUM_NTT_CHAIN_ID, 0);
    }

    /// @dev A fee-charging token (USDT with its fee on) releases the amount minus the fee. The
    ///      manager executed the transfer, so the withdrawal completes.
    function test_withdraw_completesWhenTheTokenChargesAFee() public {
        _deposit(r, alice, alice, 1000e6);
        r.l1Token.setTransferFee(19); // basis points, as USDT allows
        vm.startPrank(alice);
        r.l2Token.approve(address(r.l2Manager), 1000e6);
        r.l2Manager.transfer(1000e6, ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(bob));
        vm.stopPrank();

        assertEq(r.l2Token.totalSupply(), 0, "burned on L2");
        assertEq(r.l1Token.balanceOf(address(r.l1Manager)), 0, "the reserve released the full amount");
        assertEq(r.l1Token.balanceOf(bob), 1000e6 - 1000e6 * 19 / 10_000, "the recipient got it minus the fee");
    }

    // ── Redelivery ──────────────────────────────────────────────────────────────────────────────

    function test_send_recordsAndAnnouncesTheMessage() public {
        (bytes memory encoded,) = _depositMessage(alice, bob, 1000e6);
        assertFalse(r.l1Transceiver.isMessageSent(keccak256(encoded)));

        _fundOnL1(r, alice, 1000e6);
        vm.expectEmit(address(r.l1Transceiver));
        emit IEEZTransceiver.MessageSent(keccak256(encoded), encoded);
        vm.prank(alice);
        r.l1Manager.transfer(1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));

        assertTrue(r.l1Transceiver.isMessageSent(keccak256(encoded)));
        assertFalse(r.l2Transceiver.isMessageSent(keccak256(encoded)), "only the sender records it");
    }

    /// @dev The deposit gets its receipt without reaching L2, as with a leftover lookup-only EEZ
    ///      entry: tokens lock and nothing mints. Anyone can then resend the recorded message.
    function test_redeliver_recoversADepositThatNeverReachedL2() public {
        (bytes memory encoded, bytes32 digest) = _depositMessage(alice, bob, 1000e6);
        toL2.consumeNextAsLookupOnly();
        _deposit(r, alice, bob, 1000e6);
        assertEq(r.l1Token.balanceOf(address(r.l1Manager)), 1000e6, "locked on L1");
        assertEq(r.l2Token.totalSupply(), 0, "nothing minted");

        address keeper = makeAddr("keeper");
        vm.expectCall(address(toL2), _receiveCall(_redelivered(encoded, keeper)));
        vm.expectEmit(address(r.l1Transceiver));
        emit IEEZTransceiver.MessageRedelivered(keccak256(encoded), keeper);
        vm.prank(keeper);
        r.l1Transceiver.redeliver(encoded);

        assertEq(r.l2Token.balanceOf(bob), 1000e6, "minted on L2");
        assertEq(r.l2Token.totalSupply(), r.l1Token.balanceOf(address(r.l1Manager)), "supply == reserve");
        assertTrue(r.l2Manager.isMessageExecuted(digest));
    }

    function test_redeliver_recoversAWithdrawalThatNeverReachedL1() public {
        _deposit(r, alice, alice, 1000e6);
        (bytes memory encoded, bytes32 digest) = _expectedMessage(r.l2Manager, r.l1Manager, alice, bob, 300e6);
        toL1.consumeNextAsLookupOnly();
        vm.startPrank(alice);
        r.l2Token.approve(address(r.l2Manager), 300e6);
        r.l2Manager.transfer(300e6, ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(bob));
        vm.stopPrank();
        assertEq(r.l2Token.totalSupply(), 700e6, "burned on L2");
        assertEq(r.l1Token.balanceOf(bob), 0, "nothing released");

        r.l2Transceiver.redeliver(encoded);

        assertEq(r.l1Token.balanceOf(bob), 300e6, "released on L1");
        assertEq(r.l1Token.balanceOf(address(r.l1Manager)), 700e6, "supply == reserve");
        assertTrue(r.l1Manager.isMessageExecuted(digest));
    }

    /// @dev The far transceiver's executed check fails a redelivery of a delivered message, and
    ///      the missing receipt fails the redelivery, so nothing pays out twice.
    function test_redeliver_cannotPayOutTwice() public {
        (bytes memory encoded, bytes32 digest) = _depositMessage(alice, bob, 1000e6);
        _deposit(r, alice, bob, 1000e6);

        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.TransferNotCompleted.selector, digest));
        r.l1Transceiver.redeliver(encoded);
        assertEq(r.l2Token.totalSupply(), 1000e6);
    }

    function test_redeliver_refusesMessagesItDidNotSend() public {
        (bytes memory encoded,) = _depositMessage(alice, bob, 1000e6);
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.UnknownMessage.selector, keccak256(encoded)));
        r.l1Transceiver.redeliver(encoded);

        _deposit(r, alice, bob, 1000e6);
        vm.expectRevert(abi.encodeWithSelector(IEEZTransceiver.UnknownMessage.selector, keccak256(encoded)));
        r.l2Transceiver.redeliver(encoded);
    }

    /// @dev A paused local manager stops redelivery here; a paused far manager refuses it there.
    function test_redeliver_stopsWhileEitherManagerIsPaused() public {
        (bytes memory encoded,) = _depositMessage(alice, bob, 1000e6);
        toL2.consumeNextAsLookupOnly();
        _deposit(r, alice, bob, 1000e6);

        r.l1Manager.pause();
        vm.expectRevert(IEEZTransceiver.ManagerPaused.selector);
        r.l1Transceiver.redeliver(encoded);
        r.l1Manager.unpause();

        r.l2Manager.pause();
        vm.expectRevert(PausableUpgradeable.RequireContractIsNotPaused.selector);
        r.l1Transceiver.redeliver(encoded);
        r.l2Manager.unpause();

        r.l1Transceiver.redeliver(encoded);
        assertEq(r.l2Token.balanceOf(bob), 1000e6);
    }

    // ── Pause, administration, construction ─────────────────────────────────────────────────────

    function test_pausedManagerStopsTheRouteBothWays() public {
        _fundOnL1(r, alice, 1000e6);

        r.l1Manager.pause();
        vm.prank(alice);
        vm.expectRevert(PausableUpgradeable.RequireContractIsNotPaused.selector);
        r.l1Manager.transfer(1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        r.l1Manager.unpause();

        r.l2Manager.pause();
        vm.prank(alice);
        vm.expectRevert(PausableUpgradeable.RequireContractIsNotPaused.selector);
        r.l1Manager.transfer(1000e6, L2_NTT_CHAIN_ID, toWormholeFormat(bob));
        assertEq(r.l1Token.balanceOf(alice), 1000e6);
    }

    function test_setPeer_onlyTheOwnerAndNeverZero() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, alice));
        r.l1Transceiver.setPeerTransceiver(alice);

        vm.expectRevert(IEEZTransceiver.ZeroAddress.selector);
        r.l1Transceiver.setPeerTransceiver(address(0));

        vm.expectEmit(address(r.l1Transceiver));
        emit IEEZTransceiver.PeerTransceiverUpdated(address(r.l2Transceiver), bob);
        r.l1Transceiver.setPeerTransceiver(bob);
        assertEq(r.l1Transceiver.peerTransceiver(), bob);
    }

    function test_constructor_rejectsBadConfiguration() public {
        vm.expectRevert(IEEZTransceiver.ZeroAddress.selector);
        new EEZTransceiver(address(r.l1Manager), address(0), L2_NTT_CHAIN_ID, L2_ROLLUP_ID);
        vm.expectRevert(IEEZTransceiver.InvalidPeerChainId.selector);
        new EEZTransceiver(address(r.l1Manager), address(l1Registry), 0, L2_ROLLUP_ID);
        vm.expectRevert(IEEZTransceiver.InvalidPeerChainId.selector);
        new EEZTransceiver(address(r.l1Manager), address(l1Registry), ETHEREUM_NTT_CHAIN_ID, L2_ROLLUP_ID);
    }

    function test_reportsItsTypeAndAFreeDelivery() public view {
        assertEq(r.l1Transceiver.getTransceiverType(), "eez");
        assertEq(r.l1Transceiver.quoteDeliveryPrice(L2_NTT_CHAIN_ID, _noInstruction()), 0);
        assertEq(r.l1Transceiver.TRANSCEIVER_PAYLOAD_PREFIX(), EEZ_PREFIX);
    }

    /// @dev NTT's upgrade path re-checks immutables, so an implementation pointing at another
    ///      registry, peer chain or rollup cannot be swapped in by accident.
    function test_upgrade_keepsThePeerAndRefusesChangedImmutables() public {
        address same =
            address(new EEZTransceiver(address(r.l1Manager), address(l1Registry), L2_NTT_CHAIN_ID, L2_ROLLUP_ID));
        r.l1Transceiver.upgrade(same);
        assertEq(r.l1Transceiver.peerTransceiver(), address(r.l2Transceiver));
        _deposit(r, alice, bob, 1e6);
        assertEq(r.l2Token.balanceOf(bob), 1e6);

        address otherRollup = address(new EEZTransceiver(address(r.l1Manager), address(l1Registry), L2_NTT_CHAIN_ID, 9));
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x01));
        r.l1Transceiver.upgrade(otherRollup);
    }

    function test_transceiverCannotBeInitializedDirectlyOrTwice() public {
        EEZTransceiver impl =
            new EEZTransceiver(address(r.l1Manager), address(l1Registry), L2_NTT_CHAIN_ID, L2_ROLLUP_ID);
        vm.expectRevert();
        impl.initialize();

        EEZTransceiver proxied = EEZTransceiver(address(new ERC1967Proxy(address(impl), "")));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ITransceiver.UnexpectedDeployer.selector, address(this), alice));
        proxied.initialize();
    }

    // ── Helpers ─────────────────────────────────────────────────────────────────────────────────

    function _noInstruction() internal pure returns (TransceiverStructs.TransceiverInstruction memory) {
        return TransceiverStructs.TransceiverInstruction({index: 0, payload: ""});
    }

    /// @dev A valid deposit payload re-wrapped with other source and recipient managers.
    function _rewrapped(address sourceManager, address recipientManager) internal view returns (bytes memory) {
        (bytes memory encoded,) = _depositMessage(alice, bob, 1);
        TransceiverStructs.TransceiverMessage memory m = TransceiverStructs.parseTransceiverMessage(EEZ_PREFIX, encoded);
        m.sourceNttManagerAddress = toWormholeFormat(sourceManager);
        m.recipientNttManagerAddress = toWormholeFormat(recipientManager);
        return TransceiverStructs.encodeTransceiverMessage(EEZ_PREFIX, m);
    }
}
