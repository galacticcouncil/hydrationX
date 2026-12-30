// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IProxyRegistry} from "../eez/IProxyRegistry.sol";

/// @title IEEZTransceiver
/// @notice An NTT transceiver whose transport is an EEZ cross-chain proxy call: the route it
///         serves, the messages it sent, delivery from its peer and redelivery to it.
interface IEEZTransceiver {
    // ── Events ──────────────────────────────────────────────────────────────────────────────────

    /// @notice The owner set the peer transceiver.
    /// @param oldPeer The previous peer transceiver, address(0) on first configuration.
    /// @param newPeer The new peer transceiver.
    event PeerTransceiverUpdated(address oldPeer, address newPeer);

    /// @notice This transceiver sent a message to its peer. `encodedMessage` is the argument of the
    ///         peer's `receiveMessage` for the first delivery and the input to `redeliver`.
    event MessageSent(bytes32 indexed messageHash, bytes encodedMessage);

    /// @notice `caller` sent a previously sent message to the peer again and got the peer's receipt.
    ///         Only the peer manager's `isMessageExecuted` proves that the message was delivered.
    event MessageRedelivered(bytes32 indexed messageHash, address caller);

    // ── Errors ──────────────────────────────────────────────────────────────────────────────────

    /// @notice A required address argument was zero.
    error ZeroAddress();
    /// @notice The peer NTT chain ID was zero or equal to the local manager's chain ID.
    error InvalidPeerChainId();
    /// @notice The peer transceiver is not configured yet.
    error PeerNotSet();
    /// @notice The manager asked to send to a chain other than `PEER_NTT_CHAIN_ID`.
    error UnexpectedRecipientChain(uint16 recipientChain);
    /// @notice The manager forwarded a delivery payment; EEZ delivery is free.
    error DeliveryPaymentNotSupported(uint256 deliveryPayment);
    /// @notice The caller is not the EEZ proxy of the peer transceiver on the peer rollup.
    error NotFromPeerTransceiver(address caller);
    /// @notice The manager did not execute the message during this call: it had executed the digest
    ///         before, or it accepted the message without executing it. Nothing was paid out.
    /// @param digest The NTT message digest.
    error TransferNotCompleted(bytes32 digest);
    /// @notice The NTT manager has rate limiting, so it could queue an inbound transfer.
    error ManagerCanQueue();
    /// @notice `redeliver` was given a message this transceiver never sent.
    error UnknownMessage(bytes32 messageHash);
    /// @notice `redeliver` was called while the local manager is paused.
    error ManagerPaused();

    // ── Route configuration ─────────────────────────────────────────────────────────────────────

    /// @notice Tags an EEZ transceiver message (`0x99` + "EEZ"), in NTT's prefix convention.
    function TRANSCEIVER_PAYLOAD_PREFIX() external view returns (bytes4);

    /// @notice The EEZ manager on this chain: `EEZ` on Ethereum, `EEZL2` on the L2. It creates
    ///         cross-chain proxies and records which proxy represents which remote contract.
    function REGISTRY() external view returns (IProxyRegistry);

    /// @notice The NTT chain ID of the peer side. It equals the chain ID the peer manager was
    ///         deployed with; the local manager's `setPeer` for this ID names the peer manager.
    function PEER_NTT_CHAIN_ID() external view returns (uint16);

    /// @notice The peer side's EEZ rollup ID (0 for Ethereum).
    function PEER_ROLLUP_ID() external view returns (uint64);

    /// @notice The peer transceiver (its proxy address), or address(0) before `setPeerTransceiver`.
    function peerTransceiver() external view returns (address);

    /// @notice Set the peer transceiver on the peer side. Only the manager's owner.
    /// @dev Reverts with `ZeroAddress` for address(0).
    function setPeerTransceiver(address peer) external;

    // ── Messages ────────────────────────────────────────────────────────────────────────────────

    /// @notice Whether this transceiver sent `keccak256(encodedMessage)`, so `redeliver` accepts it.
    function isMessageSent(bytes32 messageHash) external view returns (bool);

    /// @notice Deliver a message from the peer transceiver to this transceiver's manager.
    /// @dev Only the EEZ proxy that represents the peer transceiver on the peer rollup may call.
    ///      Reverts unless the manager executed the transfer during this call, which pays out or
    ///      reverts: the digest must be unexecuted before the call and executed after it
    ///      (`TransferNotCompleted`), so a duplicate of a delivered message reverts with that
    ///      error before it reaches the manager. The manager rejects a payload that is
    ///      not an NTT token transfer and a recipient that is not an EVM address.
    /// @param encodedMessage A TransceiverMessage with `TRANSCEIVER_PAYLOAD_PREFIX` whose manager
    ///        payload is an NTT token transfer.
    /// @return The delivery receipt, `DeliveryReceipt.DELIVERED`.
    function receiveMessage(bytes calldata encodedMessage) external returns (bytes32);

    /// @notice Send a message this transceiver already sent to the peer again. Anyone may call.
    /// @dev Recovers a transfer whose local side completed without the peer side, as a lookup-only
    ///      EEZ entry can cause. For a message already delivered, the peer transceiver's executed
    ///      check reverts, and so does this call. Reverts with `UnknownMessage`
    ///      for a message not sent here, `ManagerPaused` while the local manager is paused and
    ///      `PeerNotSet` without a peer.
    ///
    ///      The peer receives `encodedMessage` with its transceiver payload set to the caller's
    ///      20-byte address. Each caller's proxy call therefore differs, and a lookup-only entry
    ///      left by another account's reverted call cannot complete this one. The protection holds
    ///      only for a caller whose call nobody else can reproduce: an EOA, or a contract that only
    ///      its operator can call. A smart account that executes signed operations does not qualify.
    /// @param encodedMessage The `encodedMessage` of a `MessageSent` event of this transceiver.
    function redeliver(bytes calldata encodedMessage) external;
}
