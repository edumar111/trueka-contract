# Trueka: auditor package

> Audit candidate version: tag **`v1.0.2-audit-candidate`** (same contract as `v1.0.0-audit-candidate`, plus Aderyn, mutation testing, their tests and this documentation). Compiler: solc **0.8.24**, `via_ir = true`, optimizer with 200 runs. Target network: **Arbitrum One**.

## 1. What Trueka is

A non-custodial **signed payment request** gateway built on Uniswap V3. The merchant signs (EIP-712) a payment request with an exact amount, token, reference, expiry and whether it is single-use. The customer pays it with the same token, with another token (converted on Uniswap V3) or with native ETH, authorizing via `approve` or a Permit2 signature. The merchant receives exactly what was requested, minus a 0.10% fee on payments that involve a conversion. The contract has **no owner and no proxy**; it has an **emergency guardian** with limited, temporary and renounceable powers.

## 2. Scope

| File | nSLOC | Responsibility |
|---|---|---|
| `src/TruekaRouter.sol` | 111 | Public API: the 5 payment functions and the `Payment` event; composes the modules |
| `src/base/PaymentRequests.sol` | 76 | Signed payment requests: EIP-712, signature validation (ECDSA → ERC-1271), status, cancellation |
| `src/base/SwapSettlement.sol` | 106 | Funds: collection (ERC-20 / ETH / Permit2), exactOutput swap, fee, refunds, quoting |
| `src/base/EmergencyGuardian.sol` | 87 | Temporary pause, timelocked treasury change, renunciation |
| `src/base/TruekaErrors.sol` | 21 | Shared errors |
| `src/libraries/UniswapV3Path.sol` | 17 | Validation and encoding of the reversed path |
| `src/interfaces/*.sol` | 48 | Subsets of SwapRouter02, QuoterV2, WETH9 and Permit2 |
| **Total** | **466** | Deployed bytecode: 11,310 bytes (46% of the EIP-170 limit) |

**Out of scope:** `lib/` (OpenZeppelin v5.2.0, forge-std), `test/`, `script/` and the dApp (separate repository).

## 3. Architecture

```
TruekaRouter  is  ReentrancyGuard, PaymentRequests, SwapSettlement, EmergencyGuardian
                         │                 │                │                │
                         │          EIP712 + signatures Uniswap V3 +     pause / treasury
                         │          + paymentStatus    WETH + Permit2    / renounce
                         └───────── all inherit TruekaErrors ───────────────┘
```

### External functions

| Function | Who | Moves funds | Notes |
|---|---|---|---|
| `payRequest` | Customer | Yes | Same token, no fee, no swap |
| `swapAndPayRequest` | Customer | Yes | Another token → exactOutput swap; prior `approve` |
| `swapETHAndPayRequest` | Customer | Yes | Native ETH → WETH → swap; leftover refunded in ETH |
| `payRequestWithPermit2` | Customer | Yes | Permit2 transfers directly from the customer to the merchant |
| `swapAndPayRequestWithPermit2` | Customer | Yes | Permit2 pulls the maximum; swap; leftover refunded |
| `cancelPaymentRequest` | Merchant | No | Only its own references; works while paused |
| `quoteSwapAndPay` | Anyone (`eth_call`) | No | Uses QuoterV2 |
| `pause` / `unpause` | Guardian | No | Pause ≤ 7 days, 3-day cooldown |
| `proposeTreasury` / `cancelTreasury` | Guardian | No | 48 h timelock |
| `acceptTreasury` | Anyone | No | Only after the timelock |
| `renounceGuardian` | Guardian | No | Irreversible; ends the pause and cancels the proposal |

## 4. Roles and trust assumptions

| Actor | Trust | Can | Cannot |
|---|---|---|---|
| **Merchant** (`recipient`) | None over third parties | Sign payment requests to itself, cancel its own | Charge more than the customer authorizes |
| **Customer** | None | Pay signed payment requests with its own funds | Mark a payment request as paid without paying it, pay a single-use request twice |
| **Guardian** (Safe multisig) | Limited and temporary | Pause ≤ 7 days, propose a treasury (48 h), renounce | Move funds, change the fee, the router, WETH or Permit2, block an address, upgrade code, transfer the role |
| **Treasury** (Safe, distinct from the guardian) | Only receives fees | — | — |
| **Uniswap V3** (SwapRouter02, QuoterV2, pools) | **Assumed correct** | — | — |
| **Permit2** and **WETH9** | **Assumed correct** | — | — |
| **Arbitrum sequencer** | Assumed available and with reasonable timestamps | — | — |

`Deploy.s.sol` requires the guardian to be different from the treasury.

## 5. Invariants

Implemented in `test/invariant/` (handler with random sequences of the 5 payment types, cancellations, pauses, treasury changes and time jumps, using the real Permit2 bytecode). **All passing: 256 sequences × 100 calls.**

| # | Invariant |
|---|---|
| I-1 | The contract never ends a transaction holding a balance of any token or ETH |
| I-2 | The contract's allowance to the router is always 0 |
| I-3 | A `Paid` request never changes status; a `Cancelled` one never becomes `Paid` |
| I-4 | Amounts received by merchants + fees = exact sum of `amountOut` |
| I-5 | Treasuries receive exactly 0.10% of each swap payment and 0 of payments without a swap |
| I-6 | The payer is never charged more than its maximum (`amountInMax`, `msg.value` or the permit amount) |
| I-7 | A single-use request is paid at most once, through any combination of functions |
| I-8 | While the contract is paused, no payment executes |
| I-9 | The treasury only changes via `acceptTreasury`, with a pending proposal and after the timelock |

