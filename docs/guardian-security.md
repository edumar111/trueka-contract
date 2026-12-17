# Security: treasury, pause and emergency guardian

> **Status: decided (2026-12-17) — option B, guardian with scheduled renunciation.** Implementation: `plan-guardian-and-pre-audit.md`. This document preserves the risk analysis and the original design.

---

## 1. Current situation

| Aspect | Today | Consequence |
|---|---|---|
| Treasury | `immutable`, set in the constructor | Cannot be changed without deploying a new version |
| Pause | Does not exist | In the event of a bug, the contract stays operational |
| Fee | Constant (0.10%) | Nobody can modify it |
| Funds in the contract | None between transactions | There is no accumulated "loot" to steal |

---

## 2. Risk 1: the treasury (Safe multisig) is compromised

| Scenario | What happens | Does the treasury need to change in the contract? |
|---|---|---|
| **A key is lost or stolen**, without reaching the threshold (for example, 1 key in a 3-of-5 Safe) | The other signers remove that key and add a new one **within the Safe** | **No.** The Safe address does not change |
| **Enough keys are lost** to make the Safe inoperable | Fees keep arriving, but nobody can move them | Yes, for future fees |
| **Enough keys are stolen** to reach the threshold | The attacker collects the accumulated and future fees | Yes, for future fees |

**Important:** in no scenario are user funds at risk. The treasury only receives the 0.10% fee; it never touches payment funds.

**Solution without a guardian (current):** deploy a new version of `TruekaRouter` with a different treasury, point the frontend to it and announce it publicly. The old contract keeps working, but its fees go to the compromised Safe.

### Best practices for the Safe (always apply)
- **3-of-5** threshold (or at least 2-of-3), with signers who are different people in different locations.
- Keys on **hardware wallets**, never in browser extensions.
- At least one backup signer stored offline.
- Periodically sweep fees to a cold wallet to avoid accumulating large amounts.
- Monitoring of Safe events (signer changes, outgoing transactions).

---

## 3. Risk 2: a bug or hack in the contract

### What could an attacker steal?

| Asset | At risk? | Reason |
|---|---|---|
| Contract balance | Low | The contract holds no funds between transactions |
| Funds in transit during a payment | Low | Each payment is atomic: it either completes or fully reverts |
| **User approvals (`approve`) to the contract** | **This is the real risk** | If a user approved an unlimited amount and a bug existed that allowed moving third-party tokens, that user could lose the approved amount |

The current code only executes `transferFrom` from `msg.sender` (the payer itself), which closes that vector. Even so, no code is free of bugs; that is why the audit and, optionally, the pause exist.

### Mitigations that do NOT require an administrator (always apply)
1. **Exact approvals:** the frontend requests `approve` only for the amount of each payment, never unlimited.
2. **Permit2 (future iteration):** signed approvals that **expire on their own**.
3. **Revocation:** the frontend teaches users how to revoke approvals (for example, with tools like revoke.cash).
4. **Minimal contract:** less code means a smaller attack surface.
5. **Tests, fuzzing, audit and bug bounty** before and after launch.

---

## 4. Proposal: emergency guardian with progressive decentralization

This is a pattern used by many protocols: the pilot starts with **limited** emergency controls, which are **renounced** once the contract proves to be secure.

### 4.1 Principles
- The guardian can **stop**, never **steal**: it cannot move user funds or change the fee.
- Everything it does is recorded in **public** on-chain **events**.
- Its powers are **temporary** and irreversibly **renounceable**.

### 4.2 Guardian powers

| Function | Behavior | Limit |
|---|---|---|
| `pause()` | Blocks `swapAndPay` and `payDirect` | Lifts automatically after `MAX_PAUSE_DURATION` (for example, 7 days). After a pause, a minimum time (for example, 3 days) must elapse before pausing again, which prevents indefinite chained pauses |
| `unpause()` | Resumes before the pause expires | — |
| `proposeTreasury(newTreasury)` | Proposes a new treasury | Only applied after a 48-hour **timelock** |
| `acceptTreasury()` | Applies the proposed change | Anyone can execute it once the timelock has expired |
| `cancelTreasury()` | Cancels a pending proposal | — |
| `renounceGuardian()` | Removes the guardian role **forever** | Irreversible: the contract becomes fully immutable |

