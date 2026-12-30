// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";

import {INttToken} from "native-token-transfers/interfaces/INttToken.sol";

/// @title BridgedToken
/// @notice The L2 representation of an ERC-20 held in custody on Ethereum (hUSDT, hUSDC, ...). Its
///         L2 NTT manager, in BURNING mode, is the only minter.
/// @dev A plain ERC-20 for applications. Supply changes only through the minter's `mint` and a
///      holder's `burn`/`burnFrom`; the manager burns from its own balance after pulling the
///      sender's tokens. Supply minus burns on L2 must equal the L1 manager's locked balance for
///      the route, which the minter alone cannot keep true: the owner can name another minter, so
///      the owner is part of the bridge's trust (see `docs/hydration/bridge/spec.md`).
contract BridgedToken is ERC20, ERC20Burnable, Ownable2Step, INttToken {
    uint8 private immutable DECIMALS;

    /// @notice The only account that may mint: the route's L2 NTT manager.
    address public minter;

    /// @param name_ Token name.
    /// @param symbol_ Token symbol.
    /// @param decimals_ The original L1 token's decimals.
    /// @param owner_ Can change the minter; governance in production.
    constructor(
        string memory name_,
        string memory symbol_,
        uint8 decimals_,
        address owner_
    )
        ERC20(name_, symbol_)
        Ownable(owner_)
    {
        DECIMALS = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return DECIMALS;
    }

    /// @inheritdoc INttToken
    function mint(address account, uint256 amount) external {
        if (msg.sender != minter) revert CallerNotMinter(msg.sender);
        _mint(account, amount);
    }

    /// @inheritdoc INttToken
    function setMinter(address newMinter) external onlyOwner {
        if (newMinter == address(0)) revert InvalidMinterZeroAddress();
        emit NewMinter(minter, newMinter);
        minter = newMinter;
    }

    /// @inheritdoc INttToken
    function burn(uint256 amount) public override(ERC20Burnable, INttToken) {
        super.burn(amount);
    }
}
