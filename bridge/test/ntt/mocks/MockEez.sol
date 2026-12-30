// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {DeliveryReceipt} from "../../../src/eez/DeliveryReceipt.sol";
import {IProxyRegistry} from "../../../src/eez/IProxyRegistry.sol";

/// @notice Stands in for an EEZ cross-chain proxy in unit tests, where both chains share one EVM.
///         Accepts calls only from `SOURCE` and replays them on `TARGET`, returning or re-throwing
///         the target's result, so the target sees this contract as the authenticated caller.
/// @dev Collapses the two real proxies (the source-side proxy of the target and the target-side
///      proxy of the source) into one; the integration tests use the real EEZ contracts instead.
///      `consumeNextAsLookupOnly` makes the next call return the delivery receipt without reaching
///      the target, as a call that consumes a leftover lookup-only EEZ entry does.
contract MockEezProxy {
    address public immutable SOURCE;
    address public immutable TARGET;
    bool public lookupOnlyNext;

    error NotSource(address caller);

    constructor(address source, address target) {
        SOURCE = source;
        TARGET = target;
    }

    function consumeNextAsLookupOnly() external {
        lookupOnlyNext = true;
    }

    fallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != SOURCE) revert NotSource(msg.sender);
        if (lookupOnlyNext) {
            lookupOnlyNext = false;
            return abi.encode(DeliveryReceipt.DELIVERED);
        }
        (bool ok, bytes memory ret) = TARGET.call(data);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        return ret;
    }
}

/// @notice A settable `IProxyRegistry` for unit tests: which proxy `getOrCreateCrossChainProxy`
///         returns, and which remote identity `authorizedProxies` reports for a proxy.
/// @dev An unregistered (address, rollup) pair yields a fixed address with no code, like a proxy
///      that EEZ never created: a call to it succeeds and returns nothing.
contract MockEezRegistry is IProxyRegistry {
    struct Identity {
        bool isProxy;
        address originalAddress;
        uint64 originalRollupId;
    }

    mapping(address original => mapping(uint64 rollupId => address)) internal proxyOf;
    mapping(address proxy => Identity) internal identityOf;

    /// @notice `getOrCreateCrossChainProxy(original, rollupId)` returns `proxy` on this chain.
    function setProxy(address original, uint64 rollupId, address proxy) external {
        proxyOf[original][rollupId] = proxy;
    }

    /// @notice `authorizedProxies(proxy)` reports (`original`, `rollupId`) on this chain.
    function authorize(address proxy, address original, uint64 rollupId) external {
        identityOf[proxy] = Identity(true, original, rollupId);
    }

    function authorizedProxies(address proxy) external view returns (bool, address, uint64) {
        Identity memory id = identityOf[proxy];
        return (id.isProxy, id.originalAddress, id.originalRollupId);
    }

    function getOrCreateCrossChainProxy(address original, uint64 rollupId) external view returns (address) {
        return computeCrossChainProxyAddress(original, rollupId);
    }

    function computeCrossChainProxyAddress(address original, uint64 rollupId) public view returns (address) {
        address proxy = proxyOf[original][rollupId];
        if (proxy != address(0)) return proxy;
        return address(uint160(uint256(keccak256(abi.encode("missing proxy", original, rollupId)))));
    }
}