**The guardian CANNOT:** move user funds, change the fee, change the Uniswap router, block a specific address or upgrade the code.

### 4.3 Proposed interface (reference for implementation)

```solidity
address public guardian;                 // Safe multisig; address(0) after renouncing
uint64  public pausedUntil;              // 0 = not paused
uint64  public nextPauseAllowedAt;
address public treasury;                 // no longer immutable
address public pendingTreasury;
uint64  public treasuryChangeReadyAt;

uint64 public constant MAX_PAUSE_DURATION = 7 days;
uint64 public constant PAUSE_COOLDOWN     = 3 days;
uint64 public constant TREASURY_TIMELOCK  = 48 hours;

event Paused(uint64 until);
event Unpaused();
event TreasuryProposed(address indexed newTreasury, uint64 readyAt);
event TreasuryChanged(address indexed oldTreasury, address indexed newTreasury);
event TreasuryProposalCancelled(address indexed cancelledTreasury);
event GuardianRenounced();

modifier whenNotPaused() { if (block.timestamp < pausedUntil) revert ContractPaused(); _; }
modifier onlyGuardian()  { if (msg.sender != guardian) revert NotGuardian(); _; }
```

### 4.4 Lifecycle

```
 Deployment ──▶ PILOT (guardian active) ──▶ AUDIT ──▶ stable period ──▶ renounceGuardian()
                 • temporary pause                     (N months with no         = fully immutable
                 • timelocked treasury                  incidents)               "nobody can block you"
```

| Phase | Guardian | Public message |
|---|---|---|
| Pilot | Active (3-of-5 Safe) | "Pilot with an emergency guardian: it can pause for up to 7 days, never move funds. It will be renounced after the audit." |
| Post-audit | Active, under observation | The audit report and the planned renunciation date are published |
| Production | **Renounced** | "Immutable contract: nobody, not even the team, can pause or change it." |

### 4.5 Costs and trade-offs

| Pros | Cons |
|---|---|
| Allows stopping an ongoing attack | During the pilot, "nobody can block you" **is not 100% true**: the guardian can pause everyone (though never a specific person) |
| Allows rescuing future fees if the Safe is compromised | Adds code and attack surface (the guardian itself can be attacked) |
| Gives confidence to the first merchants | Requires honest communication and a public commitment to renounce |

### 4.6 Response scenarios

| Incident | Action with guardian | Action without guardian (today) |
|---|---|---|
| An exploitable bug is discovered | `pause()` → public notice → deploy a fixed version → ask users to revoke approvals | Urgent public notice so users revoke approvals; frontend points to a new version |
| 1 Safe key is lost | Rotate the key within the Safe | Same |
| The Safe is compromised | `proposeTreasury` → 48 h → `acceptTreasury` (if the guardian is a different Safe) | Deploy a new version with a different treasury |
| Uniswap V3 has a problem | `pause()` while it is assessed | Public notice; users stop using it |

> **Recommendation:** the **guardian** and the **treasury** should be **different Safes**, with different signers. If one is compromised, the other can react.

---

## 5. Pending decision

| Option | When to choose it |
|---|---|
| **A. No guardian (current state)** | If the immutability promise from day 1 is the priority and the pilot handles very small amounts |
| **B. Guardian with scheduled renunciation (recommended for the pilot)** ✅ **chosen** | If the ability to react is wanted while there is no formal audit |

When option B is implemented, the interface in section 4.3 serves as the specification, and the tests must cover: only the guardian can pause, the pause expires on its own, the cooldown, the treasury timelock, that renunciation is irreversible, and that with the guardian renounced no administrative function can be executed.
