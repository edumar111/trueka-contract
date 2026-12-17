// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockERC20} from "./MockERC20.sol";
import {ISwapRouter02} from "../../src/interfaces/IUniswapV3.sol";

/// @dev Reads tokenOut (first 20 bytes) and tokenIn (last 20 bytes) from an exactOutput path.
library V3PathReader {
    function ends(bytes memory path) internal pure returns (address tokenOut, address tokenIn) {
        uint256 len = path.length;
        assembly {
            tokenOut := shr(96, mload(add(path, 32)))
            tokenIn := shr(96, mload(add(add(path, 32), sub(len, 20))))
        }
    }
}

/// @notice Mock V3 router with a fixed exchange rate: amountIn = ceil(amountOut * rateNum / rateDen).
/// @dev Ignores intermediate hops; stores the last received path to verify its encoding.
contract MockSwapRouter02 {
    uint256 public immutable rateNum;
    uint256 public immutable rateDen;
    bytes public lastPath;

    constructor(uint256 rateNum_, uint256 rateDen_) {
        rateNum = rateNum_;
        rateDen = rateDen_;
    }

    function quote(uint256 amountOut) public view returns (uint256) {
        return (amountOut * rateNum + rateDen - 1) / rateDen;
    }

    function exactOutput(ISwapRouter02.ExactOutputParams calldata params) external payable returns (uint256 amountIn) {
        lastPath = params.path;
        (address tokenOut, address tokenIn) = V3PathReader.ends(params.path);
        amountIn = quote(params.amountOut);
        require(amountIn <= params.amountInMaximum, "Too much requested");
        IERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn);
        MockERC20(tokenOut).mint(params.recipient, params.amountOut);
    }
}

/// @notice Mock QuoterV2 that uses the same exchange rate as the mock router.
contract MockQuoterV2 {
    MockSwapRouter02 public immutable router;

    constructor(MockSwapRouter02 router_) {
        router = router_;
    }

    function quoteExactOutput(bytes memory, uint256 amountOut)
        external
        view
        returns (uint256 amountIn, uint160[] memory, uint32[] memory, uint256)
    {
        amountIn = router.quote(amountOut);
        return (amountIn, new uint160[](0), new uint32[](0), 0);
    }
}
