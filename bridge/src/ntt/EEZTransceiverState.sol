// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {INttManager} from "native-token-transfers/interfaces/INttManager.sol";
import {RateLimiter} from "native-token-transfers/libraries/RateLimiter.sol";
import {Transceiver} from "native-token-transfers/Transceiver/Transceiver.sol";

import {IProxyRegistry} from "../eez/IProxyRegistry.sol";
import {IEEZTransceiver} from "./IEEZTransceiver.sol";

/// @title EEZTransceiverState
/// @notice Route configuration and sent-message records of `EEZTransceiver`, following NTT's split
///         of `WormholeTransceiverState` from `WormholeTransceiver`.
/// @dev Upgrades keep the constructor arguments (`_checkImmutables`). Mutable state lives in
///      namespaced slots so the proxy layout does not depend on inheritance order.
abstract contract EEZTransceiverState is IEEZTransceiver, Transceiver {
    /// @inheritdoc IEEZTransceiver
    bytes4 public constant TRANSCEIVER_PAYLOAD_PREFIX = 0x9945455A;

    /// @inheritdoc IEEZTransceiver
    IProxyRegistry public immutable REGISTRY;
    /// @inheritdoc IEEZTransceiver
    uint16 public immutable PEER_NTT_CHAIN_ID;
    /// @inheritdoc IEEZTransceiver
    uint64 public immutable PEER_ROLLUP_ID;

    bytes32 private constant PEER_TRANSCEIVER_SLOT = bytes32(uint256(keccak256("eezTransceiver.peerTransceiver")) - 1);
    bytes32 private constant SENT_MESSAGES_SLOT = bytes32(uint256(keccak256("eezTransceiver.sentMessages")) - 1);

    struct PeerTransceiverStorage {
        address value;
    }

    struct SentMessagesStorage {
        mapping(bytes32 messageHash => bool) sent;
    }

    /// @param nttManager The NTT manager (its proxy) this transceiver serves.
    /// @param registry `EEZ` on Ethereum or `EEZL2` on the L2.
    /// @param peerNttChainId The peer manager's NTT chain ID; nonzero and different from this
    ///        manager's.
    /// @param peerRollupId The peer side's EEZ rollup ID; it must differ from this side's, which the
    ///        deployment checks (the registry does not expose its own rollup ID).
    /// @dev Reverts with `ManagerCanQueue` for a manager with rate limiting: it can queue an inbound
    ///      transfer, which `receiveMessage` would not detect (see `EEZTransceiver`).
    constructor(
        address nttManager,
        address registry,
        uint16 peerNttChainId,
        uint64 peerRollupId
    )
        Transceiver(nttManager)
    {
        if (registry == address(0)) revert ZeroAddress();
        if (peerNttChainId == 0 || peerNttChainId == INttManager(nttManager).chainId()) revert InvalidPeerChainId();
        if (RateLimiter(nttManager).rateLimitDuration() != 0) revert ManagerCanQueue();
        REGISTRY = IProxyRegistry(registry);
        PEER_NTT_CHAIN_ID = peerNttChainId;
        PEER_ROLLUP_ID = peerRollupId;
    }

    /// @inheritdoc IEEZTransceiver
    /// @dev Not an immutable: the two transceivers are deployed separately and each needs the
    ///      other's address. Changing it reroutes this manager's messages, including redeliveries,
    ///      which is the same authority the manager owner already has through `setPeer` and
    ///      `setTransceiver`.
    function setPeerTransceiver(address peer) external onlyOwner {
        if (peer == address(0)) revert ZeroAddress();
        PeerTransceiverStorage storage $ = _getPeerTransceiverStorage();
        emit PeerTransceiverUpdated($.value, peer);
        $.value = peer;
    }

    /// @inheritdoc IEEZTransceiver
    function peerTransceiver() public view returns (address) {
        return _getPeerTransceiverStorage().value;
    }

    /// @inheritdoc IEEZTransceiver
    function isMessageSent(bytes32 messageHash) public view returns (bool) {
        return _getSentMessagesStorage().sent[messageHash];
    }

    function getTransceiverType() external pure override returns (string memory) {
        return "eez";
    }

    /// @dev NTT sequence numbers make every encoded message of one manager distinct, so a hash is
    ///      recorded at most once.
    function _recordSentMessage(bytes32 messageHash) internal {
        _getSentMessagesStorage().sent[messageHash] = true;
    }

    function _checkImmutables() internal view override {
        super._checkImmutables();
        assert(address(this.REGISTRY()) == address(REGISTRY));
        assert(this.PEER_NTT_CHAIN_ID() == PEER_NTT_CHAIN_ID);
        assert(this.PEER_ROLLUP_ID() == PEER_ROLLUP_ID);
    }

    function _getPeerTransceiverStorage() private pure returns (PeerTransceiverStorage storage $) {
        uint256 slot = uint256(PEER_TRANSCEIVER_SLOT);
        assembly ("memory-safe") {
            $.slot := slot
        }
    }

    function _getSentMessagesStorage() private pure returns (SentMessagesStorage storage $) {
        uint256 slot = uint256(SENT_MESSAGES_SLOT);
        assembly ("memory-safe") {
            $.slot := slot
        }
    }
}
