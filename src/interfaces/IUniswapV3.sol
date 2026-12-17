// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Subset of Uniswap V3 SwapRouter02 used by Trueka.
/// @dev The "02" is the contract's own version, NOT Uniswap V2: SwapRouter02 is the second router released for
///      Uniswap V3 (repo Uniswap/swap-router-contracts), replacing the original `SwapRouter`. It can also route
///      through V2 pools, but Trueka only uses its V3 `exactOutput` (defined in the official `IV3SwapRouter`).
///      Arbitrum One: 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45.
interface ISwapRouter02 {
    struct ExactOutputParams {
        bytes path; // reversed: tokenOut, fee, ..., tokenIn
        address recipient;
        uint256 amountOut;
        uint256 amountInMaximum;
    }

    function exactOutput(ExactOutputParams calldata params) external payable returns (uint256 amountIn);
}

/// @notice Subset of Uniswap V3 QuoterV2. Not `view`: it simulates the swap and reverts internally.
/// @dev The "V2" is the quoter's own version, NOT Uniswap V2: QuoterV2 is the second quoter for Uniswap V3
///      (repo Uniswap/v3-periphery, `lens/QuoterV2.sol`), replacing the original `Quoter`.
///      Arbitrum One: 0x61fFE014bA17989E743c5F6cB21bF9697530B21e.
interface IQuoterV2 {
    function quoteExactOutput(bytes memory path, uint256 amountOut)
        external
        returns (
            uint256 amountIn,
            uint160[] memory sqrtPriceX96AfterList,
            uint32[] memory initializedTicksCrossedList,
            uint256 gasEstimate
        );
}
