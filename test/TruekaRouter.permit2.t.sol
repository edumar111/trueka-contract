// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {TruekaErrors} from "../src/base/TruekaErrors.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {ISignatureTransfer} from "../src/interfaces/ISignatureTransfer.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockSwapRouter02, MockQuoterV2} from "./mocks/MockUniswapV3.sol";

/// @notice Tests for payments authorized with Permit2, using the REAL Permit2 bytecode (fixture taken from
///         Arbitrum One) at its canonical address.
contract TruekaRouterPermit2Test is Test {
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

    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    bytes32 constant TOKEN_PERMISSIONS_TYPEHASH = keccak256("TokenPermissions(address token,uint256 amount)");
    bytes32 constant PERMIT_TRANSFER_FROM_TYPEHASH = keccak256(
        "PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)"
    );
    // Permit2 errors
    bytes4 constant INVALID_SIGNER = bytes4(keccak256("InvalidSigner()"));
    bytes4 constant INVALID_NONCE = bytes4(keccak256("InvalidNonce()"));
    bytes4 constant SIGNATURE_EXPIRED = bytes4(keccak256("SignatureExpired(uint256)"));
    bytes4 constant INVALID_AMOUNT = bytes4(keccak256("InvalidAmount(uint256)"));

    uint256 constant RATE = 10 * 1e12; // 1 USDC = 10 ARB

    TruekaRouter trueka;
    MockERC20 arb;
    MockERC20 usdc;
    MockSwapRouter02 mockRouter;

    address treasury = makeAddr("treasury");
    address juan; // pays
    uint256 juanKey;
    address maria; // gets paid
    uint256 mariaKey;
    bytes32 constant ORDER = bytes32("ORD-P2-0001");

    function setUp() public {
        vm.etch(PERMIT2, vm.parseBytes(vm.readFile("test/fixtures/permit2.runtime.hex")));
        (juan, juanKey) = makeAddrAndKey("juan");
        (maria, mariaKey) = makeAddrAndKey("maria");

        arb = new MockERC20("Arbitrum", "ARB", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        mockRouter = new MockSwapRouter02(RATE, 1);
        trueka = new TruekaRouter(
            address(mockRouter),
            address(new MockQuoterV2(mockRouter)),
            treasury,
            address(new MockWETH()),
            PERMIT2,
            address(0)
        );

        arb.mint(juan, 1_000e18);
        usdc.mint(juan, 1_000e6);
        // One-time approval to Permit2 (not to Trueka)
        vm.startPrank(juan);
        arb.approve(PERMIT2, type(uint256).max);
        usdc.approve(PERMIT2, type(uint256).max);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ helpers

    function _order(bytes32 ref, bool singleUse)
        internal
        view
        returns (PaymentRequests.PaymentRequest memory req, bytes memory sig)
    {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: address(usdc),
            amountOut: 5e6,
            paymentRef: ref,
            expiry: vm.getBlockTimestamp() + 15 minutes,
            singleUse: singleUse
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
    }

    function _permit(address token, uint256 amount, uint256 nonce, uint256 deadline, address spender, uint256 key)
        internal
        view
        returns (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory sig)
    {
        permit = ISignatureTransfer.PermitTransferFrom({
            permitted: ISignatureTransfer.TokenPermissions({token: token, amount: amount}),
            nonce: nonce,
            deadline: deadline
        });
        bytes32 structHash = keccak256(
            abi.encode(
                PERMIT_TRANSFER_FROM_TYPEHASH,
                keccak256(abi.encode(TOKEN_PERMISSIONS_TYPEHASH, token, amount)),
                spender,
                nonce,
                deadline
            )
        );
        (bool ok, bytes memory domain) = PERMIT2.staticcall(abi.encodeWithSignature("DOMAIN_SEPARATOR()"));
        require(ok, "DOMAIN_SEPARATOR");
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", abi.decode(domain, (bytes32)), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        sig = abi.encodePacked(r, s, v);
    }

    function _juanPermit(address token, uint256 amount, uint256 nonce)
        internal
        view
        returns (ISignatureTransfer.PermitTransferFrom memory, bytes memory)
    {
        return _permit(token, amount, nonce, vm.getBlockTimestamp() + 10 minutes, address(trueka), juanKey);
    }

    function _route() internal view returns (address[] memory tokens, uint24[] memory fees) {
        tokens = new address[](2);
        tokens[0] = address(arb);
        tokens[1] = address(usdc);
        fees = new uint24[](1);
        fees[0] = 500;
    }

    function _assertNoResidue() internal view {
        assertEq(arb.balanceOf(address(trueka)), 0, "ARB residue");
        assertEq(usdc.balanceOf(address(trueka)), 0, "USDC residue");
        assertEq(arb.allowance(address(trueka), address(mockRouter)), 0, "residual allowance");
    }

    // ------------------------------------------------------------------ same token

    function test_PayRequestWithPermit2_TransfersDirectlyToMerchant() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(usdc), 5e6, 1);

        assertEq(usdc.allowance(juan, address(trueka)), 0, "no approve to Trueka");
        vm.expectEmit(address(trueka));
        emit Payment(ORDER, juan, maria, address(usdc), address(usdc), 5e6, 5e6, 0);
        vm.expectCall(address(usdc), abi.encodeWithSignature("transferFrom(address,address,uint256)", juan, maria, 5e6));
        vm.prank(juan);
        trueka.payRequestWithPermit2(req, sig, permit, psig);

        assertEq(usdc.balanceOf(maria), 5e6, "full amount, no fee");
        assertEq(usdc.balanceOf(juan), 1_000e6 - 5e6);
        assertTrue(trueka.isPaid(maria, ORDER));
        _assertNoResidue();
    }

    // ------------------------------------------------------------------ with conversion

    function test_SwapAndPayRequestWithPermit2_PaysAndRefunds() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(arb), 55e18, 7);
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.expectEmit(address(trueka));
        emit Payment(ORDER, juan, maria, address(arb), address(usdc), 50e18, 5e6, 5_000);
        vm.prank(juan);
        uint256 amountIn = trueka.swapAndPayRequestWithPermit2(req, sig, permit, psig, tokens, fees, block.timestamp);

        assertEq(amountIn, 50e18);
        assertEq(arb.balanceOf(juan), 1_000e18 - 50e18, "only amountIn is charged; the leftover is refunded");
        assertEq(usdc.balanceOf(maria), 5e6 - 5_000, "net");
        assertEq(usdc.balanceOf(treasury), 5_000, "fee");
        assertTrue(trueka.isPaid(maria, ORDER));
        _assertNoResidue();
    }

    function test_SwapAndPayRequestWithPermit2_RevertsWhenPermitBelowQuote() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) =
            _juanPermit(address(arb), 50e18 - 1, 8);
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.prank(juan);
        vm.expectRevert("Too much requested");
        trueka.swapAndPayRequestWithPermit2(req, sig, permit, psig, tokens, fees, block.timestamp);
        assertEq(arb.balanceOf(juan), 1_000e18, "nothing moved");
    }

    function test_SwapAndPayRequestWithPermit2_RevertsOnPermitTokenMismatch() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(usdc), 55e6, 9);
        (address[] memory tokens, uint24[] memory fees) = _route(); // the route starts at ARB

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.PermitTokenMismatch.selector);
        trueka.swapAndPayRequestWithPermit2(req, sig, permit, psig, tokens, fees, block.timestamp);
    }

    // ------------------------------------------------------------------ permit security

    function test_PayRequestWithPermit2_RevertsOnPermitTokenMismatch() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(arb), 5e18, 2);

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.PermitTokenMismatch.selector);
        trueka.payRequestWithPermit2(req, sig, permit, psig);
    }

    function test_AnotherSenderCannotUsePayerPermit() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(usdc), 5e6, 3);

        // Pedro copies Juan's signature (e.g. from the mempool) and tries to use it:
        // Permit2 requires owner = msg.sender
        address pedro = makeAddr("pedro");
        vm.prank(pedro);
        vm.expectRevert(INVALID_SIGNER);
        trueka.payRequestWithPermit2(req, sig, permit, psig);
        assertEq(usdc.balanceOf(juan), 1_000e6, "Juan's funds did not move");
    }

    function test_PermitSignedForAnotherSpenderIsRejected() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) =
            _permit(address(usdc), 5e6, 4, vm.getBlockTimestamp() + 10 minutes, makeAddr("other-contract"), juanKey);

        vm.prank(juan);
        vm.expectRevert(INVALID_SIGNER);
        trueka.payRequestWithPermit2(req, sig, permit, psig);
    }

    function test_PermitNonceCannotBeReused() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(bytes32("SKU-CAFE"), false); // reusable
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(usdc), 5e6, 5);

        vm.startPrank(juan);
        trueka.payRequestWithPermit2(req, sig, permit, psig);
        vm.expectRevert(INVALID_NONCE);
        trueka.payRequestWithPermit2(req, sig, permit, psig);
        vm.stopPrank();
        assertEq(usdc.balanceOf(maria), 5e6, "charged only once");
    }

    function test_ExpiredPermitIsRejected() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        uint256 deadline = vm.getBlockTimestamp() + 60;
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) =
            _permit(address(usdc), 5e6, 6, deadline, address(trueka), juanKey);

        vm.warp(deadline + 1);
        req.expiry = deadline + 1 hours; // the payment request is still valid; only the permit expired
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);

        vm.prank(juan);
        vm.expectRevert(abi.encodeWithSelector(SIGNATURE_EXPIRED, deadline));
        trueka.payRequestWithPermit2(req, sig, permit, psig);
    }

    function test_PermitAmountBelowOrderIsRejected() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(usdc), 4e6, 10);

        vm.prank(juan);
        vm.expectRevert(abi.encodeWithSelector(INVALID_AMOUNT, 4e6));
        trueka.payRequestWithPermit2(req, sig, permit, psig);
    }

    function test_SwapAndPayRequestWithPermit2_RevertsOnZeroPermitAmount() public {
        // The payer's maximum comes from the signed permit: a permit for 0 is rejected before calling Permit2
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _juanPermit(address(arb), 0, 13);
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.ZeroAmount.selector);
        trueka.swapAndPayRequestWithPermit2(req, sig, permit, psig, tokens, fees, block.timestamp);
        assertFalse(trueka.isPaid(maria, ORDER), "the revert undoes the state");
    }

    function test_PaidOrderCannotBePaidAgainWithANewPermit() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(ORDER, true);
        (ISignatureTransfer.PermitTransferFrom memory p1, bytes memory s1) = _juanPermit(address(usdc), 5e6, 11);
        (ISignatureTransfer.PermitTransferFrom memory p2, bytes memory s2) = _juanPermit(address(usdc), 5e6, 12);

        vm.startPrank(juan);
        trueka.payRequestWithPermit2(req, sig, p1, s1);
        vm.expectRevert(TruekaErrors.AlreadyPaid.selector);
        trueka.payRequestWithPermit2(req, sig, p2, s2);
        vm.stopPrank();
    }

    function testFuzz_SwapAndPayRequestWithPermit2_ConservesValue(uint256 amountOut, uint256 slippageBps) public {
        amountOut = bound(amountOut, 1, 90e6);
        slippageBps = bound(slippageBps, 0, 1_000);
        uint256 needed = amountOut * RATE;
        uint256 maxIn = needed + (needed * slippageBps) / 10_000;

        PaymentRequests.PaymentRequest memory req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: address(usdc),
            amountOut: amountOut,
            paymentRef: ORDER,
            expiry: vm.getBlockTimestamp() + 15 minutes,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) =
            _juanPermit(address(arb), maxIn, uint256(keccak256(abi.encode(amountOut, slippageBps))));
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.prank(juan);
        trueka.swapAndPayRequestWithPermit2(req, abi.encodePacked(r, s, v), permit, psig, tokens, fees, block.timestamp);

        assertEq(arb.balanceOf(juan), 1_000e18 - needed);
        assertEq(usdc.balanceOf(maria) + usdc.balanceOf(treasury), amountOut);
        _assertNoResidue();
    }
}
