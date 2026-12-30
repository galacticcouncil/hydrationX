// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC1967Proxy} from "openzeppelin-contracts/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {IManagerBase} from "native-token-transfers/interfaces/IManagerBase.sol";
import {NttManager} from "native-token-transfers/NttManager/NttManager.sol";
import {NttManagerNoRateLimiting} from "native-token-transfers/NttManager/NttManagerNoRateLimiting.sol";

import {EEZTransceiver} from "../../src/ntt/EEZTransceiver.sol";

/// @title NttDeployment
/// @notice The deployment steps of an NTT route over EEZ, shared by the deploy scripts and the tests.
/// @dev Internal functions run in the caller's context, so the caller (the broadcasting account
///      in a script) deploys each implementation and then initializes its proxy, as NTT requires:
///      `initialize` accepts only the implementation's deployer, who becomes the owner.
library NttDeployment {
    /// @notice NTT chain ID of Ethereum on every EEZ route; the spec's chain-ID table.
    uint16 internal constant ETHEREUM_NTT_CHAIN_ID = 2;
    /// @notice EEZ's rollup ID for Ethereum.
    uint64 internal constant ETHEREUM_ROLLUP_ID = 0;

    /// @notice An NTT manager without rate limiting (so it never queues), behind an ERC1967 proxy,
    ///         initialized and owned by the caller.
    function manager(address token, IManagerBase.Mode mode, uint16 nttChainId) internal returns (NttManager m) {
        address impl = address(new NttManagerNoRateLimiting(token, mode, nttChainId));
        m = NttManager(address(new ERC1967Proxy(impl, "")));
        m.initialize();
    }

    /// @notice An `EEZTransceiver` for `nttManager`, behind an ERC1967 proxy, initialized, and
    ///         registered as the manager's only transceiver (threshold 1). Its peer is not set.
    /// @dev The caller must own `nttManager`.
    function transceiver(
        NttManager nttManager,
        address eezRegistry,
        uint16 peerNttChainId,
        uint64 peerRollupId
    )
        internal
        returns (EEZTransceiver t)
    {
        address impl = address(new EEZTransceiver(address(nttManager), eezRegistry, peerNttChainId, peerRollupId));
        t = EEZTransceiver(address(new ERC1967Proxy(impl, "")));
        t.initialize();
        nttManager.setTransceiver(address(t));
    }
}
