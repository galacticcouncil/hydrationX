// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {INttManager} from "native-token-transfers/interfaces/INttManager.sol";
import {PausableUpgradeable} from "native-token-transfers/libraries/PausableUpgradeable.sol";
import {TransceiverStructs} from "native-token-transfers/libraries/TransceiverStructs.sol";
import {toWormholeFormat} from "wormhole-solidity-sdk/Utils.sol";

import {DeliveryReceipt} from "../eez/DeliveryReceipt.sol";
import {IEEZTransceiver} from "./IEEZTransceiver.sol";
import {EEZTransceiverState} from "./EEZTransceiverState.sol";

/// @title EEZTransceiver
/// @notice An NTT transceiver whose transport is an EEZ cross-chain proxy call. It moves one NTT
///         manager's messages to and from its counterpart transceiver on the other side of the
///         EEZ route (Ethereum <-> our L2), with no Wormhole guardians involved.
///
/// @dev One instance per NTT manager, deployed behind an ERC1967 proxy like every NTT transceiver;
///      its owner is the manager's owner. The same contract serves both sides; only the
///      constructor arguments differ. `docs/hydration/bridge/spec.md` is the normative spec.
///
///      Sending: the manager calls `sendMessage`; this contract records the message, then calls
///      `receiveMessage` on the peer transceiver through the peer's EEZ proxy and requires the
///      delivery receipt back (`DeliveryReceipt.callAndCheck`). EEZ settles the call on the far
///      side in the same matched execution, so the send succeeds only if the far side really
///      mints or releases.
///
///      Receiving: only the EEZ proxy that represents the configured peer transceiver on the peer
///      rollup may call `receiveMessage`. It requires that the manager executed the message during
///      the call: not executed before, executed after. A receipt for a message the manager accepted
///      without paying out would let EEZ settle a transfer that never happened on this side, so
///      that outcome reverts the whole cross-chain call. NTT accepts without paying in three cases:
///      - below its attestation threshold, where the message is not executed, which the check
///        after the call catches;
///      - for a digest it already executed, which a new transceiver or a replaced source manager
///        can present again; the manager returns early, and the check before the call catches it;
///      - by queueing an inbound transfer over its rate limit, where NTT marks the message
///        executed before it queues it. The constructor therefore refuses a manager with rate
///        limiting (`ManagerCanQueue`), and NTT's upgrade check keeps `rateLimitDuration` fixed.
///      Once executed, NTT has paid out: a failed release or mint reverts. With a fee-charging
///      token such as USDT, the recipient receives the amount minus the token's fee.
///
///      Redelivery: EEZ can complete a send against a leftover lookup-only entry without running
///      the far side, leaving tokens locked or burned with nothing paid out. Anyone can resend a
///      recorded message with `redeliver`; the far transceiver's executed check rejects a message
///      its manager already executed, so redelivery never pays out twice. A redelivery carries its caller's
///      address as the transceiver payload, so another account cannot pre-empt it with a leftover
///      entry; a first send carries an empty payload. `receiveMessage` ignores the payload.
///
///      Pausing is the manager's: NTT transceivers expose no pause, and a paused manager rejects
///      both `transfer` and `attestationReceived`, so it stops this route in both directions.
///      `redeliver` checks the local manager's pause itself, because it does not call that manager.
///
///      Not a gate yet: the L2 instance's `_sendMessage` is where the circuit breaker's
///      reserve-egress check belongs (see the spec's open items). Redelivery needs no gate: it
///      only resends a message that already passed `_sendMessage`.
contract EEZTransceiver is EEZTransceiverState {
    /// @param nttManager The NTT manager (its proxy) this transceiver serves.
    /// @param registry `EEZ` on Ethereum or `EEZL2` on the L2.
    /// @param peerNttChainId The peer manager's NTT chain ID.
    /// @param peerRollupId The peer side's EEZ rollup ID.
    constructor(
        address nttManager,
        address registry,
        uint16 peerNttChainId,
        uint64 peerRollupId
    )
        EEZTransceiverState(nttManager, registry, peerNttChainId, peerRollupId)
    {}

    // ── Receiving ───────────────────────────────────────────────────────────────────────────────

    /// @inheritdoc IEEZTransceiver
    function receiveMessage(bytes calldata encodedMessage) external returns (bytes32) {
        address peer = peerTransceiver();
        if (peer == address(0)) revert PeerNotSet();
        (bool isProxy, address source, uint64 rollupId) = REGISTRY.authorizedProxies(msg.sender);
        if (!isProxy || source != peer || rollupId != PEER_ROLLUP_ID) revert NotFromPeerTransceiver(msg.sender);

        TransceiverStructs.TransceiverMessage memory message =
            TransceiverStructs.parseTransceiverMessage(TRANSCEIVER_PAYLOAD_PREFIX, encodedMessage);
        TransceiverStructs.NttManagerMessage memory managerMessage =
            TransceiverStructs.parseNttManagerMessage(message.nttManagerPayload);

        bytes32 digest = TransceiverStructs._nttManagerMessageDigest(PEER_NTT_CHAIN_ID, message.nttManagerPayload);
        if (INttManager(nttManager).isMessageExecuted(digest)) revert TransferNotCompleted(digest);

        _deliverToNttManager(
            PEER_NTT_CHAIN_ID, message.sourceNttManagerAddress, message.recipientNttManagerAddress, managerMessage
        );

        if (!INttManager(nttManager).isMessageExecuted(digest)) revert TransferNotCompleted(digest);
        return DeliveryReceipt.DELIVERED;
    }

    // ── Sending ─────────────────────────────────────────────────────────────────────────────────

    /// @inheritdoc IEEZTransceiver
    function redeliver(bytes calldata encodedMessage) external {
        bytes32 messageHash = keccak256(encodedMessage);
        if (!isMessageSent(messageHash)) revert UnknownMessage(messageHash);
        if (PausableUpgradeable(nttManager).isPaused()) revert ManagerPaused();

        TransceiverStructs.TransceiverMessage memory message =
            TransceiverStructs.parseTransceiverMessage(TRANSCEIVER_PAYLOAD_PREFIX, encodedMessage);
        message.transceiverPayload = abi.encodePacked(msg.sender);
        _deliverToPeer(TransceiverStructs.encodeTransceiverMessage(TRANSCEIVER_PAYLOAD_PREFIX, message));
        emit MessageRedelivered(messageHash, msg.sender);
    }

    function _quoteDeliveryPrice(
        uint16,
        TransceiverStructs.TransceiverInstruction memory
    )
        internal
        pure
        override
        returns (uint256)
    {
        return 0;
    }

    function _sendMessage(
        uint16 recipientChain,
        uint256 deliveryPayment,
        address caller,
        bytes32 recipientNttManagerAddress,
        bytes32,
        TransceiverStructs.TransceiverInstruction memory,
        bytes memory nttManagerMessage
    )
        internal
        override
    {
        if (deliveryPayment != 0) revert DeliveryPaymentNotSupported(deliveryPayment);
        if (recipientChain != PEER_NTT_CHAIN_ID) revert UnexpectedRecipientChain(recipientChain);

        bytes memory encoded = TransceiverStructs.encodeTransceiverMessage(
            TRANSCEIVER_PAYLOAD_PREFIX,
            TransceiverStructs.TransceiverMessage({
                sourceNttManagerAddress: toWormholeFormat(caller),
                recipientNttManagerAddress: recipientNttManagerAddress,
                nttManagerPayload: nttManagerMessage,
                transceiverPayload: ""
            })
        );
        bytes32 messageHash = keccak256(encoded);
        _recordSentMessage(messageHash);
        emit MessageSent(messageHash, encoded);
        _deliverToPeer(encoded);
    }

    /// @dev Never wraps the proxy call in try/catch: a caught far-side failure would
    ///      let EEZ settle this side without the far side (see `DeliveryReceipt`).
    function _deliverToPeer(bytes memory encodedMessage) private {
        address peer = peerTransceiver();
        if (peer == address(0)) revert PeerNotSet();
        address proxy = REGISTRY.getOrCreateCrossChainProxy(peer, PEER_ROLLUP_ID);
        DeliveryReceipt.callAndCheck(proxy, abi.encodeCall(IEEZTransceiver.receiveMessage, (encodedMessage)));
    }
}
