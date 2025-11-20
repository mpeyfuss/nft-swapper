// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC1155} from "@openzeppelin-contracts-5.5.0/token/ERC1155/ERC1155.sol";

/// @title MockERC1155
/// @notice Simple ERC1155 for testing. Mints tokens to `mintTo` in the constructor.
contract MockERC1155 is ERC1155 {
    constructor(uint256 numTokens, address mintTo) ERC1155("uri") {
        for (uint256 i = 1; i <= numTokens; i++) {
            _mint(mintTo, i, 1000, "");
        }
    }

    function mint(uint256 id, address mintTo) external {
        _mint(mintTo, id, 1000, "");
    }
}
