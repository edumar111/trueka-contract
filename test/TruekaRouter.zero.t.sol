// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockRevertOnZeroERC20} from "./mocks/MockRevertOnZeroERC20.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockSwapRouter02, MockQuoterV2} from "./mocks/MockUniswapV3.sol";

/// @notice Payer that is a contract without `receive`: it cannot receive ETH, but can pay the exact amount.
contract NoReceivePayer {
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

/// @notice The contract never makes zero-amount transfers (fee or leftover equal to 0).
/// @dev Found by mutation testing (docs/audit/mutation-testing.md): without these tests, removing the
///      `fee > 0` and `refund > 0` conditions made no test fail. With tokens that revert on
///      zero transfers, or payers that do not accept ETH, those conditions keep the payment from failing.
contract TruekaRouterZeroTransfersTest is Test {
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint256 constant RATE = 10 * 1e12; // 1 unit with 6 decimals = 1e13 input units

    TruekaRouter trueka;
    MockSwapRouter02 router;
    MockWETH weth;
    address treasury = makeAddr("treasury");
    address juan = makeAddr("juan");
    address maria;
    uint256 mariaKey;

    function setUp() public {
        (maria, mariaKey) = makeAddrAndKey("maria");
        weth = new MockWETH();
        router = new MockSwapRouter02(RATE, 1);
        trueka = new TruekaRouter(
            address(router), address(new MockQuoterV2(router)), treasury, address(weth), PERMIT2, address(0)
        );
    }

    function _order(address tokenOut, uint256 amountOut)
        internal
        view
        returns (PaymentRequests.PaymentRequest memory req, bytes memory sig)
    {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: tokenOut,
            amountOut: amountOut,
            paymentRef: bytes32("ORD-ZERO"),
            expiry: vm.getBlockTimestamp() + 1 hours,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
    }

    function _route(address tokenIn, address tokenOut) internal pure returns (address[] memory t, uint24[] memory f) {
        t = new address[](2);
        t[0] = tokenIn;
        t[1] = tokenOut;
        f = new uint24[](1);
        f[0] = 500;
    }

    /// Zero fee (small payment): nothing is transferred to the treasury.
    function test_TinyPayment_ZeroFee_WithTokenOutThatRevertsOnZeroTransfer() public {
        MockERC20 arb = new MockERC20("Arbitrum", "ARB", 18);
        MockRevertOnZeroERC20 usdz = new MockRevertOnZeroERC20("USD Zero-strict", "USDZ", 6);
        arb.mint(juan, 1e18);
        vm.prank(juan);
        arb.approve(address(trueka), type(uint256).max);

        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(address(usdz), 999); // fee = 0
        (address[] memory t, uint24[] memory f) = _route(address(arb), address(usdz));
        vm.prank(juan);
        trueka.swapAndPayRequest(req, sig, 1e18, t, f, block.timestamp);

        assertEq(usdz.balanceOf(maria), 999);
        assertEq(usdz.balanceOf(treasury), 0);
    }

    /// Zero leftover (exact amountInMax): nothing is refunded to the payer.
    function test_ExactInput_ZeroRefund_WithTokenInThatRevertsOnZeroTransfer() public {
        MockRevertOnZeroERC20 arbz = new MockRevertOnZeroERC20("ARB Zero-strict", "ARBZ", 18);
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6);
        uint256 exactIn = 5e6 * RATE;
        arbz.mint(juan, exactIn);
        vm.prank(juan);
        arbz.approve(address(trueka), type(uint256).max);

        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(address(usdc), 5e6);
        (address[] memory t, uint24[] memory f) = _route(address(arbz), address(usdc));
        vm.prank(juan);
        trueka.swapAndPayRequest(req, sig, exactIn, t, f, block.timestamp);

        assertEq(arbz.balanceOf(juan), 0);
        assertEq(usdc.balanceOf(maria), 5e6 - 5_000);
    }

    /// Zero leftover with ETH: a contract without `receive` can pay the exact amount (no ETH is sent to it).
    function test_ExactEthPayment_ZeroRefund_FromContractWithoutReceive() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6);
        NoReceivePayer payer = new NoReceivePayer();
        uint256 exactIn = 5e6 * RATE;
        vm.deal(address(payer), exactIn);

        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(address(usdc), 5e6);
        (address[] memory t, uint24[] memory f) = _route(address(weth), address(usdc));
        payer.pay{value: exactIn}(trueka, req, sig, t, f);

        assertEq(usdc.balanceOf(maria), 5e6 - 5_000);
        assertEq(address(trueka).balance, 0);
    }
}
