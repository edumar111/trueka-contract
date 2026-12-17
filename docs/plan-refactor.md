# Development plan: contract refactor (modules + no duplication)

## 1. Motivation

`TruekaRouter.sol` has 541 lines (~330 of effective code) and a bytecode of 10.1 KB out of 24.5 KB (EIP-170). Size is **not** the problem. The problems are:

| Problem | Detail |
|---|---|
| Three responsibilities in one file | Signed payment requests (EIP-712, state, signatures) · swap execution and settlement (Uniswap, refunds) · payment methods (ERC-20, ETH, Permit2) |
| Duplicated validations | The `deadline` + path length + `TokenMismatch` + `_useRequest` block is repeated in 4 functions |
| Repeated 9-argument emits | 8 nearly identical `emit Payment(...)`, each with its own linter exception |

## 2. Goal

Separate responsibilities and remove duplication **without changing the external API or the behavior**:

- Same functions, same parameters, same events and errors (same selectors).
- Same EIP-712 domain (existing signatures remain valid).
- The frontend does not change.

## 3. New structure

```
src/
  TruekaRouter.sol             Public API: payment functions and Payment event. Composes the modules.
  base/
    TruekaErrors.sol           All errors in a single place (shared by the modules)
    PaymentRequests.sol        Signed payment requests: PaymentRequest struct, EIP-712, paymentStatus,
                               signature validation (ECDSA → ERC-1271), cancellation and queries
    SwapSettlement.sol         Execution: immutables (router, quoter, treasury, WETH, Permit2),
                               fund collection (ERC-20 / ETH / Permit2), exactOutput swap,
                               fee split, refunds, quoting and receive()
  libraries/
    UniswapV3Path.sol          Validation and encoding of the reversed exactOutput path
  interfaces/                  (unchanged)
```

Inheritance: `TruekaRouter is ReentrancyGuard, PaymentRequests, SwapSettlement`, and both modules inherit `TruekaErrors`.

| File | Responsibility | Who audits it most closely |
|---|---|---|
| `PaymentRequests.sol` | Merchant authorization | Cryptography: signatures, EIP-712, replay |
| `SwapSettlement.sol` | Movement of funds | DeFi: swaps, slippage, refunds, reentrancy |
| `TruekaRouter.sol` | Orchestration | That each entry point combines the two modules correctly |
| `UniswapV3Path.sol` | Pure function | Unit tests |

## 4. Removing duplication (B)

| Duplication | Solution |
|---|---|
| Signed payment request + path validation (4 times) | `_prepareSignedSwap(req, signature, tokens, deadline)` |
| Open payment with swap validation (2 times) | `_prepareOpenSwap(recipient, deadline)` |
| 9-argument `emit Payment(...)` (8 times) | `_emitPayment(...)`, with the payer implicit (`msg.sender`) |
| Path encoding | `UniswapV3Path.encodeExactOutput(tokens, fees)` |

## 5. How we verify that nothing changed

| Check | Criterion |
|---|---|
| **ABI** | Identical to the current one: functions, events and errors (compared ignoring only `internalType`, which changes because the struct now lives in `PaymentRequests`) |
| **Solidity tests** | The current 93 pass without changing their logic (only, if needed, the import path of a type) |
| **EIP-712 vector** | The fixed digest `0x922c…5b59` stays the same |
| **Gas** | `forge snapshot` before and after: no relevant increases (> 1%) in the payment functions |
| **Frontend** | Unit, integration against the fork and E2E in Chrome, without changing the frontend |
| **Quality** | `forge fmt --check` and `forge lint` clean |

## 6. Out of scope

- Removing open payments: that is decision C (`docs/decision-open-payments.md`).
- Audit preparation: that is D (`docs/pre-audit.md`).

## 7. Acceptance criteria
- [x] Module structure created.
- [x] Identical ABI (ignoring `internalType`).
- [x] 93 Solidity tests, integration and E2E green.
- [x] No relevant gas regressions.
- [x] `forge fmt --check` and `forge lint` clean.

## 8. Result

| File | Total lines | Effective code |
|---|---|---|
| `TruekaRouter.sol` (before: the whole contract) | 541 → **241** | ~333 → **141** |
| `base/PaymentRequests.sol` | 113 | 76 |
| `base/SwapSettlement.sol` | 173 | 110 |
| `base/TruekaErrors.sol` | 31 | 15 |
| `libraries/UniswapV3Path.sol` | 27 | 17 |

| Check | Result |
|---|---|
| ABI | **Identical**: 46 entries (functions, events and errors) |
| Solidity tests | 93/93; the EIP-712 vector did not change |
| Gas (82 tests compared) | Average change **+0.08%**; maximum +0.77% (deployment only); minimum −3.4% |
| Bytecode | 10,116 → 10,224 bytes (42% of the EIP-170 limit) |
| Frontend | No code changes; unit, integration (8/8) and E2E green |
| Linter exceptions for events | 8 → **1** (all emits go through `_emitPayment`) |

**Change in the tests:** Solidity does not allow accessing inherited types and errors through the child contract (`TruekaRouter.PaymentRequest`, `TruekaRouter.AlreadyPaid`), so the tests reference them from their module (`PaymentRequests.PaymentRequest`, `TruekaErrors.AlreadyPaid`). The selectors are the same; the test logic did not change.
