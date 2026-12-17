// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ISignatureTransfer} from "./interfaces/ISignatureTransfer.sol";
import {PaymentRequests} from "./base/PaymentRequests.sol";
import {SwapSettlement} from "./base/SwapSettlement.sol";
import {EmergencyGuardian} from "./base/EmergencyGuardian.sol";

/// @title TruekaRouter
/// @notice Pay with any token, get paid in the currency you want.
/// @dev Immutable, ownerless and non-custodial contract built on Uniswap V3 (SwapRouter02).
///      At the end of every call it holds no token balance and no allowance towards the router.
///      Fee-on-transfer tokens are not supported.
///
///      This contract is the public API and only orchestrates three modules:
///      - `PaymentRequests`: merchant-signed requests (EIP-712, signature validation, status, cancellation).
///      - `SwapSettlement`: funds movement (input collection, Uniswap V3 swap, fee split, refunds).
///      - `EmergencyGuardian`: temporary, renounceable powers (pause up to 7 days, timelocked treasury change).
///        It can stop payments, never move funds; cancelling requests keeps working during a pause.
///
///      Every payment fulfills a `PaymentRequest` signed by the merchant (EIP-712) that fixes the recipient,
///      token, amount, reference, expiry and whether it is single-use. There are no unsigned payments.
///
///      Payments can be made with ERC-20 tokens or with native ETH (`swapETHAndPayRequest`): the ETH is wrapped
///      into WETH, swapped, and any leftover is refunded in ETH within the same transaction.
///      With Permit2 (`*WithPermit2`), the payer authorizes each payment with a signature instead of an `approve`.
contract TruekaRouter is ReentrancyGuard, PaymentRequests, SwapSettlement, EmergencyGuardian {
    using SafeERC20 for IERC20;

    /// @notice Value of `tokenIn` in the `Payment` event when the payment was made with native ETH.
    address public constant NATIVE_ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @param paymentRef Payment reference (order or product).
    /// @param amountIn Amount of tokenIn actually charged to the payer.
    /// @param amountOut Gross payment amount in tokenOut (net to the recipient + fee).
    /// @param fee Fee sent to the treasury, in tokenOut.
    event Payment(
        bytes32 indexed paymentRef,
        address indexed payer,
        address indexed recipient,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOut,
        uint256 fee
    );

    /// @param guardian_ Emergency guardian (a Safe multisig); `address(0)` to deploy without one.
    constructor(
        address swapRouter_,
        address quoter_,
        address treasury_,
        address weth_,
        address permit2_,
        address guardian_
    ) SwapSettlement(swapRouter_, quoter_, weth_, permit2_) EmergencyGuardian(treasury_, guardian_) {}

    // =====================================================================
    //                 PAYMENTS SIGNED BY THE MERCHANT (EIP-712)
    // =====================================================================

    /// @notice Pays a signed request with the same token the merchant asks for. No fee.
    /// @param req Signed payment request.
    /// @param signature EIP-712 signature by `req.recipient` (EOA or ERC-1271 wallet).
    function payRequest(PaymentRequest calldata req, bytes calldata signature) external nonReentrant whenNotPaused {
        _useRequest(req, signature);
        IERC20(req.tokenOut).safeTransferFrom(msg.sender, req.recipient, req.amountOut);
        _emitPayment(req.paymentRef, req.recipient, req.tokenOut, req.tokenOut, req.amountOut, req.amountOut, 0);
    }

    /// @notice Pays a signed request with any token (0.10% fee).
    /// @dev `tokens[last]` must be `req.tokenOut`.
    /// @param req Signed payment request.
    /// @param signature EIP-712 signature by `req.recipient` (EOA or ERC-1271 wallet).
    /// @param amountInMax Maximum amount of input token the payer is willing to spend.
    /// @param tokens Route: [tokenIn, ..., req.tokenOut].
    /// @param fees Uniswap V3 fee tier of each hop.
    /// @param deadline Payer's deadline to execute the swap (independent of `req.expiry`).
    /// @return amountIn Amount of tokenIn actually charged.
    function swapAndPayRequest(
        PaymentRequest calldata req,
        bytes calldata signature,
        uint256 amountInMax,
        address[] calldata tokens,
        uint24[] calldata fees,
        uint256 deadline
    ) external nonReentrant whenNotPaused returns (uint256 amountIn) {
        _prepareSignedSwap(req, signature, tokens, deadline);
        uint256 fee;
        (amountIn, fee) = _swapAndSettle(req.amountOut, amountInMax, tokens, fees, req.recipient, InputSource.Erc20);
        _emitPayment(req.paymentRef, req.recipient, tokens[0], req.tokenOut, amountIn, req.amountOut, fee);
    }

    /// @notice Pays a signed request with native ETH. `msg.value` is the maximum the payer is willing to spend.
    /// @dev `tokens[0]` must be WETH and `tokens[last]` must be `req.tokenOut`. The leftover is refunded in ETH.
    function swapETHAndPayRequest(
        PaymentRequest calldata req,
        bytes calldata signature,
        address[] calldata tokens,
        uint24[] calldata fees,
        uint256 deadline
    ) external payable nonReentrant whenNotPaused returns (uint256 amountIn) {
        _prepareSignedSwap(req, signature, tokens, deadline);
        uint256 fee;
        (amountIn, fee) = _swapAndSettle(req.amountOut, msg.value, tokens, fees, req.recipient, InputSource.Native);
        _emitPayment(req.paymentRef, req.recipient, NATIVE_ETH, req.tokenOut, amountIn, req.amountOut, fee);
    }

    // =====================================================================
    //                 SIGNED PAYMENTS AUTHORIZED WITH PERMIT2
    // =====================================================================

    /// @notice Pays a signed request with the same token the merchant asks for, authorized with Permit2. No fee.
    /// @dev Permit2 transfers `req.amountOut` directly from the payer to the merchant. `permit.permitted.token`
    ///      must be `req.tokenOut`. Only the payer (`msg.sender`) can use their own permit signature.
    function payRequestWithPermit2(
        PaymentRequest calldata req,
        bytes calldata signature,
        ISignatureTransfer.PermitTransferFrom calldata permit,
        bytes calldata permitSignature
    ) external nonReentrant whenNotPaused {
        _useRequest(req, signature);
        _permitTransfer(permit, permitSignature, req.tokenOut, req.recipient, req.amountOut);
        _emitPayment(req.paymentRef, req.recipient, req.tokenOut, req.tokenOut, req.amountOut, req.amountOut, 0);
    }

    /// @notice Pays a signed request with any token, authorized with Permit2 (0.10% fee).
    /// @dev `permit.permitted.token` must be `tokens[0]` and `permit.permitted.amount` is the maximum the
    ///      payer is willing to spend; the leftover is refunded to them.
    function swapAndPayRequestWithPermit2(
        PaymentRequest calldata req,
        bytes calldata signature,
        ISignatureTransfer.PermitTransferFrom calldata permit,
        bytes calldata permitSignature,
        address[] calldata tokens,
        uint24[] calldata fees,
        uint256 deadline
    ) external nonReentrant whenNotPaused returns (uint256 amountIn) {
        _prepareSignedSwap(req, signature, tokens, deadline);
        uint256 amountInMax = permit.permitted.amount;
        _permitTransfer(permit, permitSignature, tokens[0], address(this), amountInMax);

        uint256 fee;
        (amountIn, fee) = _swapAndSettle(req.amountOut, amountInMax, tokens, fees, req.recipient, InputSource.Prefunded);
        _emitPayment(req.paymentRef, req.recipient, tokens[0], req.tokenOut, amountIn, req.amountOut, fee);
    }

    // =====================================================================
    //                               INTERNAL
    // =====================================================================

    /// @dev Common checks of every signed payment with a swap: payer deadline, route ending in the requested token,
    ///      and request validation (signature, expiry, status; single-use requests are marked as paid).
    /// @dev The treasury lives in `EmergencyGuardian` so it can be changed through the timelock.
    function _feeRecipient() internal view override returns (address) {
        return treasury;
    }

    function _prepareSignedSwap(
        PaymentRequest calldata req,
        bytes calldata signature,
        address[] calldata tokens,
        uint256 deadline
    ) private {
        _checkDeadline(deadline);
        if (tokens.length < 2) revert InvalidPath();
        if (tokens[tokens.length - 1] != req.tokenOut) revert TokenMismatch();
        _useRequest(req, signature);
    }

    /// @dev Emits `Payment` with `msg.sender` as the payer. Always called last: the event depends on `amountIn`,
    ///      which is only known after the swap, and every entry point is `nonReentrant`, so no event can be
    ///      interleaved by a reentrant call.
    function _emitPayment(
        bytes32 paymentRef,
        address recipient,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOut,
        uint256 fee
    ) private {
        // forge-lint: disable-next-line(reentrancy-events)
        emit Payment(paymentRef, msg.sender, recipient, tokenIn, tokenOut, amountIn, amountOut, fee);
    }
}
