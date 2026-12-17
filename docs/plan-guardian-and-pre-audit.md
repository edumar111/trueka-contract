# Development plan: emergency guardian + audit preparation (D)

## Part 1: emergency guardian (option B)

Decision: the **guardian with scheduled renunciation** designed in `guardian-security.md` is implemented.

### 1.1 New module `base/EmergencyGuardian.sol`

| Element | Detail |
|---|---|
| `guardian` | Guardian address (a Safe multisig). `address(0)` = no guardian, either from deployment (equivalent to option A) or after renouncing |
| `pause()` | Guardian only. Blocks the 5 payment functions for `MAX_PAUSE_DURATION` (**7 days**) and lifts itself. After a pause there is a **3-day cooldown** before pausing again, counted from the end of the pause (or from `unpause`) |
| `unpause()` | Guardian only. Ends the pause early; the cooldown runs from that moment |
| `proposeTreasury(new)` | Guardian only. Can be applied after a **48-hour timelock** |
| `acceptTreasury()` | **Anyone**, once the timelock has elapsed |
| `cancelTreasury()` | Guardian only |
| `renounceGuardian()` | Guardian only. Irreversible: `guardian = 0`, cancels any pending treasury proposal and ends any active pause. From then on no administrative function is executable |
| `isPaused()` | Public query |

**The guardian cannot:** move funds, change the fee, the router, WETH or Permit2, block a specific address or upgrade the code. **There is no role transfer**: signers are rotated within the Safe.

**During a pause the following keep working:** `cancelPaymentRequest` (a merchant must be able to void its payment requests), the queries and `quoteSwapAndPay`.

### 1.2 Changes to the other modules

- `treasury` stops being `immutable` and moves to the guardian module (so it can be changed with the timelock). `SwapSettlement` obtains the fee destination through an internal function `_feeRecipient()`, implemented by `TruekaRouter`. The public getter `treasury()` does not change.
- Constructor: new parameter `guardian_` (6 in total). `guardian_ = 0` is allowed.
- New errors in `TruekaErrors`: `NotGuardian`, `ContractPaused`, `PauseCooldownActive`, `NoPendingTreasury`, `TreasuryTimelockActive`.
- Events: `Paused(until)`, `Unpaused()`, `TreasuryProposed(newTreasury, readyAt)`, `TreasuryChanged(old, new)`, `TreasuryProposalCancelled(cancelled)`, `GuardianRenounced()`.
- Cost: each payment reads the pause state (one storage read, ~2,100 gas cold). It will be measured.

### 1.3 Frontend

- The payment page and the merchant panel query `isPaused()` and, if there is a pause, show a notice ("Trueka is under emergency pause until…") and disable payment.
- `ContractPaused` is translated into a message in Spanish.
- `dev-fork.sh` / `e2e.sh` deploy with a test guardian.

### 1.4 Guardian tests

Only the guardian can pause, unpause, propose and cancel · the pause blocks the 5 payment functions · payment request cancellation works while paused · the pause expires on its own after 7 days · cooldown (after expiry and after `unpause`) · treasury timelock (accepting early reverts; afterwards anyone can do it; fees go to the new treasury) · cancellation of the proposal · irreversible renunciation (all administrative functions revert, pause and proposal are cleared) · deployment without a guardian.

---

## Part 2: executing the audit preparation (D)

What was planned in `pre-audit.md` is executed, **after** implementing the guardian (so the final scope is audited).

| Step | Execution | Deliverable |
|---|---|---|
| **2.1 Static analysis** | Slither (isolated virtual environment) and Aderyn (npx). Each finding is **fixed** or **justified** | `docs/audit/static-analysis.md` |
| **2.2 Invariants** | A *handler* that runs random sequences of payments (all 5 types), cancellations, pauses and treasury changes, with *ghost variables*. Invariants I-1 to I-7 from `pre-audit.md`, plus I-8 (while paused no payment executes) and I-9 (the treasury only changes via `acceptTreasury` after the timelock) | `test/invariant/TruekaInvariants.t.sol` |
| **2.3 Coverage** | `forge coverage --ir-minimum` (the project uses `via_ir`). Target: **100% of lines and branches** in `src/`, adding tests where missing | Result in the report |
| **2.4 Mutation** | Optional: evaluate whether the tool (Gambit) can be installed without friction; if not, it is documented as pending | Note in the report |
| **2.5 Freeze** | Git tag `v1.0.0-audit-candidate` on the final commit | Tag |
| **2.6 Auditor package** | Scope (files, commit, nSLOC), architecture, trust assumptions, invariants, accepted risks, tool findings and bugs already found | `docs/audit/README.md` |

## Acceptance criteria
- [x] Guardian implemented according to `guardian-security.md`, with tests (19).
- [x] Frontend shows the pause; integration and E2E green.
- [x] Slither run (0 open); Aderyn pending (not safely runnable here).
- [x] Invariants I-1 to I-9 green.
- [x] `src/` coverage at 100%.
- [x] Auditor package and tag `v1.0.0-audit-candidate`.
