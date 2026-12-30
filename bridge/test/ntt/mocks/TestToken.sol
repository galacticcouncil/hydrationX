// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice A plain L1 ERC-20 with chosen decimals and open minting, standing in for USDT or WETH.
///         Like USDT, it can charge a transfer fee in basis points, taken from the amount sent;
///         the fee is off by default.
contract TestToken is ERC20 {
    /// @notice Receives transfer fees.
    address public constant FEE_SINK = address(0xFEE);

    uint8 private immutable DECIMALS;
    uint256 public feeBasisPoints;

    constructor(string memory symbol_, uint8 decimals_) ERC20(symbol_, symbol_) {
        DECIMALS = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return DECIMALS;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setTransferFee(uint256 basisPoints) external {
        feeBasisPoints = basisPoints;
    }

    function _update(address from, address to, uint256 value) internal override {
        uint256 fee = from == address(0) || to == address(0) ? 0 : value * feeBasisPoints / 10_000;
        if (fee != 0) super._update(from, FEE_SINK, fee);
        super._update(from, to, value - fee);
    }
}
