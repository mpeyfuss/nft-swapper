// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "forge-std-1.11.0/Test.sol";
import {Ownable} from "@openzeppelin-contracts-5.5.0/access/Ownable.sol";
import {NFTSwapper} from "src/NFTSwapper.sol";
import {MockERC1155} from "./mocks/MockERC1155.sol";
import {MockERC721} from "./mocks/MockERC721.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract NFTSwapperTest is Test {
    NFTSwapper public swapper;
    MockERC1155 public edition1;
    MockERC1155 public edition2;
    MockERC721 public oneOfOne;
    MockERC20 public coin;

    address mark = address(0xbeef);
    address bob = address(0xc0ffee);

    bytes32 public secret = keccak256("secret");

    function setUp() public {
        // Coin
        coin = new MockERC20(address(this));

        // One of One
        oneOfOne = new MockERC721(bob);

        // Editions
        edition1 = new MockERC1155(10, mark);
        edition2 = new MockERC1155(1, bob);

        // Swapper
        address[] memory allowedNftContracts = new address[](1);
        allowedNftContracts[0] = address(edition1);
        swapper = new NFTSwapper(
            address(this), 10, block.number + 420, keccak256(abi.encodePacked(secret)), allowedNftContracts
        );
    }

    function test_accessControl(address hacker) public {
        vm.assume(hacker != address(this));

        vm.startPrank(hacker);

        // allowNftContracts
        address[] memory allowedNftContracts = new address[](1);
        allowedNftContracts[0] = address(edition1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, hacker));
        swapper.allowNftContracts(allowedNftContracts, false);

        // withdrawCurrency
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, hacker));
        swapper.withdrawCurrency(address(0), hacker, 1000);

        // withdrawERC721
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, hacker));
        swapper.withdrawERC721(address(oneOfOne), hacker, 1);

        vm.stopPrank();
    }

    function test_onERC1155Received() public {
        // Try minting to the swapper

        // Try with edition 2

        // Try sending 0 quantity

        // Try sending more than one quantity

        // Enter 10 times

        // Try entering an 11th time

        // Try entering after the deadline has passed
    }

    function test_onERC1155BatchReceived() public {
        // Test an array mismatch

        // Try minting to the swapper

        // Try with edition 2

        // Try sending 0 quantity

        // Try sending more than one quantity

        // Enter 10 times

        // Try entering an 11th time

        // Try entering after the deadline has passed
    }

    function test_revealRandomness() public {}

    function test_claim_oneEntry() public {}

    function test_claim() public {}

    function test_cancel() public {}

    function test_reclaim(uint8 numEntries) public {}

    function test_withdrawCurrency(uint256 amt) public {
        amt = bound(amt, 1, 100 ether);

        // test eth
        vm.deal(address(this), amt);
        payable(address(swapper)).call{value: amt}("");
        assertEq(address(swapper).balance, amt, "swapper didn't receive eth");
        vm.expectRevert(NFTSwapper.CannotSendToZeroAddress.selector);
        swapper.withdrawCurrency(address(0), address(0), amt);
        swapper.withdrawCurrency(address(0), bob, amt);
        assertEq(address(swapper).balance, 0, "swapper eth balance didn't clear");
        assertEq(bob.balance, amt, "bob didn't get the eth");

        // test coin
        coin.transfer(address(swapper), amt);
        assertEq(coin.balanceOf(address(swapper)), amt, "swapper didn't receive coin");
        vm.expectRevert(NFTSwapper.CannotSendToZeroAddress.selector);
        swapper.withdrawCurrency(address(coin), address(0), amt);
        swapper.withdrawCurrency(address(coin), bob, amt);
        assertEq(coin.balanceOf(address(swapper)), 0, "swapper coin balance didn't clear");
        assertEq(coin.balanceOf(bob), amt, "bob didn't get the coin");
    }

    function test_withdrawERC721() public {
        vm.prank(bob);
        oneOfOne.transferFrom(bob, address(swapper), 1);

        assertEq(oneOfOne.ownerOf(1), address(swapper), "swapper doesn't own 721");
        swapper.withdrawERC721(address(oneOfOne), bob, 1);
        assertEq(oneOfOne.ownerOf(1), bob, "bob doesn't own 721");
    }

    function test_supportsInterface() public view {
        assertTrue(swapper.supportsInterface(0x01ffc9a7), "ERC-165 failure"); // ERC-165
        assertTrue(swapper.supportsInterface(0x4e2312e0), "ERC-1155 Receiver failure"); // ERC-1155 Receiver
    }
}
