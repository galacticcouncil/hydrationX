// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {INttToken} from "native-token-transfers/interfaces/INttToken.sol";

import {BridgedToken} from "../../src/ntt/BridgedToken.sol";

contract BridgedTokenTest is Test {
    BridgedToken internal token;
    address internal governance = makeAddr("governance");
    address internal manager = makeAddr("L2 NTT manager");
    address internal alice = makeAddr("alice");

    function setUp() public {
        token = new BridgedToken("Hydration USDT", "hUSDT", 6, governance);
        vm.prank(governance);
        token.setMinter(manager);
    }

    function test_metadataAndOwner() public view {
        assertEq(token.name(), "Hydration USDT");
        assertEq(token.symbol(), "hUSDT");
        assertEq(token.decimals(), 6);
        assertEq(token.owner(), governance);
        assertEq(token.minter(), manager);
    }

    function test_mint_onlyTheMinter() public {
        vm.prank(manager);
        token.mint(alice, 5e6);
        assertEq(token.balanceOf(alice), 5e6);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(INttToken.CallerNotMinter.selector, alice));
        token.mint(alice, 1);

        vm.prank(governance);
        vm.expectRevert(abi.encodeWithSelector(INttToken.CallerNotMinter.selector, governance));
        token.mint(alice, 1);
    }

    /// @dev The manager burns from its own balance after pulling the sender's tokens.
    function test_burn_fromTheCallersBalance() public {
        vm.prank(manager);
        token.mint(manager, 5e6);
        vm.prank(manager);
        token.burn(2e6);
        assertEq(token.balanceOf(manager), 3e6);
        assertEq(token.totalSupply(), 3e6);
    }

    function test_setMinter_onlyTheOwnerAndNeverZero() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        token.setMinter(alice);

        vm.prank(governance);
        vm.expectRevert(INttToken.InvalidMinterZeroAddress.selector);
        token.setMinter(address(0));

        address next = makeAddr("next manager");
        vm.expectEmit(address(token));
        emit INttToken.NewMinter(manager, next);
        vm.prank(governance);
        token.setMinter(next);

        vm.prank(manager);
        vm.expectRevert(abi.encodeWithSelector(INttToken.CallerNotMinter.selector, manager));
        token.mint(alice, 1);
    }

    function test_ownership_isTwoStep() public {
        address newOwner = makeAddr("new governance");
        vm.prank(governance);
        token.transferOwnership(newOwner);
        assertEq(token.owner(), governance);
        vm.prank(newOwner);
        token.acceptOwnership();
        assertEq(token.owner(), newOwner);
    }
}
