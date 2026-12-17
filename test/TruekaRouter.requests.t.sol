// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {TruekaErrors} from "../src/base/TruekaErrors.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockSwapRouter02, MockQuoterV2} from "./mocks/MockUniswapV3.sol";
import {MockERC1271Wallet} from "./mocks/MockERC1271Wallet.sol";
import {MockWETH} from "./mocks/MockWETH.sol";

/// @notice Unit tests for merchant-signed payment requests (EIP-712), unique ID and expiry.
contract TruekaRouterRequestsTest is Test {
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
    event PaymentRequestCancelled(bytes32 indexed paymentId, address indexed recipient, bytes32 indexed paymentRef);

    TruekaRouter trueka;
    MockSwapRouter02 mockRouter;
    MockQuoterV2 mockQuoter;
    MockERC20 arb; // 18 decimals
    MockERC20 usdc; // 6 decimals

    address treasury = makeAddr("treasury");
    address juan = makeAddr("juan"); // pays
    address maria; // merchant (gets paid and signs)
    uint256 mariaKey;

    bytes32 constant ORDER = bytes32("ORD-2026-0001");
    bytes32 constant SKU = bytes32("SKU-CAFE");
    uint256 constant RATE = 10 * 1e12; // 1 USDC = 10 ARB

    function setUp() public {
        (maria, mariaKey) = makeAddrAndKey("maria");
        arb = new MockERC20("Arbitrum", "ARB", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        mockRouter = new MockSwapRouter02(RATE, 1);
        mockQuoter = new MockQuoterV2(mockRouter);
        trueka = new TruekaRouter(
            address(mockRouter),
            address(mockQuoter),
            treasury,
            address(new MockWETH()),
            0x000000000022D473030F116dDEE9F6B43aC78BA3,
            address(0)
        );

        arb.mint(juan, 1_000_000e18);
        usdc.mint(juan, 1_000_000e6);
        vm.startPrank(juan);
        arb.approve(address(trueka), type(uint256).max);
        usdc.approve(address(trueka), type(uint256).max);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ helpers

    function _request(bytes32 ref, bool singleUse) internal view returns (PaymentRequests.PaymentRequest memory) {
        return PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: address(usdc),
            amountOut: 5e6,
            paymentRef: ref,
            expiry: vm.getBlockTimestamp() + 15 minutes,
            singleUse: singleUse
        });
    }

    function _sign(PaymentRequests.PaymentRequest memory req, uint256 key) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, trueka.hashPaymentRequest(req));
        return abi.encodePacked(r, s, v);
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

    // ------------------------------------------------------------------ EIP-712

    function test_Digest_MatchesIndependentEip712Computation() public view {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);

        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Trueka"),
                keccak256("1"),
                block.chainid,
                address(trueka)
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "PaymentRequest(address recipient,address tokenOut,uint256 amountOut,bytes32 paymentRef,uint256 expiry,bool singleUse)"
                ),
                req.recipient,
                req.tokenOut,
                req.amountOut,
                req.paymentRef,
                req.expiry,
                req.singleUse
            )
        );

        assertEq(trueka.domainSeparator(), domain, "domain");
        assertEq(trueka.hashPaymentRequest(req), keccak256(abi.encodePacked("\x19\x01", domain, structHash)), "digest");
    }

    function test_PaymentId_IsPerMerchant() public view {
        assertEq(trueka.paymentId(maria, ORDER), keccak256(abi.encode(maria, ORDER)));
        assertTrue(trueka.paymentId(maria, ORDER) != trueka.paymentId(juan, ORDER));
    }

    // ------------------------------------------------------------------ payRequest

    function test_PayRequest_SingleUse_PaysAndMarksPaid() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);

        assertFalse(trueka.isPaid(maria, ORDER));

        vm.expectEmit(address(trueka));
        emit Payment(ORDER, juan, maria, address(usdc), address(usdc), 5e6, 5e6, 0);
        vm.prank(juan);
        trueka.payRequest(req, sig);

        assertEq(usdc.balanceOf(maria), 5e6, "full amount, no fee");
        assertEq(usdc.balanceOf(treasury), 0);
        assertTrue(trueka.isPaid(maria, ORDER));
        assertEq(uint8(trueka.paymentStatus(trueka.paymentId(maria, ORDER))), uint8(PaymentRequests.PaymentStatus.Paid));
        _assertNoResidue();
    }

    function test_PayRequest_SingleUse_RevertsOnSecondPayment() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);

        vm.startPrank(juan);
        trueka.payRequest(req, sig);
        vm.expectRevert(TruekaErrors.AlreadyPaid.selector);
        trueka.payRequest(req, sig);
        vm.stopPrank();

        assertEq(usdc.balanceOf(maria), 5e6, "charged only once");
    }

    function test_PayRequest_Reusable_CanBePaidManyTimesWithoutMarkingPaid() public {
        PaymentRequests.PaymentRequest memory req = _request(SKU, false);
        bytes memory sig = _sign(req, mariaKey);

        vm.startPrank(juan);
        trueka.payRequest(req, sig);
        trueka.payRequest(req, sig);
        trueka.payRequest(req, sig);
        vm.stopPrank();

        assertEq(usdc.balanceOf(maria), 15e6);
        assertFalse(trueka.isPaid(maria, SKU));
    }

    function test_PayRequest_RevertsWhenExpired() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);

        vm.warp(req.expiry + 1);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.RequestExpired.selector);
        trueka.payRequest(req, sig);
    }

    function test_PayRequest_SucceedsExactlyAtExpiry() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);

        vm.warp(req.expiry);
        vm.prank(juan);
        trueka.payRequest(req, sig);
        assertTrue(trueka.isPaid(maria, ORDER));
    }

    function test_PayRequest_RevertsWhenSignedByAnotherAccount() public {
        (, uint256 attackerKey) = makeAddrAndKey("attacker");
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, attackerKey);

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidSignature.selector);
        trueka.payRequest(req, sig);
        assertFalse(trueka.isPaid(maria, ORDER), "the revert undoes the state");
    }

    function test_PayRequest_RevertsWhenAmountIsTampered() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        req.amountOut = 1; // the payer tries to pay 0.000001 USDC with the 5 USDC signature

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidSignature.selector);
        trueka.payRequest(req, sig);
    }

    function test_PayRequest_RevertsWhenRecipientIsTampered() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        req.recipient = juan;

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidSignature.selector);
        trueka.payRequest(req, sig);
    }

    function test_PayRequest_RevertsOnMalformedSignature() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidSignature.selector);
        trueka.payRequest(req, hex"1234");
    }

    function test_PayRequest_RevertsOnZeroAmount() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        req.amountOut = 0;
        bytes memory sig = _sign(req, mariaKey);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.ZeroAmount.selector);
        trueka.payRequest(req, sig);
    }

    function test_PayRequest_SmartWalletMerchant_Erc1271() public {
        MockERC1271Wallet safe = new MockERC1271Wallet(maria); // the merchant's wallet is a contract
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        req.recipient = address(safe);
        bytes memory sig = _sign(req, mariaKey); // the wallet owner signs

        vm.prank(juan);
        trueka.payRequest(req, sig);

        assertEq(usdc.balanceOf(address(safe)), 5e6);
        assertTrue(trueka.isPaid(address(safe), ORDER));
    }

    function test_PayRequest_Eip7702DelegatedMerchantWithoutErc1271() public {
        // Maria's EOA has an EIP-7702 delegation (0xef0100 || delegate) to a contract without ERC-1271.
        // With plain SignatureChecker, the ECDSA signature would be rejected because the address "has code".
        address delegate = address(new MockERC20("No 1271", "X", 18));
        vm.etch(maria, abi.encodePacked(hex"ef0100", delegate));
        assertGt(maria.code.length, 0);

        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        vm.prank(juan);
        trueka.payRequest(req, sig);
        assertTrue(trueka.isPaid(maria, ORDER));
    }

    function test_PayRequest_ContractMerchantRejectsForeignEcdsaSignature() public {
        // An ERC-1271 wallet owned by Maria does not accept signatures from another key.
        MockERC1271Wallet safe = new MockERC1271Wallet(maria);
        (, uint256 attackerKey) = makeAddrAndKey("attacker");
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        req.recipient = address(safe);
        bytes memory sig = _sign(req, attackerKey);

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidSignature.selector);
        trueka.payRequest(req, sig);
    }

    // ------------------------------------------------------------------ swapAndPayRequest

    function test_SwapAndPayRequest_PaysWithConversionAndMarksPaid() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        (address[] memory tokens, uint24[] memory fees) = _route();
        uint256 juanArbBefore = arb.balanceOf(juan);

        vm.expectEmit(address(trueka));
        emit Payment(ORDER, juan, maria, address(arb), address(usdc), 50e18, 5e6, 5_000);
        vm.prank(juan);
        uint256 amountIn = trueka.swapAndPayRequest(req, sig, 55e18, tokens, fees, block.timestamp);

        assertEq(amountIn, 50e18);
        assertEq(arb.balanceOf(juan), juanArbBefore - 50e18, "leftover refunded");
        assertEq(usdc.balanceOf(maria), 5e6 - 5_000, "net");
        assertEq(usdc.balanceOf(treasury), 5_000, "fee");
        assertTrue(trueka.isPaid(maria, ORDER));
        _assertNoResidue();
    }

    function test_SwapAndPayRequest_RevertsOnSecondPayment() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.startPrank(juan);
        trueka.swapAndPayRequest(req, sig, 55e18, tokens, fees, block.timestamp);
        vm.expectRevert(TruekaErrors.AlreadyPaid.selector);
        trueka.swapAndPayRequest(req, sig, 55e18, tokens, fees, block.timestamp);
        // Nor can the same order be paid through the other path
        vm.expectRevert(TruekaErrors.AlreadyPaid.selector);
        trueka.payRequest(req, sig);
        vm.stopPrank();
    }

    function test_SwapAndPayRequest_RevertsOnTokenMismatch() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        MockERC20 other = new MockERC20("Other", "OTH", 6);
        address[] memory tokens = new address[](2);
        tokens[0] = address(arb);
        tokens[1] = address(other);
        uint24[] memory fees = new uint24[](1);
        fees[0] = 500;

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.TokenMismatch.selector);
        trueka.swapAndPayRequest(req, sig, 55e18, tokens, fees, block.timestamp);
    }

    function test_SwapAndPayRequest_RevertsOnShortPath() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        address[] memory tokens = new address[](1);
        tokens[0] = address(usdc);

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidPath.selector);
        trueka.swapAndPayRequest(req, sig, 55e18, tokens, new uint24[](0), block.timestamp);
    }

    function test_SwapAndPayRequest_RevertsWhenPayerDeadlinePassed() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        (address[] memory tokens, uint24[] memory fees) = _route();

        uint256 payerDeadline = vm.getBlockTimestamp() + 30;
        vm.warp(payerDeadline + 1);
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.Expired.selector);
        trueka.swapAndPayRequest(req, sig, 55e18, tokens, fees, payerDeadline);
    }

    function test_SwapAndPayRequest_FailedSwapDoesNotMarkPaid() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        (address[] memory tokens, uint24[] memory fees) = _route();

        vm.prank(juan);
        vm.expectRevert("Too much requested");
        trueka.swapAndPayRequest(req, sig, 50e18 - 1, tokens, fees, block.timestamp);
        assertFalse(trueka.isPaid(maria, ORDER), "the order stays pending");
    }

    // ------------------------------------------------------------------ cancellation

    function test_Cancel_BlocksSingleUseRequest() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        bytes32 id = trueka.paymentId(maria, ORDER);

        vm.expectEmit(address(trueka));
        emit PaymentRequestCancelled(id, maria, ORDER);
        vm.prank(maria);
        trueka.cancelPaymentRequest(ORDER);

        assertEq(uint8(trueka.paymentStatus(id)), uint8(PaymentRequests.PaymentStatus.Cancelled));
        vm.prank(juan);
        vm.expectRevert(TruekaErrors.RequestCancelled.selector);
        trueka.payRequest(req, sig);
    }

    function test_Cancel_BlocksReusableRequest() public {
        PaymentRequests.PaymentRequest memory req = _request(SKU, false);
        bytes memory sig = _sign(req, mariaKey);

        vm.prank(juan);
        trueka.payRequest(req, sig); // the static QR used to work

        vm.prank(maria);
        trueka.cancelPaymentRequest(SKU); // price change: the QR is withdrawn

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.RequestCancelled.selector);
        trueka.payRequest(req, sig);
    }

    function test_Cancel_RevertsWhenAlreadyPaid() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);
        vm.prank(juan);
        trueka.payRequest(req, sig);

        vm.prank(maria);
        vm.expectRevert(TruekaErrors.AlreadyPaid.selector);
        trueka.cancelPaymentRequest(ORDER);
    }

    function test_Cancel_RevertsWhenAlreadyCancelled() public {
        vm.startPrank(maria);
        trueka.cancelPaymentRequest(ORDER);
        vm.expectRevert(TruekaErrors.RequestCancelled.selector);
        trueka.cancelPaymentRequest(ORDER);
        vm.stopPrank();
    }

    function test_Cancel_ThirdPartyCannotCancelMerchantRequest() public {
        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, mariaKey);

        address attacker = makeAddr("attacker");
        vm.prank(attacker);
        trueka.cancelPaymentRequest(ORDER); // only cancels THEIR own reference

        vm.prank(juan);
        trueka.payRequest(req, sig); // Maria's payment request is still valid
        assertTrue(trueka.isPaid(maria, ORDER));
    }

    // ------------------------------------------------------------------ open payments

    function test_OpenPaymentFunctionsNoLongerExist() public {
        // Decision C: open payments (without a merchant signature) were removed. Their selectors do not exist:
        // the contract has no `fallback`, so any call with that data reverts.
        (address[] memory tokens, uint24[] memory fees) = _route();
        bytes[3] memory calls = [
            abi.encodeWithSignature("payDirect(address,uint256,address,bytes32)", address(usdc), 1, maria, ORDER),
            abi.encodeWithSignature(
                "swapAndPay(uint256,uint256,address[],uint24[],address,bytes32,uint256)",
                1,
                1e18,
                tokens,
                fees,
                maria,
                ORDER,
                block.timestamp
            ),
            abi.encodeWithSignature(
                "swapETHAndPay(uint256,address[],uint24[],address,bytes32,uint256)",
                1,
                tokens,
                fees,
                maria,
                ORDER,
                block.timestamp
            )
        ];
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(juan);
            (bool ok,) = address(trueka).call(calls[i]);
            assertFalse(ok, "the open function must not exist");
        }
        assertEq(usdc.balanceOf(maria), 0);
    }

    function testFuzz_PayRequest_OnlyMerchantSignatureIsAccepted(uint256 signerKey) public {
        signerKey = bound(signerKey, 1, 115792089237316195423570985008687907852837564279074904382605163141518161494336);
        vm.assume(signerKey != mariaKey);

        PaymentRequests.PaymentRequest memory req = _request(ORDER, true);
        bytes memory sig = _sign(req, signerKey);

        vm.prank(juan);
        vm.expectRevert(TruekaErrors.InvalidSignature.selector);
        trueka.payRequest(req, sig);
    }
}
