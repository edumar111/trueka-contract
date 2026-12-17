// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {TruekaErrors} from "../src/base/TruekaErrors.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {ISignatureTransfer} from "../src/interfaces/ISignatureTransfer.sol";

/// @notice Integration tests on an Arbitrum One fork with the real Uniswap V3 pools.
/// @dev RPC configurable with ARBITRUM_RPC_URL (defaults to the public RPC).
///      Optional fixed block with ARBITRUM_FORK_BLOCK (requires an RPC with historical state).
contract TruekaRouterForkTest is Test {
    address constant SWAP_ROUTER_02 = 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45;
    address constant QUOTER_V2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831; // native USDC (Circle)
    address constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address constant ARB = 0x912CE59144191C1204E64559FE8253a0e49E6548;

    uint256 constant SLIPPAGE_BPS = 100; // 1% margin over the quote

    TruekaRouter trueka;
    address treasury = makeAddr("treasury");
    address juan;
    uint256 juanKey;
    address maria;
    uint256 mariaKey;

    function setUp() public {
        (maria, mariaKey) = makeAddrAndKey("maria");
        (juan, juanKey) = makeAddrAndKey("juan");
        string memory rpc = vm.envOr("ARBITRUM_RPC_URL", string("https://arb1.arbitrum.io/rpc"));
        uint256 forkBlock = vm.envOr("ARBITRUM_FORK_BLOCK", uint256(0));
        if (forkBlock == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, forkBlock);

        trueka = new TruekaRouter(SWAP_ROUTER_02, QUOTER_V2, treasury, WETH, PERMIT2, address(0));
    }

    function _route2(address a, uint24 fee, address b) internal pure returns (address[] memory t, uint24[] memory f) {
        t = new address[](2);
        t[0] = a;
        t[1] = b;
        f = new uint24[](1);
        f[0] = fee;
    }

    /// @dev Maria's payment request for `amountOut` of `tokenOut`, signed by her.
    function _request(address tokenOut, uint256 amountOut, bytes32 ref)
        internal
        view
        returns (PaymentRequests.PaymentRequest memory req, bytes memory sig)
    {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: tokenOut,
            amountOut: amountOut,
            paymentRef: ref,
            expiry: block.timestamp + 15 minutes,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
    }

    function _pay(address[] memory tokens, uint24[] memory fees, uint256 amountOut) internal {
        address tokenIn = tokens[0];
        address tokenOut = tokens[tokens.length - 1];

        (uint256 quotedIn, uint256 fee, uint256 net) = trueka.quoteSwapAndPay(amountOut, tokens, fees);
        uint256 amountInMax = quotedIn + (quotedIn * SLIPPAGE_BPS) / 10_000;

        deal(tokenIn, juan, amountInMax);
        uint256 recipientBefore = IERC20(tokenOut).balanceOf(maria);
        uint256 treasuryBefore = IERC20(tokenOut).balanceOf(treasury);
        // On mainnet, Foundry's default deployer address already holds balances of some
        // tokens (e.g. USDT): balance differences are compared, not absolute balances.
        uint256 truekaInBefore = IERC20(tokenIn).balanceOf(address(trueka));
        uint256 truekaOutBefore = IERC20(tokenOut).balanceOf(address(trueka));

        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _request(tokenOut, amountOut, bytes32("FORK"));
        vm.startPrank(juan);
        IERC20(tokenIn).approve(address(trueka), amountInMax);
        uint256 amountIn = trueka.swapAndPayRequest(req, sig, amountInMax, tokens, fees, block.timestamp);
        vm.stopPrank();

        assertEq(amountIn, quotedIn, "amountIn = quote");
        assertEq(IERC20(tokenIn).balanceOf(juan), amountInMax - amountIn, "leftover refunded");
        assertEq(IERC20(tokenOut).balanceOf(maria) - recipientBefore, net, "net to maria");
        assertEq(IERC20(tokenOut).balanceOf(treasury) - treasuryBefore, fee, "fee");
        assertEq(IERC20(tokenIn).balanceOf(address(trueka)), truekaInBefore, "tokenIn residue");
        assertEq(IERC20(tokenOut).balanceOf(address(trueka)), truekaOutBefore, "tokenOut residue");
        assertEq(IERC20(tokenIn).allowance(address(trueka), SWAP_ROUTER_02), 0, "residual allowance");
    }

    function testFork_WethToUsdc() public {
        (address[] memory t, uint24[] memory f) = _route2(WETH, 500, USDC);
        _pay(t, f, 20e6);
    }

    function testFork_WethToUsdc_LargePayment() public {
        (address[] memory t, uint24[] memory f) = _route2(WETH, 500, USDC);
        _pay(t, f, 1_000e6);
    }

    function testFork_ArbToUsdc() public {
        (address[] memory t, uint24[] memory f) = _route2(ARB, 500, USDC);
        _pay(t, f, 5e6);
    }

    function testFork_ArbToWethToUsdc_MultiHop() public {
        address[] memory t = new address[](3);
        t[0] = ARB;
        t[1] = WETH;
        t[2] = USDC;
        uint24[] memory f = new uint24[](2);
        f[0] = 500;
        f[1] = 500;
        _pay(t, f, 50e6);
    }

    function testFork_UsdtToUsdc_Stablecoins() public {
        (address[] memory t, uint24[] memory f) = _route2(USDT, 100, USDC);
        _pay(t, f, 100e6);
    }

    function testFork_RevertsWhenMaxBelowQuote() public {
        (address[] memory t, uint24[] memory f) = _route2(WETH, 500, USDC);
        (uint256 quotedIn,,) = trueka.quoteSwapAndPay(20e6, t, f);

        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _request(USDC, 20e6, bytes32("FORK"));
        deal(WETH, juan, quotedIn);
        vm.startPrank(juan);
        IERC20(WETH).approve(address(trueka), quotedIn);
        vm.expectRevert(); // SwapRouter02 reverts with "STF" / "Too much requested" depending on the route
        trueka.swapAndPayRequest(req, sig, quotedIn - 1, t, f, block.timestamp);
        vm.stopPrank();
    }

    function testFork_SignedOrder_PaidOnceWithWeth() public {
        PaymentRequests.PaymentRequest memory req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: USDC,
            amountOut: 25e6,
            paymentRef: bytes32("ORD-2026-0001"),
            expiry: block.timestamp + 15 minutes,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        bytes memory sig = abi.encodePacked(r, s, v);

        (address[] memory t, uint24[] memory f) = _route2(WETH, 500, USDC);
        (uint256 quotedIn, uint256 fee, uint256 net) = trueka.quoteSwapAndPay(req.amountOut, t, f);
        uint256 amountInMax = quotedIn + (quotedIn * SLIPPAGE_BPS) / 10_000;

        deal(WETH, juan, amountInMax * 2);
        uint256 mariaBefore = IERC20(USDC).balanceOf(maria);

        vm.startPrank(juan);
        IERC20(WETH).approve(address(trueka), amountInMax * 2);
        trueka.swapAndPayRequest(req, sig, amountInMax, t, f, block.timestamp);

        assertTrue(trueka.isPaid(maria, req.paymentRef), "order paid");
        assertEq(IERC20(USDC).balanceOf(maria) - mariaBefore, net, "net to maria");
        assertEq(IERC20(USDC).balanceOf(treasury), fee, "fee");

        vm.expectRevert(TruekaErrors.AlreadyPaid.selector);
        trueka.swapAndPayRequest(req, sig, amountInMax, t, f, block.timestamp);
        vm.stopPrank();
    }

    function testFork_SignedOrder_PaidWithNativeEth() public {
        PaymentRequests.PaymentRequest memory req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: USDC,
            amountOut: 40e6,
            paymentRef: bytes32("ORD-ETH-FORK"),
            expiry: block.timestamp + 15 minutes,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        (address[] memory t, uint24[] memory f) = _route2(WETH, 500, USDC);
        (uint256 quotedIn, uint256 fee, uint256 net) = trueka.quoteSwapAndPay(req.amountOut, t, f);
        uint256 maxIn = quotedIn + (quotedIn * SLIPPAGE_BPS) / 10_000;

        vm.deal(juan, 1 ether);
        uint256 mariaBefore = IERC20(USDC).balanceOf(maria);
        uint256 treasuryBefore = IERC20(USDC).balanceOf(treasury);
        uint256 truekaEthBefore = address(trueka).balance;

        vm.prank(juan);
        uint256 amountIn =
            trueka.swapETHAndPayRequest{value: maxIn}(req, abi.encodePacked(r, s, v), t, f, block.timestamp);

        assertEq(amountIn, quotedIn, "amountIn = quote");
        assertEq(1 ether - juan.balance, amountIn, "only amountIn is spent; the leftover is refunded in ETH");
        assertEq(IERC20(USDC).balanceOf(maria) - mariaBefore, net, "net to merchant");
        assertEq(IERC20(USDC).balanceOf(treasury) - treasuryBefore, fee, "fee");
        assertTrue(trueka.isPaid(maria, req.paymentRef));
        assertEq(address(trueka).balance, truekaEthBefore, "no ETH residue");
        assertEq(IERC20(WETH).allowance(address(trueka), SWAP_ROUTER_02), 0, "residual allowance");
    }

    function testFork_SignedOrder_EthToArb() public {
        (address[] memory t, uint24[] memory f) = _route2(WETH, 500, ARB);
        (uint256 quotedIn,, uint256 net) = trueka.quoteSwapAndPay(100e18, t, f);
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _request(ARB, 100e18, bytes32("ORD-ARB"));

        vm.deal(juan, 1 ether);
        uint256 mariaBefore = IERC20(ARB).balanceOf(maria);
        vm.prank(juan);
        trueka.swapETHAndPayRequest{value: quotedIn * 2}(req, sig, t, f, block.timestamp);

        assertEq(IERC20(ARB).balanceOf(maria) - mariaBefore, net);
        assertEq(1 ether - juan.balance, quotedIn, "refunds the excess sent");
    }

    // ------------------------------------------------------------------ real Permit2 on Arbitrum

    function _signedOrder(bytes32 ref, uint256 amountOut)
        internal
        view
        returns (PaymentRequests.PaymentRequest memory req, bytes memory sig)
    {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: USDC,
            amountOut: amountOut,
            paymentRef: ref,
            expiry: block.timestamp + 15 minutes,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
    }

    function _permit(address token, uint256 amount, uint256 nonce)
        internal
        view
        returns (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory sig)
    {
        permit = ISignatureTransfer.PermitTransferFrom({
            permitted: ISignatureTransfer.TokenPermissions({token: token, amount: amount}),
            nonce: nonce,
            deadline: block.timestamp + 10 minutes
        });
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)"
                ),
                keccak256(abi.encode(keccak256("TokenPermissions(address token,uint256 amount)"), token, amount)),
                address(trueka),
                nonce,
                permit.deadline
            )
        );
        (, bytes memory domain) = PERMIT2.staticcall(abi.encodeWithSignature("DOMAIN_SEPARATOR()"));
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(juanKey, keccak256(abi.encodePacked("\x19\x01", abi.decode(domain, (bytes32)), structHash)));
        sig = abi.encodePacked(r, s, v);
    }

    function testFork_Permit2_PayUsdcDirect() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(bytes32("ORD-P2-USDC"), 30e6);
        deal(USDC, juan, 30e6);
        vm.prank(juan);
        IERC20(USDC).approve(PERMIT2, type(uint256).max); // one-time approval to Permit2

        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _permit(USDC, 30e6, 1);
        uint256 mariaBefore = IERC20(USDC).balanceOf(maria);
        vm.prank(juan);
        trueka.payRequestWithPermit2(req, sig, permit, psig);

        assertEq(IERC20(USDC).balanceOf(maria) - mariaBefore, 30e6, "full amount");
        assertEq(IERC20(USDC).balanceOf(juan), 0);
        assertEq(IERC20(USDC).allowance(juan, address(trueka)), 0, "there was never an approve to Trueka");
        assertTrue(trueka.isPaid(maria, req.paymentRef));
    }

    function testFork_Permit2_PayWithArbConversion() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _signedOrder(bytes32("ORD-P2-ARB"), 5e6);
        (address[] memory t, uint24[] memory f) = _route2(ARB, 500, USDC);
        (uint256 quotedIn, uint256 fee, uint256 net) = trueka.quoteSwapAndPay(req.amountOut, t, f);
        uint256 maxIn = quotedIn + (quotedIn * SLIPPAGE_BPS) / 10_000;

        deal(ARB, juan, maxIn);
        vm.prank(juan);
        IERC20(ARB).approve(PERMIT2, type(uint256).max);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _permit(ARB, maxIn, 2);

        uint256 mariaBefore = IERC20(USDC).balanceOf(maria);
        uint256 treasuryBefore = IERC20(USDC).balanceOf(treasury);
        vm.prank(juan);
        uint256 amountIn = trueka.swapAndPayRequestWithPermit2(req, sig, permit, psig, t, f, block.timestamp);

        assertEq(amountIn, quotedIn);
        assertEq(IERC20(ARB).balanceOf(juan), maxIn - amountIn, "leftover refunded");
        assertEq(IERC20(USDC).balanceOf(maria) - mariaBefore, net);
        assertEq(IERC20(USDC).balanceOf(treasury) - treasuryBefore, fee);
        assertEq(IERC20(ARB).allowance(address(trueka), SWAP_ROUTER_02), 0, "residual allowance");
    }
}

