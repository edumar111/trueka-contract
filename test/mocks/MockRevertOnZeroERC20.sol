// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {MockERC20} from "./MockERC20.sol";

/// @notice Token that reverts on zero-amount transfers, as some real ERC-20s do.
///         Used to check that the contract never makes zero transfers (zero fee, zero leftover).
contract MockRevertOnZeroERC20 is MockERC20 {
    constructor(string memory name_, string memory symbol_, uint8 decimals_) MockERC20(name_, symbol_, decimals_) {}

    function transfer(address to, uint256 value) public override returns (bool) {
        require(value > 0, "zero transfer");
        return super.transfer(to, value);
    }

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        require(value > 0, "zero transfer");
        return super.transferFrom(from, to, value);
    }
}
