// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";

/// @notice The deploy script picks the Uniswap V3 and WETH addresses for the network and never uses another network's.
contract DeployScriptTest is Test {
    Deploy deployer;

    function setUp() public {
        deployer = new Deploy();
    }

    function test_Defaults_ArbitrumOne() public view {
        (address router, address quoter, address weth) = deployer.defaults(42_161);
        assertEq(router, 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45);
        assertEq(quoter, 0x61fFE014bA17989E743c5F6cB21bF9697530B21e);
        assertEq(weth, 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1);
    }

    function test_Defaults_ArbitrumSepolia() public view {
        (address router, address quoter, address weth) = deployer.defaults(421_614);
        assertEq(router, 0x101F443B4d1b059569D643917553c771E1b9663E);
        assertEq(quoter, 0x2779a0CC1c3e0E44D2542EC3e79e3864Ae93Ef0B);
        assertEq(weth, 0x980B62Da83eFf3D4576C647993b0c1D7faf17c73);
    }

    function test_Defaults_UnknownNetworkIsEmpty() public view {
        (address router, address quoter, address weth) = deployer.defaults(1);
        assertEq(router, address(0));
        assertEq(quoter, address(0));
        assertEq(weth, address(0));
    }

    function test_Run_RevertsOnUnknownNetworkWithoutAddresses() public {
        vm.chainId(31_337); // network without defaults (e.g. the local fork)
        vm.setEnv("TREASURY", vm.toString(makeAddr("treasury")));
        vm.expectRevert(bytes("Unknown network: set SWAP_ROUTER, QUOTER and WETH"));
        deployer.run();
    }
}
