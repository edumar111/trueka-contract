# Mutation testing report

**Date:** 2026-12-17 · **Mutated commit:** `9fa3afa` (same `src/` as tag `v1.0.0-audit-candidate`) · Plan: [`../plan-mutation-testing.md`](../plan-mutation-testing.md)

## 1. What it measures

Coverage of `src/` is 100%: every line is executed by some test. Mutation testing measures whether the tests **detect** an error in those lines. Copies of the contract with a small error ("mutants") are generated, and the check is that some test fails.

## 2. Tool and method

| Item | Detail |
|---|---|
| Generator | **Gambit v1.0.6** (Certora), universal macOS binary from the official release `github.com/Certora/gambit`. SHA-256: `cf8b48e9dad8d10fa2ea7c5a4497fa3eda17eac2d77c653c2699872484aa1a01` (the release does not publish a hash to compare against) |
| Mutated files | `TruekaRouter.sol`, `PaymentRequests.sol`, `SwapSettlement.sol`, `EmergencyGuardian.sol`, `UniswapV3Path.sol` |
| Operators | Binary, assignment, `if`, expression deletion, unary and argument swap |
| Execution | `scripts/mutation.sh` + `scripts/mutation_runner.py`: 4 parallel workers, each with its own copy of the repo (without touching the working tree) |
| Suite per mutant | `forge test --no-match-contract Fork --fail-fast` (unit, fuzzing and invariants; 64 fuzz runs, 16×30 invariant runs) |
| Duration | ~75 minutes |

**Gambit validation disabled** (`skip_validate`): Gambit validates by compiling without `via_ir`, and the contract needs `via_ir`. Mutants that do not compile are discarded by `forge` (status "does not compile"). That is why there are many invalid ones: Gambit tries every operator without looking at types (for example, `tokens.length < 2` → `tokens.length + 2` inside an `if`).

## 3. Results

| File | Valid mutants | Killed | Survivors (1st pass) | Survivors (final) |
|---|---|---|---|---|
| `TruekaRouter.sol` | 29 | 29 | 0 | 0 |
| `PaymentRequests.sol` | 23 | 23 | 0 | 0 |
| `SwapSettlement.sol` | 87 | 84 | 3 | **1 (equivalent)** |
| `EmergencyGuardian.sol` | 81 | 66 | 15 | 0 |
| `UniswapV3Path.sol` | 47 | 47 | 0 | 0 |
| **Total** | **267** (of 701 generated; 434 do not compile) | | **18** | **1** |

| Mutation score | Value |
|---|---|
| First pass | **93.3%** (249 / 267) |
| After the new tests | **99.6%** (266 / 267); **100% of non-equivalent mutants** |

## 4. Survivors and resolution

None revealed a bug in the contract. Seventeen revealed **real behaviors that no test verified**.

| Mutant(s) | Location | Change | What it revealed | Resolution |
|---|---|---|---|---|
| #352 | `SwapSettlement` (fee split) | `if (fee > 0)` → `if (true)` | With a token that **reverts on zero transfers**, a small payment (fee rounding down to 0) would fail | Test with `MockRevertOnZeroERC20` as the output token and a payment of 999 units → **killed** |
| #368 | `SwapSettlement` (refund) | `if (refund > 0)` → `if (true)` | With an exact `amountInMax` it would try to refund 0: fails with tokens that revert on zero transfers, and with ETH it fails if the payer is a contract without `receive` | Two tests: input token that reverts on zero transfers, and an exact ETH payment from a contract without `receive` → **killed** |
| #401 | `SwapSettlement._permitTransfer` | `if (amount == 0) revert` → never reverts | — | **Equivalent** (see section 5) |
| #503, #505 | `EmergencyGuardian.unpause` | `pausedUntil = now` → `0` / `1` | The public getter `pausedUntil` would be left with an arbitrary value after unpausing | Assertion `pausedUntil == unpause timestamp` → **killed** |
| #571–574 | `acceptTreasury` | `delete treasuryChangeReadyAt` → omitted / `++` / `--` / `~` | With no pending proposal, the getter `treasuryChangeReadyAt` would still show a stale date (inconsistent for a frontend or indexer) | Assertion `treasuryChangeReadyAt == 0` after accepting → **killed** |
| #587–590 | `cancelTreasury` | Same | Same, after cancelling | Assertion after cancelling → **killed** |
| #611–614 | `renounceGuardian` | Same | Same, after renouncing | Assertion after renouncing → **killed** |
| #599 | `renounceGuardian` | `if (cancelled != address(0))` → `if (true)` | Renouncing with no pending proposal would emit `TreasuryProposalCancelled(address(0))`, a spurious event that would confuse indexers | Test that records the logs and requires a single `GuardianRenounced` event → **killed** |

Tests added: `test/TruekaRouter.zero.t.sol` (3 tests, plus the mock `test/mocks/MockRevertOnZeroERC20.sol`) and in `test/TruekaRouter.guardian.t.sol` (state assertions and 1 new test). Verification: the 18 survivors were re-run against the extended suite, and 17 were killed.

## 5. Equivalent mutant #401

```solidity
// SwapSettlement._permitTransfer
if (amount == 0) revert ZeroAmount();   // the mutant removes this revert
```

- In `payRequestWithPermit2`, `amount = req.amountOut`, which `_useRequest` already requires to be greater than 0.
- In `swapAndPayRequestWithPermit2`, `amount = permit.permitted.amount`. If it is 0, without this line the call to Permit2 transfers 0 and then `_swapAndSettle` reverts with **the same error** (`ZeroAmount`). Since the whole transaction reverts, the Permit2 nonce is not even consumed.

There is no observable behavior that distinguishes the mutant. The line is a **redundant defense** (it fails earlier and more cheaply). It is kept; it could be removed in a future version without changing behavior.

## 6. How to reproduce

```bash
gh release download v1.0.6 --repo Certora/gambit --pattern 'gambit-macos-v1.0.6'
chmod +x gambit-macos-v1.0.6
GAMBIT=$PWD/gambit-macos-v1.0.6 JOBS=4 ./scripts/mutation.sh
```

The script prints the score at the end and leaves the per-mutant details (file, operator, status, diff) in `<WORK>/results.jsonl`.
