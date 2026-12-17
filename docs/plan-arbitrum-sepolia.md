# Plan: deploy and test Trueka on Arbitrum Sepolia (testnet)

## 1. Goal

Test Trueka **end to end with real phones and without real money**, before the audit and the mainnet pilot: the merchant signs the payment request, the customer scans the QR with the camera, taps "Open in MetaMask/Trust/Coinbase" and pays. The local fork does not work for this, because a phone cannot reach `127.0.0.1`.

**The contract does not change**: the same code (tag `v1.0.2-audit-candidate`) is deployed on another network.

## 2. Arbitrum Sepolia addresses (chainId 421614), verified on 2026-12-17

Verified in **two sources**: the official documentation (Uniswap: developers.uniswap.org → v3 Arbitrum deployments; Circle: developers.circle.com → USDC contract addresses) and **on the blockchain itself** (public RPC `https://sepolia-rollup.arbitrum.io/rpc`).

| Contract | Address | On-chain verification |
|---|---|---|
| UniswapV3Factory | `0x248AB79Bbb9bC29bB72f7Cd42F17e054Fc40188e` | Has code (24,535 bytes) |
| SwapRouter02 | `0x101F443B4d1b059569D643917553c771E1b9663E` | Code; `factory()` and `WETH9()` match |
| QuoterV2 | `0x2779a0CC1c3e0E44D2542EC3e79e3864Ae93Ef0B` | Code; `factory()` and `WETH9()` match |
| WETH | `0x980B62Da83eFf3D4576C647993b0c1D7faf17c73` | Code; symbol `WETH` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` (the same on every network) | `DOMAIN_SEPARATOR()` = the one computed for chainId 421614 |
| Test USDC (Circle) | `0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d` | Symbol `USDC`, 6 decimals |

**Test liquidity (Uniswap V3):** there are WETH/USDC pools in all 4 fee tiers. The 0.3% one has ~8,571 USDC and ~1.03 WETH. Real quote: **5 USDC ≈ 0.00082 WETH** (0.3% fee). Payments with conversion from ETH/WETH work for small amounts.

## 3. Changes

### 3.1 Deployment (`script/Deploy.s.sol`)
- Default addresses are chosen **according to the network** (`block.chainid`): Arbitrum One (42161) or Arbitrum Sepolia (421614). On any other network they are required via environment variables. This way it is impossible to deploy on Sepolia with mainnet addresses by mistake.
- The `GUARDIAN != TREASURY` validation and the current logs (including the deployment block) are kept.

### 3.2 Frontend
- New **Arbitrum Sepolia** network in `lib/config.ts`: viem chain, RPC (`VITE_ARBITRUM_SEPOLIA_RPC_URL`, the public one by default), explorer `https://sepolia.arbiscan.io`, test tokens (Circle USDC and WETH), contract address (`VITE_TRUEKA_ARBITRUM_SEPOLIA`) and deployment block (`VITE_TRUEKA_ARBITRUM_SEPOLIA_FROM_BLOCK`).
- Default panel network: local fork if configured; otherwise, Arbitrum Sepolia if configured; otherwise, Arbitrum One. With several networks configured, the panel already offers the selector.
- The payment page uses the network carried by the payment request link (unchanged).
- `.env.example` with the new variables.

### 3.3 Tests
- **Arbitrum Sepolia fork** (`test/TruekaRouter.sepoliaFork.t.sol`): deploys TruekaRouter with the Sepolia addresses and runs, against the real testnet contracts and pools:
  - payment of a payment request with **native ETH** (WETH → USDC);
  - payment with **USDC directly** (`payRequest`) and with **Permit2** (`payRequestWithPermit2`);
  - the fee reaches the treasury and the contract ends with no balance.
  This checks that the contract works with the Sepolia addresses **before** deploying for real.
- Frontend: unit tests for the new network's configuration; regression of unit, integration and E2E tests.

### 3.4 Documentation (README)
Step-by-step guide:
1. **Own deployment wallet** with Arbitrum Sepolia ETH (faucet or bridge from Ethereum Sepolia), imported into the Foundry keystore (`cast wallet import`). Anvil's public keys are never used.
2. **Treasury and guardian**: two different test addresses.
3. **Deploy**: `TREASURY=… GUARDIAN=… forge script script/Deploy.s.sol --rpc-url https://sepolia-rollup.arbitrum.io/rpc --account <keystore> --broadcast`.
4. **Configure the frontend** with the address and the deployment block.
5. **Open it from the phone**: serve the frontend on the local network (`npm run dev -- --host`, accessing from the phone with the computer's IP) or publish the build.
6. **Test funds**: Sepolia ETH for gas and payments; test USDC from the Circle faucet (faucet.circle.com).
7. **Phone test checklist** (payment request, per-wallet links, payment in USDC, Permit2 and ETH, history, guardian pause).

## 4. What the user does (not me)

- Create and fund the **deployment wallet** and choose the **treasury** and **guardian**. They are the user's own keys; I neither generate nor handle them.
- **Run the deployment** (signing with their wallet). I provide the script, the exact command and the tests that validate it beforehand.

## 5. Acceptance criteria
- [x] `Deploy.s.sol` chooses the addresses according to the network and rejects unknown networks without variables (`test/Deploy.t.sol`).
- [x] Arbitrum Sepolia fork green (ETH, USDC directly and Permit2).
- [x] Frontend with Arbitrum Sepolia; unit, integration and E2E green; `tsc` and `vite build` clean.
- [x] README with the deployment guide and the phone test checklist.
- [ ] Real deployment on Arbitrum Sepolia (run by the user with their wallet: `scripts/deploy-sepolia.sh`).

## 6. Findings during implementation

- **Deployment block on Arbitrum:** `block.number` returns an approximate Ethereum L1 block (e.g. 12,356,995 versus 338,480,125 on L2). Using it as `FROM_BLOCK` would make the history scan ~326 million extra blocks. `scripts/deploy-sepolia.sh` takes the block from the receipt (L2), and `Deploy.s.sol` labels its log as L1. This also affects mainnet; the README documents it.
- `dev-fork.sh` and `e2e.sh` (local fork, chainId 31337) now pass the Arbitrum One addresses explicitly, because the script no longer assumes any network.
- Deployment simulation against real Arbitrum Sepolia (without `--broadcast`): it chooses the correct addresses, ~3.39 M gas. Full deployment with `deploy-sepolia.sh` tested on a local Sepolia fork: correct address and L2 block.
