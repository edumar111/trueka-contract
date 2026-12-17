# Static analysis report

**Scope:** `src/` (excluding `lib/`, `test/` and `script/`) · **Date:** 2026-12-17

## 1. Tools

| Tool | Version | Result |
|---|---|---|
| **Slither** (Trail of Bits) | 0.11.6, 102 detectors, 28 contracts analyzed | **9 findings → 0 open** (all false positives or intended behavior, justified in the code) |
| **forge lint** | Foundry 1.10.1 | **0 warnings** (each exception is justified in the code) |
| **Aderyn** (Cyfrin) | 0.6.8, 88 detectors, 9 files (466 nSLOC) | **2 findings (low) → 0 open** (justified in the code), see section 4 |

How to reproduce Slither:

```bash
python3 -m venv .venv && .venv/bin/pip install slither-analyzer
.venv/bin/slither . --filter-paths "lib/|test/|script/" --exclude-dependencies
```

## 2. Slither findings and their resolution

| # | Detector | Impact / confidence | Location | Resolution |
|---|---|---|---|---|
| S-1 | `arbitrary-send-eth` | High / Medium | `SwapSettlement._swapAndSettle`: `msg.sender.call{value: refund}` | **False positive.** The recipient is always `msg.sender`, and the amount is only the unused part of the ETH the payer itself sent (`msg.value − amountIn`). There is no way to direct ETH to a third party or to move someone else's ETH: the contract does not hold ETH (invariant I-1) |
| S-2 | `unused-return` | Medium / Medium | `PaymentRequests._isValidSignature`: `ECDSA.tryRecover` | **False positive.** The third return value only details the error; `err` is checked (`err == NoError`) |
| S-3 | `unused-return` | Medium / Medium | `SwapSettlement.quoteSwapAndPay`: `quoter.quoteExactOutput` | **Intentional.** Only `amountIn` matters; post-swap prices, ticks and the gas estimate are not used. It is a query function (via `eth_call`) |
| S-4…S-8 | `timestamp` | Low / Medium | `isPaused`, `pause`, `acceptTreasury`, `_checkDeadline`, `_useRequest` | **Intentional.** Windows of minutes (payer deadline, payment request expiry) or days (7-day pause, 3-day cooldown, 48 h timelock). A variation of a few seconds in the Arbitrum sequencer's timestamp does not affect any decision |
| S-9 | `low-level-calls` | Informational / High | `SwapSettlement._swapAndSettle`: ETH refund | **Necessary.** A `call` without a gas limit lets smart wallets (Safe, EIP-7702 accounts) receive the refund. The result is checked (`EthTransferFailed`). It is the last operation, with `nonReentrant` and following checks-effects-interactions |

Each justification lives in the code, next to the line, with `// slither-disable-start <detector>` / `// slither-disable-end <detector>`. Blocks are used instead of `disable-next-line` because `forge lint` requires its own comment to sit immediately above the line.

## 3. `forge lint` exceptions

| Rule | Where | Reason |
|---|---|---|
| `reentrancy-events` | `TruekaRouter._emitPayment` (single emission point of `Payment`) | The event depends on `amountIn`, which is only known after the swap; all entry points are `nonReentrant` |
| `reentrancy-no-eth` | Swap in `_swapAndSettle`; `weth.withdraw` | Calls to immutable, trusted contracts (SwapRouter02, WETH); state (`paymentStatus`) is written before; `nonReentrant` |
| `reentrancy-eth` | ETH refund | See S-9 |
| `block-timestamp` | See S-4…S-8 | See S-4…S-8 |
| `unused-return` | `quoteSwapAndPay` | See S-3 |
| `locked-ether` | `SwapSettlement` (`receive`) | `receive()` only accepts ETH from WETH (the unwrapped leftover), and that ETH is refunded to the payer in the same transaction |
| `missing-zero-check` | `EmergencyGuardian` constructor (`guardian_`) | `address(0)` is valid on purpose: it deploys the contract without a guardian |

## 4. Aderyn findings and their resolution

Summary: **0 high, 2 low**. None required code changes: only comments were added, and the deployed bytecode without metadata is identical before and after (`forge inspect src/TruekaRouter.sol:TruekaRouter deployedBytecode --no-metadata | shasum` → `d2536d5e4ff7bb23134e667ac70b2c7bebdc59ac`).

| # | Detector | Impact | Location | Resolution |
|---|---|---|---|---|
| A-1 | `large-numeric-literal` | Low | `SwapSettlement.BPS_DENOMINATOR = 10_000` | **Style, kept.** Basis points are conventionally written as `10_000`; `1e4` would be less readable and the value is the same |
| A-2 | `state-no-address-check` | Low | `EmergencyGuardian` constructor: `guardian = guardian_` | **Intentional.** `address(0)` is a valid value: it deploys the contract without a guardian (same case as the `forge lint` `missing-zero-check` exception, section 3). `treasury_` is validated (`ZeroAddress`) |

Each justification lives in the code, above the line, with `// aderyn-ignore-next-line(<detector>)`. None of those lines has a `forge lint` comment, so there is no placement conflict.

After adding the comments, the following was verified: Aderyn 0 findings, Slither 0 results and `forge lint` 0 warnings.

### How it was installed and how to reproduce

The official v0.6.8 release does not publish macOS binaries, and the npm package `aderyn` (0.0.1) is not the official one, so it was built from the official repository, pinning the tag and the `Cargo.lock`. The tag needs the *nightly* toolchain pinned by its `rust-toolchain.toml` (with stable Rust it fails because of `#![feature(...)]`):

```bash
rustup toolchain install nightly-2025-09-20 --profile minimal
cargo +nightly-2025-09-20 install --git https://github.com/Cyfrin/aderyn --tag aderyn-v0.6.8 --locked aderyn
aderyn . -s src -o aderyn-report.md
```

In CI (Linux) the official installer (`cyfrinup`) or Cyfrin's GitHub Action can also be used.
