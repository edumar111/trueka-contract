# Development plan: payment with native ETH (Iteration 3a)

## 1. Problem

Many people on Arbitrum only hold **ETH**, which is the native currency and the one used to pay gas. Today Trueka only accepts ERC-20 tokens, so someone with ETH would have to convert it to WETH in another app before paying. We saw it on the fork: the customer had 10,000 ETH and could not pay.

## 2. Goal

The customer pays **with ETH directly**, in **a single transaction and without `approve`**. The merchant still receives the token it asked for (for example, USDC), for the exact amount.

## 3. Contract design

### 3.1 Flow

```
Customer ──ETH (msg.value = amountInMax)──▶ TruekaRouter
   TruekaRouter: WETH.deposit()  → exactOutput swap WETH → … → tokenOut (Uniswap V3)
                 leftover WETH   → WETH.withdraw() → ETH refunded to the customer
                 tokenOut        → merchant (net) + treasury (0.10% fee)
```

- Trueka wraps the ETH into WETH **itself**, instead of delegating it to SwapRouter02, to control the leftover and refund it **in ETH** within the same transaction.
- The path must start at WETH (`tokens[0] == WETH`).

### 3.2 New functions

| Function | Description |
|---|---|
| `swapETHAndPayRequest(req, sig, tokens, fees, deadline) payable` | Pays a **signed** payment request with ETH. `msg.value` is the maximum the customer agrees to spend |
| `swapETHAndPay(amountOut, tokens, fees, recipient, paymentRef, deadline) payable` | **Open** payment with ETH (no signature), same as `swapAndPay` |
| `receive()` | Accepts ETH **only from the WETH contract** (when unwrapping the leftover). Any other transfer reverts, so nobody leaves ETH trapped by mistake |

Both functions share the internal logic `_swapETHAndSettle`, and all guarantees are kept: 0.10% fee, `nonReentrant`, zero balance (of ETH and tokens) and zero allowance at the end.

### 3.3 Changes

| Change | Detail |
|---|---|
| Constructor | New parameter `weth_` (`immutable`). On Arbitrum: `0x82aF49447D8a07e3bd95BD0d56f35241523fBab1` |
| `Payment` event | No format changes. In ETH payments, `tokenIn = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE` (constant `NATIVE_ETH`, the usual convention for "native ETH"), so the history shows "ETH" and not "WETH" |
| New errors | `EthTransferFailed()` (if the refund of the leftover fails) and `UnexpectedEth()` (ETH received from a source other than WETH) |

### 3.4 Decisions

| Decision | Reason |
|---|---|
| The leftover is refunded in ETH, not WETH | The customer paid with ETH and expects to receive ETH |
| If the refund fails, everything reverts | No ETH is ever left in the contract. It only affects a payer that is a contract without `receive` |
| "ETH → WETH" without a swap (a merchant asking for WETH) is not supported | Rare case; the frontend does not offer ETH in that case. It can be added later |
| No EIP-712 domain change | Existing signatures remain valid; only the constructor changes |

## 4. Frontend design

- The list of payment tokens includes **ETH** (native balance via `getBalance`) as the first option.
- Quoting: the same candidate paths, starting from WETH.
- Payment: `swapETHAndPayRequest` with `value = amountInMax` (quote + 0.5%). **No approval step.**
- Warning if the ETH balance does not cover the maximum plus a reserve for gas.
- History: `NATIVE_ETH` is shown as "ETH".
- The merchant cannot choose ETH as the currency to receive (it still chooses ERC-20 tokens).

## 5. Test plan

**Unit (Solidity, with mock WETH):**
- `swapETHAndPayRequest`: the merchant receives the net amount, the treasury the fee, the customer is charged exactly `amountIn` in ETH (the rest is returned), the contract ends with 0 ETH, 0 WETH and zero allowance; it marks the order as paid; the event carries `tokenIn = NATIVE_ETH`.
- Reverts: path that does not start at WETH, `msg.value = 0`, output token different from the payment request (`TokenMismatch`), duplicate payment (`AlreadyPaid`), expired, invalid signature, refund to a contract that rejects ETH (`EthTransferFailed`).
- `receive()` rejects ETH from any source other than WETH.
- `swapETHAndPay` (open) and fuzzing of amounts and margin.

**Arbitrum One fork:** payment of a signed order with ETH (WETH → USDC on V3) and multi-hop payment with ETH → WETH → ARB.

**Frontend:**
- Unit: ETH in the payment list and the name "ETH" in the history.
- Integration: order paid with ETH; the customer's spend matches `amountIn + gas`.
- E2E: the customer pays with ETH without an approval step and the history shows it as ETH.

## 6. Acceptance criteria
- [x] `forge test`, `forge fmt --check` and `forge lint` clean.
- [x] Frontend tests (unit, integration, E2E) green.
- [x] ABI regenerated, scripts and documentation updated.

## 7. Result and findings

- **Refund at the end (checks-effects-interactions):** the linter flagged the call that refunds ETH to the payer. It was reordered to split the payment first (merchant and treasury) and refund the leftover at the end.
- **Test accounts with a "sweeper" (environment, not contract):** the integration showed that the customer spent more than `amountIn + gas`. The contract refunded the leftover correctly, but Anvil's public keys have, on Arbitrum mainnet, an EIP-7702 delegation to a contract that **forwards all the ETH they receive** to a fixed address. On the fork (`dev-fork.sh`, `e2e.sh` and the integration) that delegation is removed with `anvil_setCode`. Lesson for production: Trueka refunds the leftover to `msg.sender`; whatever that account's code does is its owner's responsibility.
- **UX bug fixed:** when loading balances, the page automatically suggested a token with balance (now ETH) and could **override the customer's choice**. The suggestion no longer acts if the customer picked a token manually.
- The path is shown as "ETH → …" even though internally it starts at WETH.
