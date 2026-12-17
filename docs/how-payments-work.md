# "Pay with any token, get paid in the currency you want"

The slogan describes two people with different preferences who don't need to agree on a currency:

- **The payer** uses the token they already have in their wallet.
- **The payee** receives the token they chose.

Trueka handles the conversion in between, automatically and in **a single transaction**.

---

## A concrete example

**María** runs a coffee shop and accepts crypto payments. She always wants to receive **USDC**, because it is stable and she can use it to pay her suppliers.

**Juan** wants to pay for a **5 USDC** coffee, but he only has **ARB** in his wallet.

### Without Trueka (today)

1. Juan goes to Uniswap and swaps ARB for USDC (first transaction).
2. Juan copies María's address and sends her 5 USDC (second transaction).
3. Juan has to work out how much ARB to sell: if he sells too little it isn't enough, if he sells too much he has some left over.
4. María has to check manually whether she received the right amount.

That is two steps, two gas fees, manual calculations and room for mistakes.

### With Trueka

1. María shows Juan a payment request QR code or link: *"5 USDC to María's address"*.
2. Juan opens the link, chooses to pay with **ARB** and signs **just once**.
3. In that same transaction, the contract:
   - takes the ARB it needs from Juan (plus a maximum margin Juan accepts in advance),
   - swaps it to USDC in Arbitrum's liquidity pools,
   - sends **exactly 5 USDC** to María,
   - returns any leftover ARB to Juan,
   - emits a `Payment(reference, payer, merchant, amount)` event that María can use as a receipt.

**Result:** Juan paid with what he had and María received what she wanted, for the exact amount.

```
  Juan                    Trueka (contract)               María
 [ARB] ──── signs ────▶  ARB → USDC (Uniswap/Curve)  ───▶ [exactly 5 USDC]
   ◀─── returns the leftover ARB ───┘
```

---

## Why it matters

| For the payer | For the payee |
|---|---|
| No need to swap tokens before paying | Always receives the same currency, without exposure to volatility |
| A single signature and a single gas fee | Always receives the exact amount, not "approximately" |
| Can use ETH, ARB, DAI, WBTC… | Doesn't have to accept or manage dozens of tokens |
| Knows in advance the maximum they will spend | Gets an on-chain receipt with their reference (order or invoice number) |

---

## The technical key: "exact output amount"

Uniswap and most swaps work the other way around: you say **how much you give** and receive "whatever comes out". Payments need the opposite: say **how much the merchant must receive** and let the system calculate how much the payer must give.

Uniswap V3 has a function for that, `exactOutput` (in its SwapRouter02). Trueka wraps it in a payment function. The payment request (`req`) is signed by María and fixes the exact amount, the token, the reference and the expiry:

```solidity
function swapAndPayRequest(
    PaymentRequest calldata req, // payment request signed by María: 5 USDC, ref "ORD-2026-0001", expires in 15 min
    bytes calldata signature,    // María's EIP-712 signature
    uint256 amountInMax,         // the most ARB Juan is willing to spend
    address[] calldata tokens,   // route: [ARB, USDC] or [ARB, WETH, USDC]
    uint24[]  calldata fees,     // Uniswap V3 pool for each hop (e.g. 500 = 0.05%)
    uint256 deadline             // until when Juan accepts it being executed
) external returns (uint256 amountIn);
```

Variants: `payRequest` (same token, no swap), `swapETHAndPayRequest` (with native ETH) and the `...WithPermit2` versions (authorizing with a signature instead of `approve`).

Before paying, the frontend calls `quoteSwapAndPay(amountOut, tokens, fees)` (no gas cost) to show Juan how much ARB he needs and how much María will receive after the fee.

If the price moves and more than `amountInMax` ARB would be needed, the transaction **reverts**: Juan loses nothing and María does not receive an incomplete payment.

---

## What "the currency you want" means (and its limits)

- Within this scope, "currency" means **an Arbitrum token**: USDC, USDT, DAI, ETH, etc. It does **not** mean soles, pesos or dollars in a bank account, because conversion to fiat is out of scope.
- Any token works **as long as it has liquidity** against the target token. An unknown token with no pool cannot be converted.
- The conversion has a cost: the Uniswap V3 pool fee (0.05% on WETH/USDC or ARB/USDC, 0.01% between stablecoins), the Trueka fee (0.10%) plus gas, which on Arbitrum is a few cents.
- If Juan already pays in USDC, no swap is needed: the contract makes a direct transfer.

---

## In short

It is what a card terminal does with foreign currencies (the tourist pays in their currency and the merchant receives soles), but **with no bank, no sign-up, no custody and in seconds**, all within Arbitrum.
