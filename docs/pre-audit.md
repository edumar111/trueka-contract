# Audit preparation (D)

> **Status: executed (2026-12-17).** Results in `audit/README.md` and `audit/static-analysis.md`. Mutation testing executed with Gambit (`audit/mutation-testing.md`).

## 1. Why before the audit

An audit is expensive and billed by time. Everything found **beforehand** (automated tools, stronger tests) saves money and lets the auditor focus on business logic and subtle attacks, not on errors a tool detects in seconds. And since the contract is **immutable**, there will be no way to fix anything after deployment.

## 2. Steps

### 2.1 Feature freeze (*code freeze*)

- Decide the final scope: the guardian (`guardian-security.md`). Open payments (C) have already been removed.
- From that point on, only bugs are fixed. Changes during the audit invalidate what has been reviewed and make the process more expensive.
- Tag in git the exact version being audited (for example, `v1.0.0-audit`).

### 2.2 Static analysis

| Tool | What it detects | How |
|---|---|---|
| **Slither** (Trail of Bits) | Reentrancy, uninitialized variables, dangerous external calls, ERC-20 issues, dead code, ~90 detectors | `pip install slither-analyzer` and `slither .` (reads the Foundry configuration) |
| **Aderyn** (Cyfrin) | Complementary detectors, written in Rust and fast | `aderyn .` |
| `forge lint` | Already integrated and clean | `forge lint` |

Each finding is either **fixed** or **justified in writing** (false positive and why), as is already done with the `forge lint` exceptions. Auditors ask for that report.

### 2.3 Invariant tests (*invariant testing*)

Today there are unit tests, per-function fuzzing and fork tests. What is missing are **invariants**: properties that must **always** hold, after **any sequence** of random calls. Foundry tests them with a *handler* that calls random functions with random data.

Proposed invariants:

| # | Invariant | What it protects |
|---|---|---|
| I-1 | The contract **never** ends a transaction holding a balance of any token or ETH | Non-custodial: there are no funds to steal |
| I-2 | The contract's allowance to the router is **always 0** | No dangling approvals |
| I-3 | A `Paid` request **never** returns to `None`, and a `Cancelled` one **never** becomes `Paid` | Integrity of order state |
| I-4 | For each payment: amount received by the merchant + fee = exact `amountOut` | Value conservation |
| I-5 | The treasury only receives exactly `amountOut × 10 / 10,000` per swap payment, and 0 per direct payment | The fee is never overcharged |
| I-6 | The payer is never charged more than its `amountInMax` (or `msg.value`, or the permit amount) | User spending limit |
| I-7 | A single-use request is paid at most once, through any combination of functions | No duplicate payments |

### 2.4 Coverage

- `forge coverage --report lcov` and review uncovered branches.
- Target: **100% of lines and branches** in `src/` (excluding mocks).

### 2.5 Mutation testing (optional, highly recommended)

Tools like **Gambit** (Certora) introduce small errors in the code (for example, changing `>` to `>=`) and check that some test fails. If a "mutant" survives, a test is missing. It measures the **quality** of the tests, not just their quantity.

### 2.6 Documentation for the auditor

| Document | Content |
|---|---|
| Scope | Exact files, commit/tag, nSLOC |
| Architecture | Modules (`plan-refactor.md`), payment flows and diagram |
| Trust assumptions | Uniswap V3, Permit2 and WETH are considered correct; the treasury is a Safe; there is no owner |
| Invariants | The table in section 2.3 |
| Known and accepted risks | Fee-on-transfer tokens not supported; tokens sent by mistake get stuck (no rescue, due to immutability); dependency on the Arbitrum sequencer; MEV bounded by `amountInMax` |
| Tool findings | Slither/Aderyn report with each finding fixed or justified |
| History of bugs found | Signatures with EIP-7702, V3 oracle gas, refund with sweeper (`plan-*.md`) |

### 2.7 After the audit

- Fix the findings and request a **fix review**.
- Publish the audit report.
- Launch a **bug bounty** (for example, on Immunefi) proportional to the value at risk.
- Deploy with **code verification** on Arbiscan.
- Pilot with capped amounts.

## 3. Effort estimate

| Step | Approximate effort |
|---|---|
| Static analysis + report | 0.5–1 day |
| Invariant tests (I-1 to I-7) | 1–2 days |
| 100% coverage | 0.5–1 day |
| Mutation testing (optional) | 0.5–1 day |
| Documentation for the auditor | 0.5 day |

## 4. Checklist

- [x] Scope frozen and tagged (`v1.0.0-audit-candidate`; current `v1.0.2-audit-candidate`, same contract with Aderyn, mutation testing and documentation up to date)
- [x] Slither run; 9 findings justified, 0 open
- [x] Aderyn 0.6.8 run; 2 low findings justified, 0 open (bytecode unchanged)
- [x] Invariants I-1 to I-9 implemented and passing (I-8 and I-9 were added for the guardian)
- [x] 100% coverage in `src/` (found one untested branch, now covered)
- [x] Mutation testing with Gambit v1.0.6: score 99.6% (100% of non-equivalent); 17 survivors resolved with tests, 1 equivalent
- [x] Documentation package for the auditor
