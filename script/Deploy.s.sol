// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TruekaRouter} from "../src/TruekaRouter.sol";

/// @notice Deploys TruekaRouter.
/// @dev Environment variables:
///      TREASURY     (required) treasury address (Safe multisig in production)
///      SWAP_ROUTER  (optional) Uniswap V3 SwapRouter02
///      QUOTER       (optional) Uniswap V3 QuoterV2
///      WETH         (optional) Wrapped Ether
///      PERMIT2      (optional) Uniswap Permit2; defaults to the canonical address
///      GUARDIAN     (optional) Emergency guardian (Safe multisig other than the treasury);
///                              if unset, deploys WITHOUT a guardian (contract immutable from the start)
///
///      SWAP_ROUTER, QUOTER and WETH have defaults only on Arbitrum One (42161) and Arbitrum Sepolia
///      (421614), selected by block.chainid. On any other network they are required, so we never deploy
///      with another network's addresses by mistake.
///
///      forge script script/Deploy.s.sol --rpc-url <rpc> --broadcast --account <keystore>
contract Deploy is Script {
    uint256 constant ARBITRUM_ONE = 42_161;
    uint256 constant ARBITRUM_SEPOLIA = 421_614;

    // Arbitrum One (Uniswap v3 docs: Arbitrum deployments)
    address constant ARBITRUM_SWAP_ROUTER_02 = 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45;
    address constant ARBITRUM_QUOTER_V2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;
    address constant ARBITRUM_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;

    // Arbitrum Sepolia (Uniswap v3 docs; verified on-chain on 2026-12-17, see docs/plan-arbitrum-sepolia.md)
    address constant SEPOLIA_SWAP_ROUTER_02 = 0x101F443B4d1b059569D643917553c771E1b9663E;
    address constant SEPOLIA_QUOTER_V2 = 0x2779a0CC1c3e0E44D2542EC3e79e3864Ae93Ef0B;
    address constant SEPOLIA_WETH = 0x980B62Da83eFf3D4576C647993b0c1D7faf17c73;

    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    /// @notice Default addresses for the given network; address(0) if the network is unknown.
    function defaults(uint256 chainId) public pure returns (address swapRouter, address quoter, address weth) {
        if (chainId == ARBITRUM_ONE) return (ARBITRUM_SWAP_ROUTER_02, ARBITRUM_QUOTER_V2, ARBITRUM_WETH);
        if (chainId == ARBITRUM_SEPOLIA) return (SEPOLIA_SWAP_ROUTER_02, SEPOLIA_QUOTER_V2, SEPOLIA_WETH);
        return (address(0), address(0), address(0));
    }

    function run() external returns (TruekaRouter trueka) {
        (address defRouter, address defQuoter, address defWeth) = defaults(block.chainid);
        address treasury = vm.envAddress("TREASURY");
        address swapRouter = vm.envOr("SWAP_ROUTER", defRouter);
        address quoter = vm.envOr("QUOTER", defQuoter);
        address wethAddress = vm.envOr("WETH", defWeth);
        address permit2Address = vm.envOr("PERMIT2", PERMIT2);
        address guardian = vm.envOr("GUARDIAN", address(0));
        require(
            swapRouter != address(0) && quoter != address(0) && wethAddress != address(0),
            "Unknown network: set SWAP_ROUTER, QUOTER and WETH"
        );
        // The guardian can pause and propose a new treasury: if it were the same account, a single compromised
        // key would be enough to divert the fees (after the timelock).
        require(guardian != treasury, "GUARDIAN must differ from TREASURY");

        vm.startBroadcast();
        trueka = new TruekaRouter(swapRouter, quoter, treasury, wethAddress, permit2Address, guardian);
        vm.stopBroadcast();

        console2.log("TruekaRouter:", address(trueka));
        console2.log("Treasury:    ", treasury);
        console2.log("Guardian:    ", guardian);
        if (guardian == address(0)) console2.log("WARNING: deployed WITHOUT guardian (no pause, no treasury change)");
        console2.log("SwapRouter02:", swapRouter);
        console2.log("QuoterV2:    ", quoter);
        console2.log("WETH:        ", wethAddress);
        console2.log("chainId:     ", block.chainid);
        // On Arbitrum, block.number returns an approximate Ethereum (L1) block number, NOT the L2 block:
        // the deployment block for the history (VITE_*_FROM_BLOCK) is taken from the transaction receipt
        // (broadcast/Deploy.s.sol/<chainId>/run-latest.json, receipts[0].blockNumber; see scripts/deploy-sepolia.sh).
        console2.log("block.number (L1 on Arbitrum):", block.number);
    }
}
