// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TruekaRouter} from "../../src/TruekaRouter.sol";
import {PaymentRequests} from "../../src/base/PaymentRequests.sol";
import {ISignatureTransfer} from "../../src/interfaces/ISignatureTransfer.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockWETH} from "../mocks/MockWETH.sol";

/// @notice Handler for the invariant tests: the fuzzer calls these functions in random sequences.
///         Each action runs inside try/catch (a reverting call is a valid outcome) and "ghost variables"
///         are recorded to check the invariants at the end of each sequence.
contract TruekaHandler is Test {
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint256 constant RATE = 10 * 1e12; // mock router: amountIn = amountOut(6 dec) * 1e13
    bytes32 constant TOKEN_PERMISSIONS_TYPEHASH = keccak256("TokenPermissions(address token,uint256 amount)");
    bytes32 constant PERMIT_TRANSFER_FROM_TYPEHASH = keccak256(
        "PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)"
    );

    TruekaRouter public immutable trueka;
    MockERC20 public immutable arb;
    MockERC20 public immutable usdc;
    MockWETH public immutable weth;
    address public immutable guardian;

    address[3] public payers;
    uint256[3] internal payerKeys;
    address[2] public merchants;
    uint256[2] internal merchantKeys;
    address[] public treasuries; // every treasury that ever existed (to sum up fees)

    // ------------------------------------------------------------------ ghost variables
    uint256 public ghostAmountOut; // sum of amountOut of successful payments (all in USDC)
    uint256 public ghostExpectedFees; // sum of expected fees (swap payments only)
    uint256 public ghostPayments;
    uint256 public violationOverspend; // I-6
    uint256 public violationDoublePay; // I-7
    uint256 public violationPaidWhilePaused; // I-8
    uint256 public violationTreasury; // I-9
    address public ghostTreasury;
    bytes32[] public trackedIds;
    mapping(bytes32 => bool) public everPaid;
    mapping(bytes32 => bool) public everCancelled;
    mapping(bytes32 => uint256) public singleUseSuccesses;
    mapping(bytes32 => bool) internal tracked;
    uint256 internal permitNonce;
    mapping(bytes32 => uint256) public calls;
    mapping(bytes32 => uint256) public successes;

    constructor(TruekaRouter trueka_, MockERC20 arb_, MockERC20 usdc_, MockWETH weth_, address guardian_) {
        trueka = trueka_;
        arb = arb_;
        usdc = usdc_;
        weth = weth_;
        guardian = guardian_;
        ghostTreasury = trueka_.treasury();
        treasuries.push(ghostTreasury);

        for (uint256 i; i < 3; ++i) {
            (payers[i], payerKeys[i]) = makeAddrAndKey(string.concat("payer", vm.toString(i)));
            arb.mint(payers[i], 1e30);
            usdc.mint(payers[i], 1e30);
            vm.deal(payers[i], 1e9 ether);
            vm.startPrank(payers[i]);
            arb.approve(address(trueka), type(uint256).max);
            usdc.approve(address(trueka), type(uint256).max);
            arb.approve(PERMIT2, type(uint256).max);
            usdc.approve(PERMIT2, type(uint256).max);
            vm.stopPrank();
        }
        for (uint256 i; i < 2; ++i) {
            (merchants[i], merchantKeys[i]) = makeAddrAndKey(string.concat("merchant", vm.toString(i)));
        }
    }

    function treasuriesLength() external view returns (uint256) {
        return treasuries.length;
    }

    function trackedLength() external view returns (uint256) {
        return trackedIds.length;
    }

    // ------------------------------------------------------------------ helpers

    function _request(uint256 seed, uint256 amountOut)
        internal
        returns (PaymentRequests.PaymentRequest memory req, bytes memory sig, bytes32 id)
    {
        uint256 m = seed % 2;
        // A bounded set of references per merchant to provoke collisions (repeated payments, crossed cancellations)
        bytes32 ref = bytes32(uint256((seed >> 8) % 20) + 1);
        req = PaymentRequests.PaymentRequest({
            recipient: merchants[m],
            tokenOut: address(usdc),
            amountOut: amountOut,
            paymentRef: ref,
            expiry: block.timestamp + 30 days,
            singleUse: (seed >> 16) % 3 != 0 // 2/3 single-use, 1/3 reusable
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(merchantKeys[m], trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
        id = trueka.paymentId(req.recipient, req.paymentRef);
        if (!tracked[id]) {
            tracked[id] = true;
            trackedIds.push(id);
        }
    }

    function _route(address tokenIn) internal view returns (address[] memory t, uint24[] memory f) {
        t = new address[](2);
        t[0] = tokenIn;
        t[1] = address(usdc);
        f = new uint24[](1);
        f[0] = 500;
    }

    function _permit(uint256 payerIdx, address token, uint256 amount)
        internal
        returns (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory sig)
    {
        permit = ISignatureTransfer.PermitTransferFrom({
            permitted: ISignatureTransfer.TokenPermissions({token: token, amount: amount}),
            nonce: ++permitNonce,
            deadline: block.timestamp + 1 hours
        });
        bytes32 structHash = keccak256(
            abi.encode(
                PERMIT_TRANSFER_FROM_TYPEHASH,
                keccak256(abi.encode(TOKEN_PERMISSIONS_TYPEHASH, token, amount)),
                address(trueka),
                permit.nonce,
                permit.deadline
            )
        );
        (, bytes memory domain) = PERMIT2.staticcall(abi.encodeWithSignature("DOMAIN_SEPARATOR()"));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(
            payerKeys[payerIdx], keccak256(abi.encodePacked("\x19\x01", abi.decode(domain, (bytes32)), structHash))
        );
        sig = abi.encodePacked(r, s, v);
    }

    /// @dev Records a successful payment and checks what can only be verified at that moment.
    function _recordSuccess(
        PaymentRequests.PaymentRequest memory req,
        bytes32 id,
        bool wasPaused,
        bool withSwap,
        uint256 spent,
        uint256 maxSpend
    ) internal {
        ghostPayments++;
        ghostAmountOut += req.amountOut;
        if (withSwap) ghostExpectedFees += (req.amountOut * 10) / 10_000;
        if (wasPaused) violationPaidWhilePaused++;
        if (spent > maxSpend) violationOverspend++;
        if (req.singleUse) {
            everPaid[id] = true;
            if (++singleUseSuccesses[id] > 1) violationDoublePay++;
        }
    }

    // ------------------------------------------------------------------ actions: payments

    function payRequest(uint256 seed, uint256 amountOut) external {
        calls["payRequest"]++;
        amountOut = bound(amountOut, 1, 1e12);
        (PaymentRequests.PaymentRequest memory req, bytes memory sig, bytes32 id) = _request(seed, amountOut);
        uint256 p = (seed >> 24) % 3;
        bool wasPaused = trueka.isPaused();
        uint256 before = usdc.balanceOf(payers[p]);
        vm.prank(payers[p]);
        try trueka.payRequest(req, sig) {
            successes["payRequest"]++;
            _recordSuccess(req, id, wasPaused, false, before - usdc.balanceOf(payers[p]), amountOut);
        } catch {}
    }

    function swapAndPayRequest(uint256 seed, uint256 amountOut, uint256 slippageBps) external {
        calls["swapAndPayRequest"]++;
        amountOut = bound(amountOut, 1, 1e12);
        uint256 maxIn = amountOut * RATE;
        maxIn += (maxIn * bound(slippageBps, 0, 2_000)) / 10_000;
        (PaymentRequests.PaymentRequest memory req, bytes memory sig, bytes32 id) = _request(seed, amountOut);
        (address[] memory t, uint24[] memory f) = _route(address(arb));
        uint256 p = (seed >> 24) % 3;
        bool wasPaused = trueka.isPaused();
        uint256 before = arb.balanceOf(payers[p]);
        vm.prank(payers[p]);
        try trueka.swapAndPayRequest(req, sig, maxIn, t, f, block.timestamp) {
            successes["swapAndPayRequest"]++;
            _recordSuccess(req, id, wasPaused, true, before - arb.balanceOf(payers[p]), maxIn);
        } catch {}
    }

    function swapETHAndPayRequest(uint256 seed, uint256 amountOut, uint256 slippageBps) external {
        calls["swapETHAndPayRequest"]++;
        amountOut = bound(amountOut, 1, 1e12);
        uint256 maxIn = amountOut * RATE;
        maxIn += (maxIn * bound(slippageBps, 0, 2_000)) / 10_000;
        (PaymentRequests.PaymentRequest memory req, bytes memory sig, bytes32 id) = _request(seed, amountOut);
        (address[] memory t, uint24[] memory f) = _route(address(weth));
        uint256 p = (seed >> 24) % 3;
        bool wasPaused = trueka.isPaused();
        uint256 before = payers[p].balance;
        vm.prank(payers[p]);
        try trueka.swapETHAndPayRequest{value: maxIn}(req, sig, t, f, block.timestamp) {
            successes["swapETHAndPayRequest"]++;
            _recordSuccess(req, id, wasPaused, true, before - payers[p].balance, maxIn);
        } catch {}
    }

    function payRequestWithPermit2(uint256 seed, uint256 amountOut) external {
        calls["payRequestWithPermit2"]++;
        amountOut = bound(amountOut, 1, 1e12);
        (PaymentRequests.PaymentRequest memory req, bytes memory sig, bytes32 id) = _request(seed, amountOut);
        uint256 p = (seed >> 24) % 3;
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _permit(p, address(usdc), amountOut);
        bool wasPaused = trueka.isPaused();
        uint256 before = usdc.balanceOf(payers[p]);
        vm.prank(payers[p]);
        try trueka.payRequestWithPermit2(req, sig, permit, psig) {
            successes["payRequestWithPermit2"]++;
            _recordSuccess(req, id, wasPaused, false, before - usdc.balanceOf(payers[p]), amountOut);
        } catch {}
    }

    function swapAndPayRequestWithPermit2(uint256 seed, uint256 amountOut, uint256 slippageBps) external {
        calls["swapAndPayRequestWithPermit2"]++;
        amountOut = bound(amountOut, 1, 1e12);
        uint256 maxIn = amountOut * RATE;
        maxIn += (maxIn * bound(slippageBps, 0, 2_000)) / 10_000;
        (PaymentRequests.PaymentRequest memory req, bytes memory sig, bytes32 id) = _request(seed, amountOut);
        (address[] memory t, uint24[] memory f) = _route(address(arb));
        uint256 p = (seed >> 24) % 3;
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory psig) = _permit(p, address(arb), maxIn);
        bool wasPaused = trueka.isPaused();
        uint256 before = arb.balanceOf(payers[p]);
        vm.prank(payers[p]);
        try trueka.swapAndPayRequestWithPermit2(req, sig, permit, psig, t, f, block.timestamp) {
            successes["swapAndPayRequestWithPermit2"]++;
            _recordSuccess(req, id, wasPaused, true, before - arb.balanceOf(payers[p]), maxIn);
        } catch {}
    }

    // ------------------------------------------------------------------ actions: merchant and guardian

    function cancel(uint256 seed) external {
        calls["cancel"]++;
        uint256 m = seed % 2;
        bytes32 ref = bytes32(uint256((seed >> 8) % 20) + 1);
        bytes32 id = trueka.paymentId(merchants[m], ref);
        if (!tracked[id]) {
            tracked[id] = true;
            trackedIds.push(id);
        }
        vm.prank(merchants[m]);
        try trueka.cancelPaymentRequest(ref) {
            successes["cancel"]++;
            everCancelled[id] = true;
        } catch {}
    }

    function pause() external {
        calls["pause"]++;
        vm.prank(guardian);
        try trueka.pause() {
            successes["pause"]++;
        } catch {}
    }

    function unpause() external {
        calls["unpause"]++;
        vm.prank(guardian);
        try trueka.unpause() {
            successes["unpause"]++;
        } catch {}
    }

    function proposeTreasury(uint256 seed) external {
        calls["proposeTreasury"]++;
        // Only if there is no pending proposal: replacing it restarts the timelock (covered in the unit tests)
        // and, if done every time, acceptTreasury would almost never get to run.
        if (trueka.pendingTreasury() != address(0)) return;
        address candidate = makeAddr(string.concat("treasury", vm.toString(seed % 4)));
        vm.prank(guardian);
        try trueka.proposeTreasury(candidate) {} catch {}
    }

    function acceptTreasury() external {
        calls["acceptTreasury"]++;
        address pending = trueka.pendingTreasury();
        uint64 readyAt = trueka.treasuryChangeReadyAt();
        try trueka.acceptTreasury() {
            successes["acceptTreasury"]++;
            if (pending == address(0) || block.timestamp < readyAt) violationTreasury++;
            ghostTreasury = pending;
            bool known;
            for (uint256 i; i < treasuries.length; ++i) {
                if (treasuries[i] == pending) known = true;
            }
            if (!known) treasuries.push(pending);
        } catch {}
    }

    function cancelTreasury() external {
        calls["cancelTreasury"]++;
        vm.prank(guardian);
        try trueka.cancelTreasury() {} catch {}
    }

    function warp(uint256 secs) external {
        calls["warp"]++;
        vm.warp(block.timestamp + bound(secs, 1, 3 days));
    }
}
