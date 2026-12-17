// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {TruekaErrors} from "../src/base/TruekaErrors.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockSwapRouter02, MockQuoterV2} from "./mocks/MockUniswapV3.sol";
import {MockWETH} from "./mocks/MockWETH.sol";

/// @notice Deterministic unit tests (no network) with a mock V3 router, quoter and tokens.
///         They cover the settlement logic (fee, refund, path, validations) through
///         signed payment requests, which are the only way to pay.
contract TruekaRouterTest is Test {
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

    TruekaRouter trueka;
    MockSwapRouter02 mockRouter;
    MockQuoterV2 mockQuoter;
    MockERC20 arb; // 18 decimals
    MockWETH weth; // 18 decimals (intermediate hop and the contract's WETH)
    MockERC20 usdc; // 6 decimals

    address treasury = makeAddr("treasury");
    address juan = makeAddr("juan"); // pays
    address maria; // gets paid and signs
    uint256 mariaKey;

    bytes32 constant REF = bytes32("ORD-0001");
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint24 constant FEE_005 = 500;
    // Mock exchange rate: 1 USDC = 10 ARB  ->  amountIn(ARB) = amountOut(USDC) * 10 * 1e12
    uint256 constant RATE = 10 * 1e12;

    function setUp() public {
        (maria, mariaKey) = makeAddrAndKey("maria");
        arb = new MockERC20("Arbitrum", "ARB", 18);
        weth = new MockWETH();
        usdc = new MockERC20("USD Coin", "USDC", 6);
        mockRouter = new MockSwapRouter02(RATE, 1);
        mockQuoter = new MockQuoterV2(mockRouter);
        trueka =
            new TruekaRouter(address(mockRouter), address(mockQuoter), treasury, address(weth), PERMIT2, address(0));

        arb.mint(juan, 1_000_000e18);
        usdc.mint(juan, 1_000_000e6);
        vm.startPrank(juan);
        arb.approve(address(trueka), type(uint256).max);
        usdc.approve(address(trueka), type(uint256).max);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ helpers

    function _tokens() internal view returns (address[] memory tokens) {
        tokens = new address[](2);
        tokens[0] = address(arb);
        tokens[1] = address(usdc);
    }

    function _fees() internal pure returns (uint24[] memory fees) {
        fees = new uint24[](1);
        fees[0] = FEE_005;
    }

    /// @dev Maria's payment request for `amountOut` USDC, signed by her.
    function _order(uint256 amountOut)
        internal
        view
        returns (PaymentRequests.PaymentRequest memory req, bytes memory sig)
    {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: address(usdc),
            amountOut: amountOut,
            paymentRef: REF,
            expiry: vm.getBlockTimestamp() + 1 days,
            singleUse: true
        });
        sig = _sign(req);
    }

    function _sign(PaymentRequests.PaymentRequest memory req) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        return abi.encodePacked(r, s, v);
    }

    /// @dev Juan pays a signed payment request of `amountOut` USDC with ARB.
    function _pay(uint256 amountOut, uint256 amountInMax, address[] memory tokens, uint24[] memory fees)
        internal
        returns (uint256)
    {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(amountOut);
        vm.prank(juan);
        return trueka.swapAndPayRequest(req, sig, amountInMax, tokens, fees, block.timestamp);
    }

    /// @dev Signs the payment request and then expects the payment to revert with `revertData` (the signature is
    ///      computed before `expectRevert`, which only applies to the next call).
    function _payExpectRevert(
        bytes memory revertData,
        uint256 amountOut,
        uint256 amountInMax,
        address[] memory tokens,
        uint24[] memory fees
    ) internal {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(amountOut);
        vm.prank(juan);
        vm.expectRevert(revertData);
        trueka.swapAndPayRequest(req, sig, amountInMax, tokens, fees, block.timestamp);
    }

    function _assertNoResidue() internal view {
        assertEq(arb.balanceOf(address(trueka)), 0, "ARB residue");
        assertEq(usdc.balanceOf(address(trueka)), 0, "USDC residue");
        assertEq(arb.allowance(address(trueka), address(mockRouter)), 0, "residual allowance");
    }

    // ------------------------------------------------------------------ constructor

    function test_Constructor_SetsImmutables() public view {
        assertEq(address(trueka.swapRouter()), address(mockRouter));
        assertEq(address(trueka.quoter()), address(mockQuoter));
        assertEq(trueka.treasury(), treasury);
        assertEq(address(trueka.weth()), address(weth));
        assertEq(address(trueka.permit2()), PERMIT2);
        assertEq(trueka.PAY_FEE_BPS(), 10);
        assertEq(trueka.BPS_DENOMINATOR(), 10_000);
    }

    function test_Constructor_RevertsOnZeroRouter() public {
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        new TruekaRouter(address(0), address(mockQuoter), treasury, address(weth), PERMIT2, address(0));
    }

    function test_Constructor_RevertsOnZeroQuoter() public {
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        new TruekaRouter(address(mockRouter), address(0), treasury, address(weth), PERMIT2, address(0));
    }

    function test_Constructor_RevertsOnZeroTreasury() public {
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        new TruekaRouter(address(mockRouter), address(mockQuoter), address(0), address(weth), PERMIT2, address(0));
    }

    function test_Constructor_RevertsOnZeroWeth() public {
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        new TruekaRouter(address(mockRouter), address(mockQuoter), treasury, address(0), PERMIT2, address(0));
    }

    function test_Constructor_RevertsOnZeroPermit2() public {
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        new TruekaRouter(address(mockRouter), address(mockQuoter), treasury, address(weth), address(0), address(0));
    }

    // ------------------------------------------------------------------ settlement with swap

    function test_Swap_PaysRecipientChargesFeeAndRefunds() public {
        uint256 amountOut = 5e6; // 5 USDC coffee
        uint256 expectedIn = 50e18; // 50 ARB
        uint256 amountInMax = 55e18; // +10% margin
        uint256 expectedFee = 5_000; // 0.10% of 5 USDC = 0.005 USDC

        uint256 juanArbBefore = arb.balanceOf(juan);
        uint256 amountIn = _pay(amountOut, amountInMax, _tokens(), _fees());

        assertEq(amountIn, expectedIn, "amountIn");
        assertEq(arb.balanceOf(juan), juanArbBefore - expectedIn, "juan only pays what is used");
        assertEq(usdc.balanceOf(maria), amountOut - expectedFee, "net to maria");
        assertEq(usdc.balanceOf(treasury), expectedFee, "fee to treasury");
        _assertNoResidue();
    }

    function test_Swap_ExactInputMaxHasNoRefund() public {
        uint256 juanArbBefore = arb.balanceOf(juan);
        _pay(5e6, 50e18, _tokens(), _fees());
        assertEq(arb.balanceOf(juan), juanArbBefore - 50e18);
        _assertNoResidue();
    }

    function test_Swap_EmitsPayment() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(5e6);
        vm.expectEmit(address(trueka));
        emit Payment(REF, juan, maria, address(arb), address(usdc), 50e18, 5e6, 5_000);
        vm.prank(juan);
        trueka.swapAndPayRequest(req, sig, 55e18, _tokens(), _fees(), block.timestamp);
    }

    function test_Swap_TinyAmountHasZeroFee() public {
        // 999 units (0.000999 USDC): the fee rounds down to 0
        _pay(999, 1e18, _tokens(), _fees());
        assertEq(usdc.balanceOf(maria), 999);
        assertEq(usdc.balanceOf(treasury), 0);
        _assertNoResidue();
    }

    function test_Swap_EncodesSingleHopPathReversed() public {
        _pay(5e6, 55e18, _tokens(), _fees());
        assertEq(mockRouter.lastPath(), abi.encodePacked(address(usdc), FEE_005, address(arb)));
    }

    function test_Swap_EncodesMultiHopPathReversed() public {
        address[] memory tokens = new address[](3);
        tokens[0] = address(arb);
        tokens[1] = address(weth);
        tokens[2] = address(usdc);
        uint24[] memory fees = new uint24[](2);
        fees[0] = 3000; // ARB -> WETH
        fees[1] = 500; // WETH -> USDC

        _pay(5e6, 55e18, tokens, fees);

        assertEq(
            mockRouter.lastPath(),
            abi.encodePacked(address(usdc), uint24(500), address(weth), uint24(3000), address(arb)),
            "reversed path"
        );
        assertEq(usdc.balanceOf(maria), 5e6 - 5_000);
        _assertNoResidue();
    }

    function test_Swap_RevertsOnZeroRecipient() public {
        (PaymentRequests.PaymentRequest memory req,) = _order(5e6);
        req.recipient = address(0);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        trueka.swapAndPayRequest(req, hex"", 55e18, _tokens(), _fees(), block.timestamp);
    }

    function test_Swap_RevertsOnZeroAmountOut() public {
        (PaymentRequests.PaymentRequest memory req,) = _order(0);
        bytes memory sig = _sign(req);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.ZeroAmount.selector);
        trueka.swapAndPayRequest(req, sig, 55e18, _tokens(), _fees(), block.timestamp);
    }

    function test_Swap_RevertsOnZeroAmountInMax() public {
        _payExpectRevert(abi.encodeWithSelector(TruekaErrors.ZeroAmount.selector), 5e6, 0, _tokens(), _fees());
    }

    function test_Swap_RevertsOnShortPath() public {
        address[] memory tokens = new address[](1);
        tokens[0] = address(arb);
        _payExpectRevert(abi.encodeWithSelector(TruekaErrors.InvalidPath.selector), 5e6, 55e18, tokens, new uint24[](0));
    }

    function test_Swap_RevertsOnFeesLengthMismatch() public {
        uint24[] memory fees = new uint24[](2);
        fees[0] = 500;
        fees[1] = 500;
        _payExpectRevert(abi.encodeWithSelector(TruekaErrors.InvalidPath.selector), 5e6, 55e18, _tokens(), fees);
    }

    function test_Swap_RevertsOnSameToken() public {
        address[] memory tokens = new address[](2);
        tokens[0] = address(usdc);
        tokens[1] = address(usdc);
        _payExpectRevert(abi.encodeWithSelector(TruekaErrors.InvalidPath.selector), 5e6, 5e6, tokens, _fees());
    }

    function test_Swap_RevertsWhenInputExceedsMax() public {
        _payExpectRevert(
            abi.encodeWithSignature("Error(string)", "Too much requested"), 5e6, 50e18 - 1, _tokens(), _fees()
        );
    }

    function test_Swap_RevertsWhenExpired() public {
        vm.warp(1_000_000);
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(5e6);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.Expired.selector);
        trueka.swapAndPayRequest(req, sig, 55e18, _tokens(), _fees(), block.timestamp - 1);
    }

    function test_Swap_RevertsWithoutAllowance() public {
        address pedro = makeAddr("pedro");
        arb.mint(pedro, 100e18);
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(5e6);
        vm.prank(pedro);
        vm.expectRevert();
        trueka.swapAndPayRequest(req, sig, 55e18, _tokens(), _fees(), block.timestamp);
    }

    function testFuzz_Swap_ConservesValue(uint256 amountOut, uint256 slippageBps) public {
        amountOut = bound(amountOut, 1, 50_000e6);
        slippageBps = bound(slippageBps, 0, 5_000);
        uint256 needed = amountOut * RATE;
        uint256 amountInMax = needed + (needed * slippageBps) / 10_000;

        uint256 juanArbBefore = arb.balanceOf(juan);
        uint256 amountIn = _pay(amountOut, amountInMax, _tokens(), _fees());

        uint256 fee = (amountOut * 10) / 10_000;
        assertEq(amountIn, needed);
        assertEq(arb.balanceOf(juan), juanArbBefore - needed);
        assertEq(usdc.balanceOf(maria) + usdc.balanceOf(treasury), amountOut);
        assertEq(usdc.balanceOf(treasury), fee);
        _assertNoResidue();
    }

    // ------------------------------------------------------------------ payment without swap (payRequest)

    function test_PayRequest_TransfersFullAmountWithoutFee() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(5e6);
        vm.expectEmit(address(trueka));
        emit Payment(REF, juan, maria, address(usdc), address(usdc), 5e6, 5e6, 0);
        vm.prank(juan);
        trueka.payRequest(req, sig);

        assertEq(usdc.balanceOf(maria), 5e6);
        assertEq(usdc.balanceOf(treasury), 0);
        _assertNoResidue();
    }

    function test_PayRequest_RevertsOnZeroToken() public {
        (PaymentRequests.PaymentRequest memory req,) = _order(5e6);
        req.tokenOut = address(0);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        trueka.payRequest(req, hex"");
    }

    // ------------------------------------------------------------------ quote

    function test_Quote_MatchesExecution() public {
        (uint256 quotedIn, uint256 fee, uint256 net) = trueka.quoteSwapAndPay(5e6, _tokens(), _fees());
        assertEq(quotedIn, 50e18);
        assertEq(fee, 5_000);
        assertEq(net, 5e6 - 5_000);

        uint256 amountIn = _pay(5e6, quotedIn, _tokens(), _fees());
        assertEq(amountIn, quotedIn);
        assertEq(usdc.balanceOf(maria), net);
    }

    function test_Quote_RevertsOnInvalidInput() public {
        vm.expectRevert(TruekaErrors.ZeroAmount.selector);
        trueka.quoteSwapAndPay(0, _tokens(), _fees());

        address[] memory same = new address[](2);
        same[0] = address(usdc);
        same[1] = address(usdc);
        vm.expectRevert(TruekaErrors.InvalidPath.selector);
        trueka.quoteSwapAndPay(5e6, same, _fees());

        vm.expectRevert(TruekaErrors.InvalidPath.selector);
        trueka.quoteSwapAndPay(5e6, _tokens(), new uint24[](0));
    }
}
