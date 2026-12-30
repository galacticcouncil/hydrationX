// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @dev The L1 EEZ registry's public `rollups` getter. Deploy scripts use it to check that a rollup
///      ID is registered before wiring a route to it.
interface IEEZRollups {
    function rollups(uint64 rollupId) external view returns (address rollupContract, bytes32 root, uint256 etherBalance);
}
