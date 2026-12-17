// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {TruekaErrors} from "../base/TruekaErrors.sol";

/// @title UniswapV3Path
/// @notice Validates a route and encodes it as a Uniswap V3 path for exact-output swaps.
library UniswapV3Path {
    /// @notice Encodes `tokens`/`fees` in reverse order, as required by `exactOutput`:
    ///         tokenOut, fee, ..., fee, tokenIn.
    /// @param tokens Route: [tokenIn, ..., tokenOut]; at least two distinct endpoints.
    /// @param fees Uniswap V3 fee tier of each hop; exactly `tokens.length - 1` elements.
    function encodeExactOutput(address[] calldata tokens, uint24[] calldata fees)
        internal
        pure
        returns (bytes memory path)
    {
        uint256 n = tokens.length;
        if (n < 2 || fees.length != n - 1) revert TruekaErrors.InvalidPath();
        if (tokens[0] == tokens[n - 1]) revert TruekaErrors.InvalidPath();

        path = abi.encodePacked(tokens[n - 1]);
        for (uint256 i = n - 1; i > 0; --i) {
            path = abi.encodePacked(path, fees[i - 1], tokens[i - 1]);
        }
    }
}
