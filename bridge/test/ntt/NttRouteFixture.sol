// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "openzeppelin-contracts/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {IManagerBase} from "native-token-transfers/interfaces/IManagerBase.sol";
import {NttManager} from "native-token-transfers/NttManager/NttManager.sol";
import {TransceiverStructs} from "native-token-transfers/libraries/TransceiverStructs.sol";
import {TrimmedAmountLib} from "native-token-transfers/libraries/TrimmedAmount.sol";
import {toWormholeFormat} from "wormhole-solidity-sdk/Utils.sol";

import {NttDeployment} from "../../script/ntt/NttDeployment.sol";
import {EEZTransceiver} from "../../src/ntt/EEZTransceiver.sol";
import {IEEZTransceiver} from "../../src/ntt/IEEZTransceiver.sol";
import {BridgedToken} from "../../src/ntt/BridgedToken.sol";
import {TestToken} from "./mocks/TestToken.sol";

/// @notice Deploys one NTT asset route the way production does: the original token in a LOCKING
///         manager on Ethereum, its representation in a BURNING manager on the L2, each manager
///         behind an ERC1967 proxy with one `EEZTransceiver` (also proxied) and threshold 1.
/// @dev The registries decide the transport: mocks in unit tests, the real `EEZ` / `EEZL2` in the
///      integration tests. The test contract deploys and initializes everything, so it owns both
///      managers and, through them, both transceivers.
abstract contract NttRouteFixture is Test {
    uint16 internal constant ETHEREUM_NTT_CHAIN_ID = NttDeployment.ETHEREUM_NTT_CHAIN_ID;
    /// @dev A test value; the deployed value is fixed in the spec's chain-ID table.
    uint16 internal constant L2_NTT_CHAIN_ID = 4242;
    /// @dev The wire prefix, written out here rather than read from the contract so a change to
    ///      the format fails the tests.
    bytes4 internal constant EEZ_PREFIX = 0x9945455A;

    struct Route {
        TestToken l1Token;
        BridgedToken l2Token;
        NttManager l1Manager;
        NttManager l2Manager;
        EEZTransceiver l1Transceiver;
        EEZTransceiver l2Transceiver;
    }

    /// @notice A manager as deployment creates it (see `NttDeployment.manager`).
    function _deployManager(address token, IManagerBase.Mode mode, uint16 chainId) internal returns (NttManager) {
        return NttDeployment.manager(token, mode, chainId);
    }

    /// @notice A standard NTT manager with rate limiting enabled, for tests that need its queue.
    function _deployRateLimitedManager(
        address token,
        IManagerBase.Mode mode,
        uint16 chainId
    )
        internal
        returns (NttManager m)
    {
        address impl = address(new NttManager(token, mode, chainId, 1 days, false));
        m = NttManager(address(new ERC1967Proxy(impl, "")));
        m.initialize();
    }

    /// @notice An `EEZTransceiver` behind an ERC1967 proxy, initialized, but neither registered
    ///         with its manager nor given a peer; `NttDeployment.transceiver` does the former.
    function _deployTransceiver(
        address manager,
        address registry,
        uint16 peerNttChainId,
        uint64 peerRollupId
    )
        internal
        returns (EEZTransceiver t)
    {
        address impl = address(new EEZTransceiver(manager, registry, peerNttChainId, peerRollupId));
        t = EEZTransceiver(address(new ERC1967Proxy(impl, "")));
        t.initialize();
    }

    /// @notice Deploy and wire a complete route as the deploy scripts do: tokens, managers,
    ///         transceivers (threshold 1), peers on both layers and the L2 token's minter.
    function _deployRoute(
        address l1Registry,
        address l2Registry,
        uint64 l2RollupId,
        uint8 decimals
    )
        internal
        returns (Route memory r)
    {
        r.l1Token = new TestToken("USDT", decimals);
        r.l2Token = new BridgedToken("Hydration USDT", "hUSDT", decimals, address(this));
        r.l1Manager = _deployManager(address(r.l1Token), IManagerBase.Mode.LOCKING, ETHEREUM_NTT_CHAIN_ID);
        r.l2Manager = _deployManager(address(r.l2Token), IManagerBase.Mode.BURNING, L2_NTT_CHAIN_ID);
        r.l1Transceiver = NttDeployment.transceiver(r.l1Manager, l1Registry, L2_NTT_CHAIN_ID, l2RollupId);
        r.l2Transceiver = NttDeployment.transceiver(r.l2Manager, l2Registry, ETHEREUM_NTT_CHAIN_ID, 0);
        _connectPeers(r, decimals);
    }

    /// @notice Name each side's peers: managers, transceivers, and the L2 token's minter.
    function _connectPeers(Route memory r, uint8 decimals) internal {
        r.l1Manager.setPeer(L2_NTT_CHAIN_ID, toWormholeFormat(address(r.l2Manager)), decimals, 0);
        r.l2Manager.setPeer(ETHEREUM_NTT_CHAIN_ID, toWormholeFormat(address(r.l1Manager)), decimals, 0);
        r.l1Transceiver.setPeerTransceiver(address(r.l2Transceiver));
        r.l2Transceiver.setPeerTransceiver(address(r.l1Transceiver));
        r.l2Token.setMinter(address(r.l2Manager));
    }

    /// @notice The TransceiverMessage `from`'s transceiver sends for its next transfer, and the
    ///         digest `to` records it under.
    /// @dev Chain IDs come from the managers themselves, so a mismatch with the transceivers'
    ///      configuration shows up as a failed delivery, not as a wrong expectation.
    /// @param from The sending manager; its next sequence, token and decimals are read from it.
    /// @param to The receiving manager.
    /// @param sender Who calls `transfer` on `from`.
    function _expectedMessage(
        NttManager from,
        NttManager to,
        address sender,
        address recipient,
        uint256 amount
    )
        internal
        view
        returns (bytes memory encoded, bytes32 digest)
    {
        bytes memory managerMessage = _managerMessage(from, to.chainId(), sender, recipient, amount);
        encoded = TransceiverStructs.encodeTransceiverMessage(
            EEZ_PREFIX,
            TransceiverStructs.TransceiverMessage({
                sourceNttManagerAddress: toWormholeFormat(address(from)),
                recipientNttManagerAddress: toWormholeFormat(address(to)),
                nttManagerPayload: managerMessage,
                transceiverPayload: ""
            })
        );
        digest = TransceiverStructs._nttManagerMessageDigest(from.chainId(), managerMessage);
    }

    function _managerMessage(
        NttManager from,
        uint16 toChain,
        address sender,
        address recipient,
        uint256 amount
    )
        internal
        view
        returns (bytes memory)
    {
        uint8 decimals = from.tokenDecimals();
        bytes memory transfer = TransceiverStructs.encodeNativeTokenTransfer(
            TransceiverStructs.NativeTokenTransfer({
                amount: TrimmedAmountLib.trim(amount, decimals, decimals),
                sourceToken: toWormholeFormat(from.token()),
                to: toWormholeFormat(recipient),
                toChain: toChain,
                additionalPayload: ""
            })
        );
        return TransceiverStructs.encodeNttManagerMessage(
            TransceiverStructs.NttManagerMessage({
                id: bytes32(uint256(from.nextMessageSequence())), sender: toWormholeFormat(sender), payload: transfer
            })
        );
    }

    /// @notice The call a transceiver makes on its peer for `encoded`.
    function _receiveCall(bytes memory encoded) internal pure returns (bytes memory) {
        return abi.encodeCall(IEEZTransceiver.receiveMessage, (encoded));
    }

    /// @notice `encoded` (a first send, so its transceiver payload is empty) as `redeliver` resends
    ///         it for `caller`.
    /// @dev Written against the wire layout rather than NTT's encoder: the trailing `uint16` payload
    ///      length goes from 0 to 20 and the caller's address follows it.
    function _redelivered(bytes memory encoded, address caller) internal pure returns (bytes memory out) {
        require(encoded[encoded.length - 2] == 0 && encoded[encoded.length - 1] == 0, "payload not empty");
        out = new bytes(encoded.length - 2);
        for (uint256 i; i < out.length; ++i) {
            out[i] = encoded[i];
        }
        out = bytes.concat(out, bytes2(uint16(20)), bytes20(caller));
    }

    /// @notice Give `who` `amount` of the original token, approved to the L1 manager.
    function _fundOnL1(Route memory r, address who, uint256 amount) internal {
        r.l1Token.mint(who, amount);
        vm.prank(who);
        r.l1Token.approve(address(r.l1Manager), amount);
    }
}
