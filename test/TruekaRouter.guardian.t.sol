// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {TruekaErrors} from "../src/base/TruekaErrors.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {ISignatureTransfer} from "../src/interfaces/ISignatureTransfer.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockSwapRouter02, MockQuoterV2} from "./mocks/MockUniswapV3.sol";

/// @notice Emergency guardian tests: temporary pause, cooldown, timelocked treasury change and renunciation.
contract TruekaRouterGuardianTest is Test {
    event Paused(uint64 until);
    event Unpaused();
    event TreasuryProposed(address indexed newTreasury, uint64 readyAt);
    event TreasuryChanged(address indexed oldTreasury, address indexed newTreasury);
    event TreasuryProposalCancelled(address indexed cancelledTreasury);
    event GuardianRenounced();

    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint256 constant RATE = 10 * 1e12; // 1 USDC = 10 ARB

    TruekaRouter trueka;
    MockERC20 arb;
    MockERC20 usdc;
    MockWETH weth;

    address treasury = makeAddr("treasury");
    address newTreasury = makeAddr("newTreasury");
    address guardian = makeAddr("guardian");
    address stranger = makeAddr("stranger");
    address juan = makeAddr("juan");
    address maria;
    uint256 mariaKey;
    uint256 nonce;

    function setUp() public {
        vm.warp(1_800_000_000);
        (maria, mariaKey) = makeAddrAndKey("maria");
        arb = new MockERC20("Arbitrum", "ARB", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        weth = new MockWETH();
        MockSwapRouter02 router = new MockSwapRouter02(RATE, 1);
        trueka = new TruekaRouter(
            address(router), address(new MockQuoterV2(router)), treasury, address(weth), PERMIT2, guardian
        );

        arb.mint(juan, 1_000_000e18);
        usdc.mint(juan, 1_000_000e6);
        vm.deal(juan, 100 ether);
        vm.startPrank(juan);
        arb.approve(address(trueka), type(uint256).max);
        usdc.approve(address(trueka), type(uint256).max);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ helpers

    function _order(uint256 amountOut) internal returns (PaymentRequests.PaymentRequest memory req, bytes memory sig) {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: address(usdc),
            amountOut: amountOut,
            paymentRef: bytes32(++nonce),
            expiry: vm.getBlockTimestamp() + 30 days,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
    }

    function _route(address tokenIn) internal view returns (address[] memory t, uint24[] memory f) {
        t = new address[](2);
        t[0] = tokenIn;
        t[1] = address(usdc);
        f = new uint24[](1);
        f[0] = 500;
    }

    function _swapPay() internal {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(5e6);
        (address[] memory t, uint24[] memory f) = _route(address(arb));
        vm.prank(juan);
        trueka.swapAndPayRequest(req, sig, 55e18, t, f, vm.getBlockTimestamp());
    }

    function _pause() internal {
        vm.prank(guardian);
        trueka.pause();
    }

    // ------------------------------------------------------------------ initial state

    function test_InitialState() public view {
        assertEq(trueka.guardian(), guardian);
        assertEq(trueka.treasury(), treasury);
        assertFalse(trueka.isPaused());
        assertEq(trueka.pendingTreasury(), address(0));
        assertEq(trueka.MAX_PAUSE_DURATION(), 7 days);
        assertEq(trueka.PAUSE_COOLDOWN(), 3 days);
        assertEq(trueka.TREASURY_TIMELOCK(), 48 hours);
    }

    function test_DeployWithoutGuardian_HasNoAdminPowers() public {
        MockSwapRouter02 router = new MockSwapRouter02(RATE, 1);
        TruekaRouter noGuardian = new TruekaRouter(
            address(router), address(new MockQuoterV2(router)), treasury, address(weth), PERMIT2, address(0)
        );
        assertEq(noGuardian.guardian(), address(0));
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        noGuardian.pause();
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        noGuardian.proposeTreasury(newTreasury);
    }

    // ------------------------------------------------------------------ pause

    function test_Pause_OnlyGuardian() public {
        vm.prank(stranger);
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.pause();
    }

    function test_Pause_BlocksAllFivePaymentFunctions() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _order(5e6);
        (address[] memory tArb, uint24[] memory f) = _route(address(arb));
        (address[] memory tWeth,) = _route(address(weth));
        ISignatureTransfer.PermitTransferFrom memory permit = ISignatureTransfer.PermitTransferFrom({
            permitted: ISignatureTransfer.TokenPermissions({token: address(usdc), amount: 5e6}),
            nonce: 1,
            deadline: vm.getBlockTimestamp() + 1 hours
        });

        vm.expectEmit(address(trueka));
        emit Paused(uint64(vm.getBlockTimestamp() + 7 days));
        _pause();
        assertTrue(trueka.isPaused());

        vm.startPrank(juan);
        vm.expectRevert(TruekaErrors.ContractPaused.selector);
        trueka.payRequest(req, sig);
        vm.expectRevert(TruekaErrors.ContractPaused.selector);
        trueka.swapAndPayRequest(req, sig, 55e18, tArb, f, vm.getBlockTimestamp());
        vm.expectRevert(TruekaErrors.ContractPaused.selector);
        trueka.swapETHAndPayRequest{value: 1 ether}(req, sig, tWeth, f, vm.getBlockTimestamp());
        vm.expectRevert(TruekaErrors.ContractPaused.selector);
        trueka.payRequestWithPermit2(req, sig, permit, hex"");
        vm.expectRevert(TruekaErrors.ContractPaused.selector);
        trueka.swapAndPayRequestWithPermit2(req, sig, permit, hex"", tArb, f, vm.getBlockTimestamp());
        vm.stopPrank();
    }

    function test_Pause_MerchantCanStillCancelAndViewsWork() public {
        _pause();
        vm.prank(maria);
        trueka.cancelPaymentRequest(bytes32("ORD-X"));
        assertEq(
            uint8(trueka.paymentStatus(trueka.paymentId(maria, bytes32("ORD-X")))),
            uint8(PaymentRequests.PaymentStatus.Cancelled)
        );
        (address[] memory t, uint24[] memory f) = _route(address(arb));
        (uint256 quoted,,) = trueka.quoteSwapAndPay(5e6, t, f);
        assertEq(quoted, 50e18);
    }

    function test_Pause_LiftsAutomaticallyAfterSevenDays() public {
        _pause();
        vm.warp(vm.getBlockTimestamp() + 7 days - 1);
        assertTrue(trueka.isPaused());
        vm.warp(vm.getBlockTimestamp() + 1);
        assertFalse(trueka.isPaused());
        _swapPay(); // payments work again without intervention
        assertEq(usdc.balanceOf(maria), 5e6 - 5_000);
    }

    function test_Pause_CooldownAfterExpiry() public {
        _pause();
        vm.warp(vm.getBlockTimestamp() + 7 days); // the pause expired
        vm.prank(guardian);
        vm.expectRevert(TruekaErrors.PauseCooldownActive.selector);
        trueka.pause();

        vm.warp(vm.getBlockTimestamp() + 3 days); // cooldown elapsed
        _pause();
        assertTrue(trueka.isPaused());
    }

    function test_Pause_CannotBeChainedWhilePaused() public {
        _pause();
        vm.warp(vm.getBlockTimestamp() + 6 days);
        vm.prank(guardian);
        vm.expectRevert(TruekaErrors.PauseCooldownActive.selector);
        trueka.pause(); // the pause cannot be "extended"
    }

    function test_Unpause_EndsPauseAndStartsCooldown() public {
        _pause();
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.expectEmit(address(trueka));
        emit Unpaused();
        vm.prank(guardian);
        trueka.unpause();
        assertFalse(trueka.isPaused());
        assertEq(trueka.pausedUntil(), uint64(vm.getBlockTimestamp()), "the pause ends at the moment of unpause");
        _swapPay();

        vm.warp(vm.getBlockTimestamp() + 3 days - 1);
        vm.prank(guardian);
        vm.expectRevert(TruekaErrors.PauseCooldownActive.selector);
        trueka.pause();
        vm.warp(vm.getBlockTimestamp() + 1);
        _pause();
    }

    function test_Unpause_RevertsWhenNotPausedOrNotGuardian() public {
        vm.prank(guardian);
        vm.expectRevert(TruekaErrors.NotPaused.selector);
        trueka.unpause();

        _pause();
        vm.prank(stranger);
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.unpause();
    }

    // ------------------------------------------------------------------ timelocked treasury

    function test_Treasury_ProposeWaitAccept_FeesGoToNewTreasury() public {
        vm.expectEmit(address(trueka));
        emit TreasuryProposed(newTreasury, uint64(vm.getBlockTimestamp() + 48 hours));
        vm.prank(guardian);
        trueka.proposeTreasury(newTreasury);
        assertEq(trueka.pendingTreasury(), newTreasury);

        vm.warp(vm.getBlockTimestamp() + 48 hours - 1);
        vm.expectRevert(TruekaErrors.TreasuryTimelockActive.selector);
        trueka.acceptTreasury();

        vm.warp(vm.getBlockTimestamp() + 1);
        vm.expectEmit(address(trueka));
        emit TreasuryChanged(treasury, newTreasury);
        vm.prank(stranger); // anyone can apply it
        trueka.acceptTreasury();
        assertEq(trueka.treasury(), newTreasury);
        assertEq(trueka.pendingTreasury(), address(0));
        assertEq(trueka.treasuryChangeReadyAt(), 0, "no pending proposal, no date");

        _swapPay();
        assertEq(usdc.balanceOf(newTreasury), 5_000, "fee to the new treasury");
        assertEq(usdc.balanceOf(treasury), 0);
    }

    function test_Treasury_OnlyGuardianCanProposeAndCancel() public {
        vm.startPrank(stranger);
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.proposeTreasury(newTreasury);
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.cancelTreasury();
        vm.stopPrank();
    }

    function test_Treasury_RejectsZeroAddressAndMissingProposal() public {
        vm.prank(guardian);
        vm.expectRevert(TruekaErrors.ZeroAddress.selector);
        trueka.proposeTreasury(address(0));

        vm.expectRevert(TruekaErrors.NoPendingTreasury.selector);
        trueka.acceptTreasury();
        vm.prank(guardian);
        vm.expectRevert(TruekaErrors.NoPendingTreasury.selector);
        trueka.cancelTreasury();
    }

    function test_Treasury_CancelProposal() public {
        vm.prank(guardian);
        trueka.proposeTreasury(newTreasury);
        vm.expectEmit(address(trueka));
        emit TreasuryProposalCancelled(newTreasury);
        vm.prank(guardian);
        trueka.cancelTreasury();
        assertEq(trueka.pendingTreasury(), address(0));
        assertEq(trueka.treasuryChangeReadyAt(), 0, "no pending proposal, no date");

        vm.warp(vm.getBlockTimestamp() + 48 hours);
        vm.expectRevert(TruekaErrors.NoPendingTreasury.selector);
        trueka.acceptTreasury();
        assertEq(trueka.treasury(), treasury);
    }

    function test_Treasury_NewProposalRestartsTimelock() public {
        vm.prank(guardian);
        trueka.proposeTreasury(makeAddr("first"));
        vm.warp(vm.getBlockTimestamp() + 47 hours);
        vm.prank(guardian);
        trueka.proposeTreasury(newTreasury); // replaces it and restarts the timelock

        vm.warp(vm.getBlockTimestamp() + 2 hours);
        vm.expectRevert(TruekaErrors.TreasuryTimelockActive.selector);
        trueka.acceptTreasury();
        vm.warp(vm.getBlockTimestamp() + 46 hours);
        trueka.acceptTreasury();
        assertEq(trueka.treasury(), newTreasury);
    }

    // ------------------------------------------------------------------ renunciation

    function test_Renounce_IsIrreversibleAndDisablesEverything() public {
        vm.expectEmit(address(trueka));
        emit GuardianRenounced();
        vm.prank(guardian);
        trueka.renounceGuardian();
        assertEq(trueka.guardian(), address(0));

        vm.startPrank(guardian); // the former guardian no longer has any powers
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.pause();
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.unpause();
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.proposeTreasury(newTreasury);
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.cancelTreasury();
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.renounceGuardian();
        vm.stopPrank();
    }

    function test_Renounce_EndsPauseAndCancelsPendingTreasury() public {
        vm.startPrank(guardian);
        trueka.proposeTreasury(newTreasury);
        trueka.pause();
        vm.expectEmit(address(trueka));
        emit TreasuryProposalCancelled(newTreasury);
        vm.expectEmit(address(trueka));
        emit GuardianRenounced();
        trueka.renounceGuardian();
        vm.stopPrank();

        assertFalse(trueka.isPaused(), "renouncing ends the pause");
        assertEq(trueka.pausedUntil(), 0);
        assertEq(trueka.pendingTreasury(), address(0));
        assertEq(trueka.treasuryChangeReadyAt(), 0, "no pending proposal, no date");
        vm.warp(vm.getBlockTimestamp() + 48 hours);
        vm.expectRevert(TruekaErrors.NoPendingTreasury.selector);
        trueka.acceptTreasury(); // nobody can apply the change that was left pending
        _swapPay();
        assertEq(usdc.balanceOf(treasury), 5_000);
    }

    function test_Renounce_WithoutPendingTreasury_EmitsOnlyGuardianRenounced() public {
        // Without a pending proposal, TreasuryProposalCancelled(address(0)) must not be emitted:
        // it would confuse indexers
        vm.recordLogs();
        vm.prank(guardian);
        trueka.renounceGuardian();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "only one event");
        assertEq(logs[0].topics[0], GuardianRenounced.selector);
    }

    function test_Renounce_OnlyGuardian() public {
        vm.prank(stranger);
        vm.expectRevert(TruekaErrors.NotGuardian.selector);
        trueka.renounceGuardian();
    }

    function testFuzz_Pause_IsActiveExactlyDuringWindow(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, 30 days);
        _pause();
        vm.warp(vm.getBlockTimestamp() + elapsed);
        assertEq(trueka.isPaused(), elapsed < 7 days);
    }
}
