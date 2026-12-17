// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {TruekaErrors} from "../src/base/TruekaErrors.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockSwapRouter02, MockQuoterV2} from "./mocks/MockUniswapV3.sol";

/// @notice Payer that is a contract without `receive`: it cannot receive the ETH refund.
contract EthRejectingPayer {
    function pay(
        TruekaRouter trueka,
        PaymentRequests.PaymentRequest calldata req,
        bytes calldata sig,
        address[] calldata tokens,
        uint24[] calldata fees
    ) external payable {
        trueka.swapETHAndPayRequest{value: msg.value}(req, sig, tokens, fees, block.timestamp);
    }
}

/// @notice Unit tests for payments with native ETH.
contract TruekaRouterEthTest is Test {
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

    address constant NATIVE_ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    // Mock exchange rate: 1 USDC = 0.0005 ETH  ->  amountIn(wei) = amountOut(USDC, 6 dec) * 5e8
    uint256 constant RATE = 5e8;

    TruekaRouter trueka;
    MockWETH weth;
    MockERC20 usdc;
    MockSwapRouter02 mockRouter;

    address treasury = makeAddr("treasury");
    address juan = makeAddr("juan");
    address maria;
    uint256 mariaKey;
    bytes32 constant ORDER = bytes32("ORD-ETH-0001");

    function setUp() public {
        (maria, mariaKey) = makeAddrAndKey("maria");
        weth = new MockWETH();
        usdc = new MockERC20("USD Coin", "USDC", 6);
        mockRouter = new MockSwapRouter02(RATE, 1);
        trueka = new TruekaRouter(
            address(mockRouter),
            address(new MockQuoterV2(mockRouter)),
            treasury,
            address(weth),
            0x000000000022D473030F116dDEE9F6B43aC78BA3,
            address(0)
        );
        vm.deal(juan, 100 ether);
    }

    function _route() internal view returns (address[] memory tokens, uint24[] memory fees) {
        tokens = new address[](2);
        tokens[0] = address(weth);
        tokens[1] = address(usdc);
        fees = new uint24[](1);
        fees[0] = 500;
    }

    function _signedOrder(uint256 amountOut)
        internal
        view
        returns (PaymentRequests.PaymentRequest memory req, bytes memory sig)
    {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: address(usdc),
            amountOut: amountOut,
            paymentRef: ORDER,
            expiry: vm.getBlockTimestamp() + 15 minutes,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
    }

    function _assertNoResidue() internal view {
        assertEq(address(trueka).balance, 0, "ETH residue");
        assertEq(weth.balanceOf(address(trueka)), 0, "WETH residue");
        assertEq(usdc.balanceOf(address(trueka)), 0, "USDC residue");
        assertEq(weth.allowance(address(trueka), address(mockRouter)), 0, "residual allowance");
    }

    // ------------------------------------------------------------------ signed payment request

    function test_SwapETHAndPayRequest_PaysChargesFeeAndRefundsEth() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        (address[] memory tokens, uint24[] memory fees) = _route();
        uint256 needed = 5e6 * RATE; // 0.0025 ETH
        uint256 juanBefore = juan.balance;

        vm.expectEmit(address(trueka));
        emit Payment(ORDER, juan, maria, NATIVE_ETH, address(usdc), needed, 5e6, 5_000);
        vm.prank(juan);
        uint256 amountIn = trueka.swapETHAndPayRequest{value: 0.003 ether}(req, sig, tokens, fees, block.timestamp);

        assertEq(amountIn, needed);
        assertEq(juanBefore - juan.balance, needed, "exactly amountIn is charged; the rest is refunded in ETH");
        assertEq(usdc.balanceOf(maria), 5e6 - 5_000, "net to merchant");
        assertEq(usdc.balanceOf(treasury), 5_000, "fee");
        assertTrue(trueka.isPaid(maria, ORDER));
        _assertNoResidue();
    }

    function test_SwapETHAndPayRequest_ExactValueHasNoRefund() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        (address[] memory tokens, uint24[] memory fees) = _route();
        uint256 juanBefore = juan.balance;

        vm.prank(juan);
        trueka.swapETHAndPayRequest{value: 5e6 * RATE}(req, sig, tokens, fees, block.timestamp);

        assertEq(juanBefore - juan.balance, 5e6 * RATE);
        _assertNoResidue();
    }

    function test_SwapETHAndPayRequest_RevertsOnSecondPayment() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.startPrank(juan);
        trueka.swapETHAndPayRequest{value: 0.003 ether}(req, sig, tokens, fees, block.timestamp);
        vm.expectRevert(TruekaErrors.AlreadyPaid.selector);
        trueka.swapETHAndPayRequest{value: 0.003 ether}(req, sig, tokens, fees, block.timestamp);
        vm.stopPrank();
    }

    function test_SwapETHAndPayRequest_RevertsWhenPathDoesNotStartWithWeth() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        MockERC20 arb = new MockERC20("Arbitrum", "ARB", 18);
        address[] memory tokens = new address[](2);
        tokens[0] = address(arb);
        tokens[1] = address(usdc);
        uint24[] memory fees = new uint24[](1);
        fees[0] = 500;

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidPath.selector);
        trueka.swapETHAndPayRequest{value: 0.003 ether}(req, sig, tokens, fees, block.timestamp);
        assertFalse(trueka.isPaid(maria, ORDER), "the revert undoes the state");
    }

    function test_SwapETHAndPayRequest_RevertsOnZeroValue() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        (address[] memory tokens, uint24[] memory fees) = _route();
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.ZeroAmount.selector);
        trueka.swapETHAndPayRequest(req, sig, tokens, fees, block.timestamp);
    }

    function test_SwapETHAndPayRequest_RevertsOnTokenMismatch() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        address[] memory tokens = new address[](2);
        tokens[0] = address(weth);
        tokens[1] = address(new MockERC20("Other", "OTH", 6));
        uint24[] memory fees = new uint24[](1);
        fees[0] = 500;
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.TokenMismatch.selector);
        trueka.swapETHAndPayRequest{value: 0.003 ether}(req, sig, tokens, fees, block.timestamp);
    }

    function test_SwapETHAndPayRequest_RevertsWhenValueBelowQuote_KeepsEth() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        (address[] memory tokens, uint24[] memory fees) = _route();
        uint256 juanBefore = juan.balance;

        vm.prank(juan);
        vm.expectRevert("Too much requested");
        trueka.swapETHAndPayRequest{value: 5e6 * RATE - 1}(req, sig, tokens, fees, block.timestamp);
        assertEq(juan.balance, juanBefore, "ETH does not leave if the payment reverts");
    }

    function test_SwapETHAndPayRequest_RevertsWhenSignatureInvalid() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        req.amountOut = 1;
        (address[] memory tokens, uint24[] memory fees) = _route();
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidSignature.selector);
        trueka.swapETHAndPayRequest{value: 0.003 ether}(req, sig, tokens, fees, block.timestamp);
    }

    // ------------------------------------------------------------------ validations and value conservation

    function test_SwapETHAndPayRequest_RevertsOnZeroRecipient() public {
        (PaymentRequests.PaymentRequest memory req,) = _signedOrder(5e6);
        req.recipient = address(0);
        (address[] memory tokens, uint24[] memory fees) = _route();
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        trueka.swapETHAndPayRequest{value: 0.01 ether}(req, hex"", tokens, fees, block.timestamp);
    }

    function test_SwapETHAndPayRequest_RevertsWhenRefundCannotBeDelivered() public {
        EthRejectingPayer payer = new EthRejectingPayer();
        vm.deal(address(payer), 1 ether);
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(5e6);
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.expectRevert(TruekaErrors.EthTransferFailed.selector);
        payer.pay{value: 0.01 ether}(trueka, req, sig, tokens, fees);
        assertEq(usdc.balanceOf(maria), 0, "everything reverts");
        assertFalse(trueka.isPaid(maria, ORDER), "the order stays pending");
    }

    function testFuzz_SwapETHAndPayRequest_ConservesValue(uint256 amountOut, uint256 slippageBps) public {
        amountOut = bound(amountOut, 1, 50_000e6);
        slippageBps = bound(slippageBps, 0, 5_000);
        uint256 needed = amountOut * RATE;
        uint256 value = needed + (needed * slippageBps) / 10_000;
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(amountOut);
        (address[] memory tokens, uint24[] memory fees) = _route();
        uint256 juanBefore = juan.balance;

        vm.prank(juan);
        trueka.swapETHAndPayRequest{value: value}(req, sig, tokens, fees, block.timestamp);

        assertEq(juanBefore - juan.balance, needed);
        assertEq(usdc.balanceOf(maria) + usdc.balanceOf(treasury), amountOut);
        _assertNoResidue();
    }

    // ------------------------------------------------------------------ receive

    function test_Receive_RejectsEthFromAnyoneButWeth() public {
        vm.prank(juan);
        (bool ok, bytes memory data) = address(trueka).call{value: 1 ether}("");
        assertFalse(ok);
        assertEq(bytes4(data), TruekaErrors.UnexpectedEth.selector);
        assertEq(address(trueka).balance, 0);
    }
}
