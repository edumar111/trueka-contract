// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";
import {PaymentRequests} from "../src/base/PaymentRequests.sol";

/// @notice Fixed test vector for the EIP-712 digest. The frontend checks the same value in
///         `frontend/test/request.test.ts`: if the typehash or the domain changes, both tests fail.
contract TruekaRouterVectorTest is Test {
    address constant CONTRACT = 0x000000000000000000000000000000000000bEEF;
    bytes32 constant EXPECTED_DIGEST = 0x922c56da5d122bea22db2aeea2f99fb1212fd51807ad1afff80cce7106885b59;

    function test_Digest_FixedVector() public {
        vm.chainId(42161);
        deployCodeTo(
            "TruekaRouter.sol:TruekaRouter",
            abi.encode(address(1), address(2), address(3), address(4), address(5), address(6)),
            CONTRACT
        );

        PaymentRequests.PaymentRequest memory req = PaymentRequests.PaymentRequest({
            recipient: 0x70997970C51812dc3A010C7d01b50e0d17dc79C8,
            tokenOut: 0xaf88d065e77c8cC2239327C5EDb3A432268e5831,
            amountOut: 5_000_000,
            paymentRef: bytes32("ORD-2026-0001"),
            expiry: 1_800_000_000,
            singleUse: true
        });

        assertEq(TruekaRouter(payable(CONTRACT)).hashPaymentRequest(req), EXPECTED_DIGEST);
    }
}
