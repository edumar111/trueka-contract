# Development plan: payments with Permit2 (Iteration 3b)

## 1. Problem

Paying with an ERC-20 token today requires **two transactions per payment**: `approve` (exact) and the payment. It is slower, costs gas twice and confuses anyone unfamiliar with approvals.

## 2. What Permit2 is

[Permit2](https://github.com/Uniswap/permit2) is a Uniswap contract, **immutable, audited and ownerless**, deployed at the same address on every network: `0x000000000022D473030F116dDEE9F6B43aC78BA3` (verified on Arbitrum One).

- The user approves the token **only once** to Permit2 (that approval works for any app that uses Permit2, such as Uniswap).
- After that, each payment is authorized with a **gasless signature** (`PermitTransferFrom`) that fixes:
  - the **token and the maximum amount**,
  - the **contract that can spend it** (`spender` = TruekaRouter),
  - a **single-use nonce** and an **expiry**.

Result: **one payment = one signature + one transaction.**

## 3. Security and principles

| Aspect | How it ends up |
|---|---|
| "Exact approvals" | The large approval is **to Permit2**, not to Trueka. Trueka can only move what the user signs for each payment (amount, expiry and single-use nonce) |
| Stolen signature or one seen in the mempool | Trueka calls Permit2 with `owner = msg.sender`: **only the payer themself** can use their signature |
| Replay | The nonce is single-use (*unordered nonces*): a signature cannot be used twice |
| Conservative option | The current **exact approval** flow is kept as a visible alternative |

## 4. Contract design

### 4.1 New functions (signed payment requests)

| Function | Description |
|---|---|
| `payRequestWithPermit2(req, sig, permit, permitSig)` | Same token the merchant asks for. Permit2 transfers **directly from the customer to the merchant** (`to = recipient`). `permit.permitted.token` must be `req.tokenOut`; exactly `req.amountOut` is transferred |
| `swapAndPayRequestWithPermit2(req, sig, permit, permitSig, tokens, fees, deadline)` | Another token. Permit2 transfers `permit.permitted.amount` (the maximum) to Trueka; then conversion, split and refund of the leftover as today. `permit.permitted.token` must be `tokens[0]` |

`permit` is Permit2's standard `PermitTransferFrom`: `{ permitted: { token, amount }, nonce, deadline }`.

### 4.2 Internal changes

- **Constructor:** new parameter `permit2_` (`immutable`).
- **Refactor:** "pulling the funds" (`transferFrom`, ETH or Permit2) is separated from "converting and splitting" (`_settle`), so the logic is not duplicated across three variants.
- **New error:** `PermitTokenMismatch()` if the permit token does not match the payment token.
- The `Payment` event does not change: the history does not distinguish how the payment was authorized.

### 4.3 Out of scope

- **Open** payments (without the merchant's signature) with Permit2: the product uses signed payment requests; it can be added later.
- `AllowanceTransfer` (recurring spending permissions): not needed for one-off payments.

## 5. Frontend design

When paying with an ERC-20 token other than ETH:

| Situation | Flow |
|---|---|
| The token is already approved to Permit2 (for example, because the user uses Uniswap) | **Permit signature + 1 transaction** |
| It is not approved | Two options are offered: **"Enable Permit2 and pay"** (one-time approval to Permit2, then signature + payment; future payments with that token will take one transaction) or **"Approve this payment only"** (exact approval, 2 transactions, as today) |

- Random 256-bit nonce and a 10-minute permit expiry.
- Permit2 errors (`InvalidNonce`, `SignatureExpired`, `InvalidSigner`…) are translated into messages in Spanish.

## 6. Test plan

**Unit (Solidity) with the real Permit2:** the Permit2 bytecode deployed on mainnet is used, stored as a fixture and placed at its canonical address with `vm.etch`. This tests against the real logic without a network.
- `payRequestWithPermit2`: the merchant receives the full amount **directly from the customer**, the order is marked as paid and Trueka does not touch the funds.
- `swapAndPayRequestWithPermit2`: net to the merchant, fee, leftover refunded to the customer, no residue or allowance.
- Reverts: different permit token (`PermitTokenMismatch`), permit signature from another account, **another sender using the customer's signature**, reused nonce, expired permit, permit amount lower than needed, order already paid.

**Fork:** payment with USDC directly and with ARB → USDC using the real Permit2 on Arbitrum.

**Frontend:**
- Unit: Permit2 typed data (domain without `version`, types, random nonce).
- Integration: one-time approval to Permit2, two consecutive payments with a signature (the second in a single transaction), and a reused nonce that fails.
- E2E: first payment with "Enable Permit2 and pay"; **second payment with a single transaction** (counting the transactions sent by the wallet).

## 7. Acceptance criteria
- [x] `forge test`, `forge fmt --check` and `forge lint` clean.
- [x] Frontend tests (unit, integration, E2E) green.
- [x] Scripts, ABI and documentation updated.

## 8. Result and findings

- **Real Permit2 in the unit tests:** the Arbitrum One Permit2 bytecode is in `test/fixtures/permit2.runtime.hex` and is placed at its canonical address with `vm.etch`. The frontend's EIP-712 domain is verified against the real `DOMAIN_SEPARATOR` read from Arbitrum.
- **One transaction per payment, verified:** the integration counts the customer's nonce (2 consecutive payments with Permit2 = 1 transaction each) and the E2E counts the transactions the wallet sends in the second payment with WETH.
- **Revert diagnosis in the app:** if a transaction reverts when mined, the frontend re-executes it (`eth_call`) on the previous block with the same gas and shows the real reason, instead of a generic "the transaction reverted".
- **Intermittent failure found and fixed (gas):** the E2E ETH payment reverted when mined in ~1 out of 7 runs even though the simulation passed. The revert diagnosis showed `gas used 300967 of 300967`: **it ran out of gas**. Measured cause: a Uniswap V3 pool overwrites its oracle record the first time it is traded in a new second, so **the same payment costs ~4,700 more gas if mined in a different second** than the pool's last swap (238,928 versus 243,625 gas). If the estimate was made in the same second and the block landed in the next one, the exact limit fell short. **Fix:** all frontend transactions use the estimated gas + 25% (`frontend/src/lib/gas.ts`); on Arbitrum unused gas is not charged. An integration test measures both cases and verifies that the margin covers the difference.
- **Visible errors:** `explainError` no longer hides the reason for an unknown revert behind "An unexpected error occurred".
