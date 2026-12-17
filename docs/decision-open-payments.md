# Pending decision: keep or remove open payments?

> **Status: decided (2026-12-17) — option 2: remove open payments.** Implementation plan: `plan-remove-open-payments.md`.

## 1. What they are

Trueka has two kinds of payment:

| | **Signed** payment (merchant payment request) | **Open** payment |
|---|---|---|
| Who sets the amount | The merchant, who signs a `PaymentRequest` | The payer, when calling the contract |
| Functions | `payRequest`, `swapAndPayRequest`, `swapETHAndPayRequest`, `payRequestWithPermit2`, `swapAndPayRequestWithPermit2` | `payDirect`, `swapAndPay`, `swapETHAndPay` |
| Prevents duplicate payments? | Yes (`singleUse`) | No |
| Guarantees amount and token? | Yes (signature) | No: the merchant must check it in the event |
| Expiry and cancellation? | Yes | No |
| `Payment` event | `verified = true` | `verified = false` |
| Used by the frontend today? | **Yes**: the whole payment request flow (QR) | **No**: no screen uses them |

In short: an open payment is **"sending money to someone through Trueka"**, with automatic token conversion if needed, but **without the protection of the signed payment request**.

## 2. What they are for (real use cases)

- **Tips and donations:** a fixed "Support my project" QR code where each person chooses how much to give. With signed payment requests, an amount would have to be signed in advance.
- **Peer-to-peer payments:** "I'll send you 20 USDC, but I have ARB".
- **Third-party integrations:** another app or contract that wants to use Trueka only as a "converter + transfer", without the merchant signing flow.

## 3. Cost of keeping them

| Cost | Detail |
|---|---|
| **Attack surface** | 3 of the 8 functions that move money. Each one is one more path to audit and test |
| **Audit cost** | Auditors quote by complexity; 3 fewer entry points reduce scope and price |
| **Risk of bad integration** | A merchant could trust an open payment without checking amount and token (the guide warns about it, but it is a common mistake) |
| **Noise in the history** | Anyone can emit an open `Payment` to any merchant with any reference (actually paying, even if only 1 cent), which can confuse anyone who doesn't filter by `verified` |

Risks that do **not** exist: an open payment **cannot** mark a signed order as paid or steal funds (each party pays with their own funds). This is covered by tests.

## 4. Options

| Option | What it involves | For | Against |
|---|---|---|---|
| **1. Keep them** (current state) | Nothing to change | Flexibility: tips, P2P, integrations | More surface and audit cost for a feature the frontend doesn't use |
| **2. Remove them** | Delete `payDirect`, `swapAndPay` and `swapETHAndPay` | 8 → 5 payment functions; simpler contract; the event always has `verified = true` | Tips and P2P are lost. If they are needed later, a new version will have to be deployed (the contract is immutable) |
| **3. Remove them and cover the case with signatures** | Tips are done with a reusable product QR code (`singleUse = false`) for a fixed amount; for example, QR codes for 1, 5 and 10 USDC | The whole surface is protected by signature | Tips can only be predefined fixed amounts |

## 5. Recommendation

**Option 2 (remove them) before the audit and the launch**, unless tips or P2P payments are part of the pilot. Reasons:

1. The product is a **payment gateway**, and its value lies in the signed payment request (guaranteed amount, no duplicates, expiry).
2. No screen uses open payments today.
3. Reducing the surface **before** auditing makes the audit cheaper and lowers risk, and with an immutable contract there is no second chance.
4. If they are needed later, they can live in a **separate, small contract** ("TruekaTips"), audited on its own, without touching the payment request contract.

## 6. What would be needed if we decide to remove them

- Delete the 3 functions and their tests (or turn the tests into checks that those selectors no longer exist).
- Update `docs/merchant-integration.md` ("open payment requests" disappear) and the README functions table.
- Review the frontend: the integration uses `swapAndPay` to fund the customer in the tests; they would need to be funded another way (`fund-fork.sh` already exists).
- The `Payment` event can keep `verified` (always `true`) for compatibility, or drop it in the new version.

## 7. Decision

- [ ] Option 1: keep
- [x] **Option 2: remove**
- [ ] Option 3: remove and cover tips with fixed-amount QR codes

Date: 2026-12-17. If tips or P2P payments are needed later, they will go in a separate contract, audited on its own.
