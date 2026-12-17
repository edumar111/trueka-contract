// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";
import {ISignatureTransfer} from "../src/interfaces/ISignatureTransfer.sol";
import {Deploy} from "../script/Deploy.s.sol";

interface IPermit2Domain {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}

/// @notice Tests on an Arbitrum Sepolia (testnet) fork with that network's real contracts and pools.
/// @dev Uses the default addresses from script/Deploy.s.sol for that network: validates exactly what will be deployed.
///      RPC configurable with ARBITRUM_SEPOLIA_RPC_URL (defaults to the public RPC).
contract TruekaRouterSepoliaForkTest is Test {
    uint256 constant ARBITRUM_SEPOLIA = 421_614;
    address constant USDC = 0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d; // Circle's test USDC
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint24 constant FEE_03 = 3000; // WETH/USDC pool with the most liquidity on the testnet
    uint256 constant AMOUNT = 5e6; // 5 USDC

    TruekaRouter trueka;
    address weth;
    address treasury = makeAddr("treasury");
    address guardian = makeAddr("guardian");
    address maria;
    uint256 mariaKey;
    address juan;
    uint256 juanKey;

    function setUp() public {
        (maria, mariaKey) = makeAddrAndKey("maria");
        (juan, juanKey) = makeAddrAndKey("juan");
        vm.createSelectFork(vm.envOr("ARBITRUM_SEPOLIA_RPC_URL", string("https://sepolia-rollup.arbitrum.io/rpc")));
        assertEq(block.chainid, ARBITRUM_SEPOLIA, "the RPC is not Arbitrum Sepolia");

        (address router, address quoter, address weth_) = new Deploy().defaults(block.chainid);
        weth = weth_;
        trueka = new TruekaRouter(router, quoter, treasury, weth, PERMIT2, guardian);
    }

    function _request(bytes32 ref) internal view returns (PaymentRequests.PaymentRequest memory req, bytes memory sig) {
        req = PaymentRequests.PaymentRequest({
            recipient: maria,
            tokenOut: USDC,
            amountOut: AMOUNT,
            paymentRef: ref,
            expiry: block.timestamp + 15 minutes,
            singleUse: true
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(mariaKey, trueka.hashPaymentRequest(req));
        sig = abi.encodePacked(r, s, v);
    }

    /// @param withFee true if the payment involved a conversion (0.10%); same-token payments are not charged a fee.
    function _assertSettled(uint256 mariaBefore, uint256 treasuryBefore, bool withFee) internal view {
        uint256 fee = withFee ? (AMOUNT * trueka.PAY_FEE_BPS()) / 10_000 : 0;
        assertEq(IERC20(USDC).balanceOf(maria) - mariaBefore, AMOUNT - fee, "merchant net");
        assertEq(IERC20(USDC).balanceOf(treasury) - treasuryBefore, fee, "fee");
        assertEq(IERC20(USDC).balanceOf(address(trueka)), 0, "the contract does not hold USDC");
        assertEq(IERC20(weth).balanceOf(address(trueka)), 0, "the contract does not hold WETH");
        assertEq(address(trueka).balance, 0, "the contract does not hold ETH");
    }

    function test_SepoliaFork_PayWithNativeEth() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _request("SEPOLIA-ETH");
        address[] memory tokens = new address[](2);
        tokens[0] = weth;
        tokens[1] = USDC;
        uint24[] memory fees = new uint24[](1);
        fees[0] = FEE_03;

        (uint256 quotedIn,,) = trueka.quoteSwapAndPay(AMOUNT, tokens, fees);
        assertGt(quotedIn, 0, "quote");
        uint256 maxIn = quotedIn + quotedIn / 100; // 1% margin
        vm.deal(juan, maxIn);

        uint256 mariaBefore = IERC20(USDC).balanceOf(maria);
        uint256 treasuryBefore = IERC20(USDC).balanceOf(treasury);
        vm.prank(juan); // the route starts at WETH: the contract wraps the received ETH
        trueka.swapETHAndPayRequest{value: maxIn}(req, sig, tokens, fees, block.timestamp + 10 minutes);

        _assertSettled(mariaBefore, treasuryBefore, true);
        assertGe(juan.balance, maxIn - quotedIn, "leftover refunded in ETH");
        assertTrue(trueka.isPaid(maria, req.paymentRef));
    }

    function test_SepoliaFork_PayUsdcDirect() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _request("SEPOLIA-USDC");
        deal(USDC, juan, AMOUNT);
        uint256 mariaBefore = IERC20(USDC).balanceOf(maria);
        uint256 treasuryBefore = IERC20(USDC).balanceOf(treasury);

        vm.startPrank(juan);
        IERC20(USDC).approve(address(trueka), AMOUNT);
        trueka.payRequest(req, sig);
        vm.stopPrank();

        _assertSettled(mariaBefore, treasuryBefore, false);
        assertEq(IERC20(USDC).balanceOf(juan), 0);
    }

    function test_SepoliaFork_PayUsdcWithPermit2() public {
        (PaymentRequests.PaymentRequest memory req, bytes memory sig) = _request("SEPOLIA-PERMIT2");
        deal(USDC, juan, AMOUNT);
        vm.prank(juan);
        IERC20(USDC).approve(PERMIT2, type(uint256).max); // one-time approval to Permit2

        ISignatureTransfer.PermitTransferFrom memory permit = ISignatureTransfer.PermitTransferFrom({
            permitted: ISignatureTransfer.TokenPermissions({token: USDC, amount: AMOUNT}),
            nonce: 1,
            deadline: block.timestamp + 10 minutes
        });
        bytes memory permitSig = _signPermit(permit, address(trueka));

        uint256 mariaBefore = IERC20(USDC).balanceOf(maria);
        uint256 treasuryBefore = IERC20(USDC).balanceOf(treasury);
        vm.prank(juan);
        trueka.payRequestWithPermit2(req, sig, permit, permitSig);

        _assertSettled(mariaBefore, treasuryBefore, false);
    }

    function _signPermit(ISignatureTransfer.PermitTransferFrom memory permit, address spender)
        internal
        view
        returns (bytes memory)
    {
        bytes32 tokenPermissions = keccak256(
            abi.encode(
                keccak256("TokenPermissions(address token,uint256 amount)"),
                permit.permitted.token,
                permit.permitted.amount
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)"
                ),
                tokenPermissions,
                spender,
                permit.nonce,
                permit.deadline
            )
        );
        bytes32 domain = IPermit2Domain(PERMIT2).DOMAIN_SEPARATOR();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(juanKey, keccak256(abi.encodePacked("\x19\x01", domain, structHash)));
        return abi.encodePacked(r, s, v);
    }
}
