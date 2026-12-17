// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {TruekaRouter} from "../../src/TruekaRouter.sol";
import {PaymentRequests} from "../../src/base/PaymentRequests.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockWETH} from "../mocks/MockWETH.sol";
import {MockSwapRouter02, MockQuoterV2} from "../mocks/MockUniswapV3.sol";
import {TruekaHandler} from "./TruekaHandler.sol";

/// @notice Protocol invariants (docs/pre-audit.md, section 2.3): they must hold after ANY random
///         sequence of payments (5 kinds), cancellations, pauses, treasury changes and time jumps.
///         Uses the real Permit2 bytecode (fixture) and a mock Uniswap router.
contract TruekaInvariantsTest is Test {
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    TruekaRouter trueka;
    MockERC20 arb;
    MockERC20 usdc;
    MockWETH weth;
    MockSwapRouter02 router;
    TruekaHandler handler;

    function setUp() public {
        vm.etch(PERMIT2, vm.parseBytes(vm.readFile("test/fixtures/permit2.runtime.hex")));
        arb = new MockERC20("Arbitrum", "ARB", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        weth = new MockWETH();
        router = new MockSwapRouter02(10 * 1e12, 1);
        address guardian = makeAddr("guardian");
        trueka = new TruekaRouter(
            address(router), address(new MockQuoterV2(router)), makeAddr("treasury0"), address(weth), PERMIT2, guardian
        );
        handler = new TruekaHandler(trueka, arb, usdc, weth, guardian);
        targetContract(address(handler));
    }

    /// I-1: the contract never ends a transaction holding a balance of any token or ETH.
    function invariant_I1_NoCustody() public view {
        assertEq(arb.balanceOf(address(trueka)), 0, "ARB");
        assertEq(usdc.balanceOf(address(trueka)), 0, "USDC");
        assertEq(weth.balanceOf(address(trueka)), 0, "WETH");
        assertEq(address(trueka).balance, 0, "ETH");
    }

    /// I-2: the contract's allowance to the router is always 0.
    function invariant_I2_NoDanglingRouterAllowance() public view {
        assertEq(arb.allowance(address(trueka), address(router)), 0, "ARB");
        assertEq(weth.allowance(address(trueka), address(router)), 0, "WETH");
        assertEq(usdc.allowance(address(trueka), address(router)), 0, "USDC");
    }

    /// I-3: a paid payment request never moves to another status; a cancelled one never becomes paid.
    function invariant_I3_StatusIsMonotonic() public view {
        uint256 n = handler.trackedLength();
        for (uint256 i; i < n; ++i) {
            bytes32 id = handler.trackedIds(i);
            PaymentRequests.PaymentStatus status = trueka.paymentStatus(id);
            if (handler.everPaid(id)) assertEq(uint8(status), uint8(PaymentRequests.PaymentStatus.Paid), "Paid");
            if (handler.everCancelled(id)) {
                assertEq(uint8(status), uint8(PaymentRequests.PaymentStatus.Cancelled), "Cancelled");
            }
            assertFalse(handler.everPaid(id) && handler.everCancelled(id), "paid and cancelled at the same time");
        }
    }

    /// I-4: value conservation: amount received by merchants + fees = exact sum of amountOut.
    function invariant_I4_ValueIsConserved() public view {
        uint256 received = usdc.balanceOf(handler.merchants(0)) + usdc.balanceOf(handler.merchants(1));
        assertEq(received + _feesCollected(), handler.ghostAmountOut());
    }

    /// I-5: treasuries receive exactly 0.10% of each swap payment and nothing from direct payments.
    function invariant_I5_FeesAreExact() public view {
        assertEq(_feesCollected(), handler.ghostExpectedFees());
    }

    /// I-6: the payer is never charged more than their maximum (amountInMax, msg.value or permit amount).
    function invariant_I6_NeverOverspends() public view {
        assertEq(handler.violationOverspend(), 0);
    }

    /// I-7: a single-use payment request is paid at most once, through any combination of functions.
    function invariant_I7_SingleUseAtMostOnce() public view {
        assertEq(handler.violationDoublePay(), 0);
    }

    /// I-8: while the contract is paused, no payment is executed.
    function invariant_I8_NoPaymentsWhilePaused() public view {
        assertEq(handler.violationPaidWhilePaused(), 0);
    }

    /// I-9: the treasury only changes via acceptTreasury, with a pending proposal and after the timelock.
    function invariant_I9_TreasuryOnlyChangesAfterTimelock() public view {
        assertEq(handler.violationTreasury(), 0);
        assertEq(trueka.treasury(), handler.ghostTreasury());
    }

    function _feesCollected() internal view returns (uint256 total) {
        uint256 n = handler.treasuriesLength();
        for (uint256 i; i < n; ++i) {
            total += usdc.balanceOf(handler.treasuries(i));
        }
    }

    /// Summary of what was exercised (visible with -vv): confirms the sequences made real payments.
    function afterInvariant() external view {
        assertGt(handler.ghostPayments(), 0, "no sequence executed payments");
        string[10] memory actions = [
            "payRequest",
            "swapAndPayRequest",
            "swapETHAndPayRequest",
            "payRequestWithPermit2",
            "swapAndPayRequestWithPermit2",
            "cancel",
            "pause",
            "unpause",
            "acceptTreasury",
            "warp"
        ];
        for (uint256 i; i < actions.length; ++i) {
            bytes32 k = bytes32(bytes(actions[i]));
            console2.log(actions[i], handler.calls(k), handler.successes(k));
        }
    }
}
