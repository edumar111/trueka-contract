// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ISwapRouter02, IQuoterV2} from "../interfaces/IUniswapV3.sol";
import {IWETH9} from "../interfaces/IWETH9.sol";
import {ISignatureTransfer} from "../interfaces/ISignatureTransfer.sol";
import {UniswapV3Path} from "../libraries/UniswapV3Path.sol";
import {TruekaErrors} from "./TruekaErrors.sol";

/// @title SwapSettlement
/// @notice Moves the funds: collects the payer's input (ERC-20, native ETH or Permit2), runs the Uniswap V3
///         exact-output swap, splits the payment between recipient and treasury and refunds the leftover.
/// @dev Holds no balance and no router allowance at the end of every settlement.
///      Reentrancy protection is applied by the inheriting contract on its external entry points.
// `receive()` only accepts ETH from WETH (unwrapped leftover), which `_swapAndSettle` refunds to the payer in the
// same transaction via `call`; no ETH stays in the contract.
// forge-lint: disable-next-line(locked-ether)
abstract contract SwapSettlement is TruekaErrors {
    using SafeERC20 for IERC20;

    /// @dev How the payer's funds reach `_swapAndSettle`.
    enum InputSource {
        Erc20, // the contract calls `transferFrom` (requires a prior `approve`)
        Native, // ETH in `msg.value`; wrapped into WETH and the leftover is refunded in ETH
        Prefunded // already held by the contract (transferred by Permit2)
    }

    /// @notice Protocol fee on payments that involve a swap: 0.10%.
    uint256 public constant PAY_FEE_BPS = 10;
    // Basis points are conventionally written as 10_000; `1e4` would be less readable.
    // aderyn-ignore-next-line(large-numeric-literal)
    uint256 public constant BPS_DENOMINATOR = 10_000;

    /// @notice Uniswap V3 SwapRouter02.
    ISwapRouter02 public immutable swapRouter;
    /// @notice Uniswap V3 QuoterV2.
    IQuoterV2 public immutable quoter;
    /// @notice The network's Wrapped Ether (for native ETH payments).
    IWETH9 public immutable weth;
    /// @notice Uniswap Permit2 (to authorize payments with a signature instead of `approve`).
    ISignatureTransfer public immutable permit2;

    constructor(address swapRouter_, address quoter_, address weth_, address permit2_) {
        if (swapRouter_ == address(0) || quoter_ == address(0) || weth_ == address(0) || permit2_ == address(0)) {
            revert ZeroAddress();
        }
        swapRouter = ISwapRouter02(swapRouter_);
        quoter = IQuoterV2(quoter_);
        weth = IWETH9(weth_);
        permit2 = ISignatureTransfer(permit2_);
    }

    /// @notice Only accepts ETH from the WETH contract (when unwrapping the leftover of an ETH payment).
    receive() external payable {
        if (msg.sender != address(weth)) revert UnexpectedEth();
    }

    /// @notice Quotes a payment with a swap using the current state of the pools.
    /// @dev Not `view` because QuoterV2 simulates the swap; call it with `eth_call` (no gas cost).
    /// @return amountIn Input token required (without slippage margin).
    /// @return fee Fee the treasury will receive.
    /// @return netToRecipient Amount the recipient will receive.
    function quoteSwapAndPay(uint256 amountOut, address[] calldata tokens, uint24[] calldata fees)
        external
        returns (uint256 amountIn, uint256 fee, uint256 netToRecipient)
    {
        if (amountOut == 0) revert ZeroAmount();
        bytes memory path = UniswapV3Path.encodeExactOutput(tokens, fees);

        // Only `amountIn` matters; the post-swap prices and the gas estimate are not used.
        // slither-disable-start unused-return
        // forge-lint: disable-next-line(unused-return)
        (amountIn,,,) = quoter.quoteExactOutput(path, amountOut);
        // slither-disable-end unused-return
        fee = _fee(amountOut);
        netToRecipient = amountOut - fee;
    }

    /// @dev Charges `tokens[0]` to the payer, performs the exact-output swap, refunds the leftover
    ///      and splits `amountOut` between the recipient (net) and the treasury (fee).
    ///      `source` indicates how the funds arrive: `Erc20` (transferFrom), `Native` (ETH in `msg.value`, which
    ///      is wrapped into WETH; the leftover is refunded in ETH) or `Prefunded` (Permit2 already deposited them).
    function _swapAndSettle(
        uint256 amountOut,
        uint256 amountInMax,
        address[] calldata tokens,
        uint24[] calldata fees,
        address recipient,
        InputSource source
    ) internal returns (uint256 amountIn, uint256 fee) {
        if (amountOut == 0 || amountInMax == 0) revert ZeroAmount();
        bytes memory path = UniswapV3Path.encodeExactOutput(tokens, fees);

        IERC20 tokenIn = IERC20(tokens[0]);
        IERC20 tokenOut = IERC20(tokens[tokens.length - 1]);

        if (source == InputSource.Native) {
            if (address(tokenIn) != address(weth)) revert InvalidPath();
            weth.deposit{value: amountInMax}();
        } else if (source == InputSource.Erc20) {
            tokenIn.safeTransferFrom(msg.sender, address(this), amountInMax);
        }
        tokenIn.forceApprove(address(swapRouter), amountInMax);

        // Protected by `nonReentrant` on the external functions; state writes
        // (`paymentStatus`) happen before this call.
        // forge-lint: disable-start(reentrancy-no-eth)
        amountIn = swapRouter.exactOutput(
            ISwapRouter02.ExactOutputParams({
                path: path, recipient: address(this), amountOut: amountOut, amountInMaximum: amountInMax
            })
        );
        // forge-lint: disable-end(reentrancy-no-eth)

        tokenIn.forceApprove(address(swapRouter), 0);

        // The payment is split first and the leftover is refunded to the payer last (checks-effects-interactions):
        // if the payer re-enters when receiving ETH, nothing is left pending in this call.
        fee = _fee(amountOut);
        tokenOut.safeTransfer(recipient, amountOut - fee);
        if (fee > 0) tokenOut.safeTransfer(_feeRecipient(), fee);

        uint256 refund = amountInMax - amountIn;
        if (refund > 0) {
            if (source == InputSource.Native) {
                // Call to the WETH contract (immutable and trusted address), not to the payer.
                // forge-lint: disable-next-line(reentrancy-no-eth)
                weth.withdraw(refund);
                // Last operation, additionally protected by `nonReentrant`; gas is not capped so that
                // smart wallets (Safe, 7702 accounts) can receive the refund.
                // Slither: the recipient is always `msg.sender` and the amount is only the unused part of the
                // ETH that the payer itself sent (`msg.value - amountIn`); it cannot be redirected to anyone else.
                // slither-disable-start arbitrary-send-eth,low-level-calls
                // forge-lint: disable-next-line(reentrancy-eth)
                (bool ok,) = msg.sender.call{value: refund}("");
                // slither-disable-end arbitrary-send-eth,low-level-calls
                if (!ok) revert EthTransferFailed();
            } else {
                tokenIn.safeTransfer(msg.sender, refund);
            }
        }
    }

    /// @dev Transfers with Permit2 from the payer (`owner = msg.sender`), checking that the signed token is the
    ///      expected one. Permit2 verifies the signature, the `spender` (this contract), the single-use nonce, the
    ///      deadline and that `amount` does not exceed the signed amount.
    function _permitTransfer(
        ISignatureTransfer.PermitTransferFrom calldata permit,
        bytes calldata permitSignature,
        address expectedToken,
        address to,
        uint256 amount
    ) internal {
        if (permit.permitted.token != expectedToken) revert PermitTokenMismatch();
        if (amount == 0) revert ZeroAmount();
        permit2.permitTransferFrom(
            permit,
            ISignatureTransfer.SignatureTransferDetails({to: to, requestedAmount: amount}),
            msg.sender,
            permitSignature
        );
    }

    /// @dev Standard `deadline` usage (same as Uniswap): a few seconds of drift do not affect a limit of minutes.
    function _checkDeadline(uint256 deadline) internal view {
        // slither-disable-start timestamp
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > deadline) revert Expired();
        // slither-disable-end timestamp
    }

    /// @dev Current fee recipient (the treasury), provided by the inheriting contract.
    function _feeRecipient() internal view virtual returns (address);

    function _fee(uint256 amountOut) internal pure returns (uint256) {
        return (amountOut * PAY_FEE_BPS) / BPS_DENOMINATOR;
    }
}
