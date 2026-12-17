# Development plan: remove open payments (decision C, option 2)

## 1. Decision

**Open** payments (without the merchant's signature) are removed. Trueka becomes a **gateway for signed payment requests**: every payment corresponds to a `PaymentRequest` signed by the merchant. Reasons and alternatives: `decision-open-payments.md`.

## 2. Contract changes

| Change | Detail |
|---|---|
| Removed | `payDirect`, `swapAndPay` and `swapETHAndPay`, along with the `_prepareOpenSwap` helper |
| `Payment` event | The **`verified` field is removed**: without open payments it would always be `true`, and a constant field is noise (and a sure informational finding in an audit). The contract is not deployed yet, so there are no indexers to break |
| Resulting payment functions (5) | `payRequest`, `swapAndPayRequest`, `swapETHAndPayRequest`, `payRequestWithPermit2`, `swapAndPayRequestWithPermit2` |
| Unchanged | `PaymentRequests` and `SwapSettlement` modules, EIP-712 domain, fees, Permit2, native ETH |

New event:

```solidity
event Payment(
    bytes32 indexed paymentRef, address indexed payer, address indexed recipient,
    address tokenIn, address tokenOut, uint256 amountIn, uint256 amountOut, uint256 fee
);
```

## 3. Solidity tests

The tests for the removed functions **are not simply deleted**: those that test shared logic (fee, refund, path encoding, path reverts, value-conservation fuzzing, ETH refund to a contract that rejects it) are **moved to the signed functions**, so as not to lose coverage.

| File | Change |
|---|---|
| `TruekaRouter.t.sol` | The `swapAndPay` tests move to `swapAndPayRequest` (with a helper that signs the payment request); the `payDirect` ones move to `payRequest` |
| `TruekaRouter.eth.t.sol` | The `swapETHAndPay` tests move to `swapETHAndPayRequest`; the payer that rejects ETH signs and pays a payment request |
| `TruekaRouter.requests.t.sol` | "Open payments do not change the state" is replaced by **"the open functions no longer exist"** (their selectors revert) |
| `TruekaRouter.fork.t.sol` | The real paths (ARB, WETH, multi-hop, USDT, payment of 1,000 USDC, ETH → ARB) move to signed payment requests |

## 4. Frontend

| File | Change |
|---|---|
| `lib/trueka.ts` | `paymentEvent` without `verified`; `findPaymentLog` no longer filters by that field |
| `lib/history.ts`, `HistoryView.tsx` | Without `verified`: the "Signed/Unsigned" label and the `firmado` column of the CSV disappear |
| `test/integration.test.ts` | The customer is funded with USDC by buying directly on Uniswap (not with an open Trueka payment); the history and the gas test are adjusted |
| ABI | Regenerated with `scripts/gen-abi.sh` |

## 5. Documentation

- `decision-open-payments.md`: the chosen option 2 is recorded.
- `merchant-integration.md`: "open payment requests" and the `verified` field of the verification disappear.
- README: function table updated.

## 6. Verification

| Check | Criterion |
|---|---|
| ABI | The only difference from the current one is: −3 functions (`payDirect`, `swapAndPay`, `swapETHAndPay`) and the `Payment` event without `verified` |
| Solidity tests | All green, without losing shared-logic cases |
| EIP-712 vector | Unchanged |
| Frontend | Unit, integration and E2E green |
| Quality | `forge fmt --check` and `forge lint` clean |

## 7. Acceptance criteria
- [x] Contract without open payments and event without `verified`.
- [x] ABI difference exactly as expected.
- [x] Tests moved and green (Solidity, integration, E2E).
- [x] Documentation updated.

## 8. Result

| Check | Result |
|---|---|
| ABI | 46 → 43 entries. Exact difference: −`payDirect`, −`swapAndPay`, −`swapETHAndPay` and the `Payment` event without `verified` |
| Payment functions | 8 → **5** |
| Bytecode | 10,224 → **9,619** bytes |
| Solidity tests | 90/90. The shared-logic ones were moved to the signed functions; the 4 `payDirect` ones became 2 on `payRequest` (the rest was already covered); a test was added that the open selectors no longer exist |
| Frontend | Unit (58), integration (8/8) and E2E green. In the integration, the customer buys USDC directly on Uniswap |
