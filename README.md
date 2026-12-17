# Trueka · Contracts

[![CI](https://github.com/edumar111/trueka-contract/actions/workflows/test.yml/badge.svg)](https://github.com/edumar111/trueka-contract/actions/workflows/test.yml)
![Solidity](https://img.shields.io/badge/Solidity-0.8.24-363636)
![Foundry](https://img.shields.io/badge/Foundry-forge-orange)
![Coverage](https://img.shields.io/badge/coverage-100%25-brightgreen)
![Mutation](https://img.shields.io/badge/mutation-99.6%25-brightgreen)
![Slither](https://img.shields.io/badge/Slither-0%20findings-brightgreen)
![License](https://img.shields.io/badge/license-MIT-blue)

Smart contracts for **Trueka**, a non-custodial payment gateway on **Arbitrum**: *pay with any token, at the best price, with no custody, no sign-up and no one able to block you.*

The merchant signs a payment request off-chain (**EIP-712**, no gas) with the exact amount and token it wants to receive. The customer pays it with whatever they hold: the same token, another ERC-20 or native ETH. **Uniswap V3** converts in the same transaction (`exactOutput`), the merchant receives exactly what it asked for and any leftover goes back to the payer. A fixed **0.10% fee** applies only when there is a conversion.

**Non-custodial:** funds enter and leave in the same transaction; the contract never ends a transaction holding tokens or ETH (invariant I-1). No owner, no proxy, no upgrades.

🖥️ **Demo (testnet):** [trueka.linkventas.com](https://trueka.linkventas.com), connected to Arbitrum Sepolia.

---

## By the numbers

| | |
|---|---|
| Scope | **466 nSLOC** (contracts, libraries and interfaces); deployed bytecode 11,310 bytes (46% of the EIP-170 limit) |
| Tests | **113 tests + 9 invariants**: unit, fuzz (1,000 runs), fixed EIP-712 vector, deploy script, real Permit2 bytecode, and fork tests against Arbitrum One and Arbitrum Sepolia |
| Invariants | **9 properties** (I-1…I-9) over 256 random sequences × 100 calls of the 5 payment types, cancellations, pauses, treasury changes and time jumps |
| `src/` coverage | **100%** of lines, statements, branches and functions ([report](docs/audit/coverage.md)) |
| Mutation testing | Gambit, 701 mutants (267 valid): **99.6%**, 100% of non-equivalent mutants killed ([report](docs/audit/mutation-testing.md)) |
| Static analysis | Slither **0**, Aderyn **0**, forge lint **0**; every justified false positive documented inline ([report](docs/audit/static-analysis.md)) |
| Audit package | Scope, roles, trust assumptions, invariants, accepted risks and fixed findings ([`docs/audit/`](docs/audit/README.md)) |

## Deployment

**Arbitrum Sepolia** (`421614`), source verified on **Arbiscan** and **Sourcify** (`exact_match`). Full record and deploy logs in [`deployments/`](deployments/).

| Contract | Address |
|---|---|
| `TruekaRouter` | [`0x0c30073a039f336b3D993e488EB7920A22A710C4`](https://sepolia.arbiscan.io/address/0x0c30073a039f336b3D993e488EB7920A22A710C4#code) · [Sourcify](https://repo.sourcify.dev/421614/0x0c30073a039f336b3D993e488EB7920A22A710C4) |

Treasury and guardian are two different addresses (enforced by the deploy script). **Arbitrum One:** after the external audit.

---

## Features

| Function | Description |
|---|---|
| `payRequest` | Pays a signed request with the same token. No swap, no fee. |
| `swapAndPayRequest` | Pays with another ERC-20: `exactOutput` swap on Uniswap V3 (single or multi-hop path), bounded by `amountInMax`. |
| `swapETHAndPayRequest` | Pays with native ETH: wraps to WETH, swaps, refunds the leftover in ETH. No approval needed. |
| `payRequestWithPermit2` / `swapAndPayRequestWithPermit2` | Same as above, authorized with a **Permit2** signature instead of an `approve` (signature + 1 transaction). |
| `cancelPaymentRequest` | The merchant cancels its own request (also while paused). |
| `isPaid` / `paymentStatus` / `quoteSwapAndPay` | Read-only: request status and the input needed for a swap (QuoterV2 via `eth_call`). |
| Guardian | `pause` (≤ 7 days, 3-day cooldown), `proposeTreasury` / `acceptTreasury` (48 h timelock), `renounceGuardian` (irreversible). It **cannot** move funds, change the fee, the router or WETH, block an address, or upgrade code. |

**Payment requests (EIP-712, domain `Trueka` v1):** unique reference, exact amount, token, recipient, expiration and single-use or reusable. Duplicate payments are rejected. Signatures are checked with **ECDSA first and then ERC-1271**, so both smart wallets (e.g. a Safe) and EIP-7702-delegated accounts (which have code but sign as an EOA) work as merchants.

Every payment emits a single event: `Payment(paymentRef, payer, recipient, tokenIn, tokenOut, amountIn, amountOut, fee)`.

## Architecture

```
TruekaRouter  is  ReentrancyGuard, PaymentRequests, SwapSettlement, EmergencyGuardian
                         │                 │                │                │
                         │          EIP712 + signatures Uniswap V3 +     pause / treasury
                         │          + paymentStatus    WETH + Permit2    / renounce
                         └────────── all inherit TruekaErrors ──────────────┘
```

```
src/
├── TruekaRouter.sol              public API: the 5 payment functions (nonReentrant, whenNotPaused) and the Payment event
├── base/PaymentRequests.sol      EIP-712 requests, signature validation (ECDSA → ERC-1271), per-request state, cancellation
├── base/SwapSettlement.sol       funds (ERC-20 / ETH / Permit2), exactOutput swap, fee split before refunding the leftover
├── base/EmergencyGuardian.sol    time-boxed pause, treasury timelock, irreversible renounce
├── base/TruekaErrors.sol         custom errors
├── libraries/UniswapV3Path.sol   path validation and reversed encoding for exactOutput
└── interfaces/                   subsets of SwapRouter02, QuoterV2, WETH9 and Permit2
```

Key design decisions:
- **Every payment is against a signed request:** open payments were removed to shrink the attack surface ([decision](docs/decision-open-payments.md)).
- **Fee split before refunding** and checks-effects-interactions everywhere; the router allowance always returns to 0 (invariant I-2).
- **ETH payments** start the path at WETH; `receive()` only accepts ETH from WETH, so ETH sent by mistake reverts.
- **Never transfers 0** (fee or leftover), for tokens that revert on zero transfers.

---

## Security

The audit package is in [`docs/audit/`](docs/audit/README.md):

1. [Auditor package](docs/audit/README.md): scope, architecture, roles and trust assumptions, invariants, accepted risks, findings fixed during development.
2. [Static analysis](docs/audit/static-analysis.md): Slither, Aderyn and forge lint, with the resolution of each finding.
3. [Mutation testing](docs/audit/mutation-testing.md): the first pass left 18 survivors that revealed untested behavior; 17 were closed with new tests, 1 is equivalent.
4. [Coverage](docs/audit/coverage.md).
5. [Emergency guardian design](docs/guardian-security.md) and [pre-audit preparation](docs/pre-audit.md).
6. [Source verification: Arbiscan vs Sourcify](docs/contract-verification.md).

| Invariant | |
|---|---|
| I-1 | The contract never ends a transaction with a token or ETH balance |
| I-2 | The contract's allowance to the router is always 0 |
| I-3 | A `Paid` request never changes state; a `Cancelled` one never becomes `Paid` |
| I-4 | Merchants' proceeds + fees = exact sum of `amountOut` |
| I-5 | Treasuries receive exactly 0.10% of each swap payment and 0 of non-swap payments |
| I-6 | The payer is never charged more than its maximum (`amountInMax`, `msg.value` or the permit amount) |
| I-7 | A single-use request is paid at most once, through any combination of functions |
| I-8 | While paused, no payment executes |
| I-9 | The treasury only changes via `acceptTreasury`, with a pending proposal and after the timelock |

Notable findings fixed during development: OpenZeppelin's `SignatureChecker` uses **only ERC-1271** when the address has code, which rejected EIP-7702-delegated merchants (fixed with ECDSA → ERC-1271); an ETH refund that happened before the split (reordered to CEI); and 17 mutation survivors closed with tests without touching `src/`.

> The contract is frozen at **`v1.0.2-audit-candidate`**. This analysis does not replace an external audit, which is mandatory before handling real funds on mainnet.

---

## Usage

Requirements: [Foundry](https://getfoundry.sh/).

```shell
git clone --recurse-submodules https://github.com/edumar111/trueka-contract.git
cd trueka-contract
forge build
forge test                                    # everything, including Arbitrum One / Sepolia forks (public RPCs)
forge test --no-match-contract Fork           # unit, fuzz and invariants only, no network
forge test --mc TruekaInvariantsTest          # invariants I-1..I-9 with per-action metrics
forge coverage --ir-minimum --no-match-coverage '(test|script|mocks)' --report summary
slither .                                     # uses slither.config.json
./scripts/mutation.sh                         # Gambit mutation testing (see docs/audit/mutation-testing.md)
```

Optional variables for fork tests: `ARBITRUM_RPC_URL`, `ARBITRUM_FORK_BLOCK` (reproducible block; needs an archive RPC) and `ARBITRUM_SEPOLIA_RPC_URL`.

Guided deploy to Arbitrum Sepolia (config and balance checks, clean tree, tests, simulation, typed confirmation, on-chain parameter checks, verification on Arbiscan and Sourcify, record in `deployments/`):

```shell
cp .env.example .env              # TREASURY, GUARDIAN, ETHERSCAN_API_KEY, Foundry keystore account
./scripts/deploy-sepolia.sh --dry-run
./scripts/deploy-sepolia.sh       # also: --resume
```

The private key lives encrypted in the Foundry keystore, never in files. Uniswap V3 and WETH addresses are chosen per network in [`script/Deploy.s.sol`](script/Deploy.s.sol) (Arbitrum One and Sepolia); on any other network `SWAP_ROUTER`, `QUOTER` and `WETH` are required.

Dependencies (submodules pinned in `foundry.lock`): OpenZeppelin Contracts `v5.2.0` and forge-std `v1.18.0`.

## Documentation

Design and development documents are in [`docs/`](docs/): [how payments work](docs/how-payments-work.md), [merchant integration guide](docs/merchant-integration.md), [initial analysis](docs/analysis.md), and one plan per iteration with its acceptance criteria and findings: [`swapAndPay` + Uniswap V3 + signed requests](docs/plan-development.md), [ETH payments](docs/plan-eth-payments.md), [Permit2](docs/plan-permit2.md), [modular refactor](docs/plan-refactor.md), [removing open payments](docs/plan-remove-open-payments.md), [guardian and pre-audit](docs/plan-guardian-and-pre-audit.md), [mutation testing](docs/plan-mutation-testing.md) and [Arbitrum Sepolia deployment](docs/plan-arbitrum-sepolia.md).

The dApp (merchant panel and payment page, static Vite + React + viem, no backend) lives in a separate repository.

## Roadmap

- External audit and public report; bug bounty.
- Arbitrum One deployment with Safe multisigs as treasury and guardian, and a capped-amount pilot.
- Guardian renounce after the pilot, leaving the contract fully immutable.

## License

[MIT](LICENSE)