## 6. Tests and coverage

| Suite | Tests | What it covers |
|---|---|---|
| `TruekaRouter.t.sol` | 26 | Settlement: fee, refund, path, validations, fuzzing |
| `TruekaRouter.requests.t.sol` | 28 | Signed payment requests: EIP-712, single-use, reusable, cancellation, ERC-1271, EIP-7702 |
| `TruekaRouter.eth.t.sol` | 12 | Native ETH: refund, `receive`, payer that rejects ETH, fuzzing |
| `TruekaRouter.permit2.t.sol` | 13 | Real Permit2 (fixture): signature, spender, nonce, expiry, amount, different sender |
| `TruekaRouter.guardian.t.sol` | 20 | Pause, cooldown, treasury timelock, renunciation, deployment without a guardian, clean getter state |
| `TruekaRouter.zero.t.sol` | 3 | Never transfers 0 (fee or leftover): tokens that revert on zero transfers, payer without `receive` |
| `TruekaRouter.vector.t.sol` | 1 | Fixed EIP-712 digest vector (shared with the frontend) |
| `TruekaRouter.fork.t.sol` | 11 | Arbitrum One fork: real V3 pools, real Permit2, ETH |
| `invariant/` | 9 invariants | Section 5 |

**Coverage of `src/`** (`forge coverage --ir-minimum`): **100% of lines, statements, branches and functions** across the 5 files containing logic. Details in [`coverage.md`](coverage.md).

**Mutation testing** (Gambit v1.0.6, 701 mutants, 267 valid): score **99.6%**, 100% of the non-equivalent ones. The first pass left 18 survivors, which revealed untested behaviors (zero transfers, guardian getter state, a spurious event); 17 were resolved with new tests and 1 is equivalent. Details in [`mutation-testing.md`](mutation-testing.md).

In addition, the frontend (separate repository) has unit tests, integration tests against the fork and a Chrome E2E test that walks through the full flow.

## 7. Static analysis

See [`static-analysis.md`](static-analysis.md): Slither with 0 open findings (9 justified), Aderyn 0.6.8 with 0 open (2 low justified) and `forge lint` with 0 warnings. The Aderyn justifications are comments only: the bytecode is identical to that of tag `v1.0.0-audit-candidate`.

## 8. Known and accepted risks

| Risk | Decision |
|---|---|
| Fee-on-transfer or rebasing tokens | **Not supported**: the payment reverts or the accounting does not balance. The frontend only offers USDC, USDT, DAI, WETH, ARB and ETH |
| Tokens or ETH sent directly to the contract by mistake | **They get stuck**: there is no rescue function (immutability decision). `receive()` rejects ETH that does not come from WETH |
| MEV / slippage | Bounded by `amountInMax` / `msg.value` / the permit amount, and by the payer's `deadline`. On Arbitrum the sequencer orders by arrival (FCFS) |
| Dependency on the Arbitrum sequencer | Accepted; forced inclusion via L1 exists |
| Guardian powers during the pilot | Can pause everyone (≤ 7 days); public commitment to renounce after the audit |
| Stablecoin issuers (USDC/USDT) can freeze addresses | Outside the protocol's control |
| Payer with delegated code (EIP-7702) that forwards the refunded ETH | Trueka refunds to `msg.sender`; whatever that code does is the account owner's responsibility |

## 9. Bugs and findings already fixed during development

| Finding | Fix | Details |
|---|---|---|
| OpenZeppelin's `SignatureChecker` uses **only ERC-1271** if the address has code, which rejected merchants with an EIP-7702 delegation | ECDSA is validated first, then ERC-1271 | Frontend plan (dApp repository), section 9 |
| Intermittently insufficient gas estimation (the V3 oracle costs ~4,700 more gas in a new second) | 25% gas margin in the frontend; measured with a test | `plan-permit2.md`, section 8 |
| ETH refund lost to an EIP-7702 "sweeper" on the test accounts | Environment issue; the scripts neutralize it | `plan-eth-payments.md`, section 7 |
| ETH refund before the fee split | Reordered to checks-effects-interactions | `plan-eth-payments.md`, section 7 |
| Permit2 `amount == 0` branch without a test | Test added (found by coverage) | This package |
| 17 surviving mutants (zero transfers, guardian getters, spurious event on renunciation) | Tests added; `src/` unchanged | [`mutation-testing.md`](mutation-testing.md) |

## 10. How to reproduce

```bash
git clone --recurse-submodules https://github.com/edumar111/trueka-contract.git && cd trueka-contract
forge build
forge test                                                   # unit, fuzzing, invariants and fork
forge coverage --ir-minimum --no-match-coverage '(test|script|mocks)' --report summary   # see coverage.md
slither .                                                    # uses slither.config.json
```

## 11. Pending before launch

- External audit, fix review and publication of the report.
- Bug bounty, verified deployment on Arbiscan and pilot with capped amounts.
- Guardian renunciation after the pilot period.
