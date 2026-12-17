# Merchant integration guide

How a merchant generates its payment request QR code, links it to a product or order and confirms the payment, **with no Trueka servers**: everything happens in the browser and on the Arbitrum blockchain.

---

## 1. Payment identifiers

| Identifier | Who defines it | What it is for |
|---|---|---|
| **`paymentRef`** (bytes32) | The merchant | Its order number or product code. Up to 32 characters are stored **human-readable** (for example, `ORD-2026-0001`) and show up on Arbiscan |
| **`paymentId`** | The contract: `keccak256(abi.encode(recipient, paymentRef))` | Unique ID of the payment request **per merchant**. Two merchants can use the same reference without colliding |
| **`txHash`** | The blockchain | Proof of the transaction; verifiable by anyone |
| **`Payment` event** | The contract | Record with payer, recipient, tokens, amounts, fee and reference |

---

## 2. Types of payment request

| Type | Example | `singleUse` | Signed | Function the payer uses |
|---|---|---|---|---|
| **Order (dynamic QR)** | Online store, invoice, restaurant table | `true` | Yes | `payRequest` / `swapAndPayRequest` |
| **Product (signed static QR)** | "Coffee 5 USDC" printed at the counter | `false` | Yes | `payRequest` / `swapAndPayRequest` |
> **All Trueka payments are payment requests signed by the merchant.** There are no "open" (unsigned) payments: they were removed to reduce the attack surface (see `decision-open-payments.md`). With native ETH, `swapETHAndPayRequest` is used, and with Permit2, `payRequestWithPermit2` / `swapAndPayRequestWithPermit2`.

---

## 3. Creating a payment request and its QR code

### 3.1 Payment request data (`PaymentRequest`)

```json
{
  "recipient":  "0xMaria…",                                   // merchant wallet (signer)
  "tokenOut":   "0xaf88d065e77c8cC2239327C5EDb3A432268e5831", // USDC on Arbitrum
  "amountOut":  "5000000",                                    // 5 USDC (6 decimals)
  "paymentRef": "0x4f52442d323032362d30303031000000…",         // "ORD-2026-0001" as bytes32
  "expiry":     "1766001800",                                 // expires in 15 minutes
  "singleUse":  true
}
```

### 3.2 EIP-712 signature (in the browser, no gas)

The merchant dashboard asks the wallet for `eth_signTypedData_v4` with:

```json
{
  "domain": {
    "name": "Trueka",
    "version": "1",
    "chainId": 42161,
    "verifyingContract": "<TruekaRouter address>"
  },
  "primaryType": "PaymentRequest",
  "types": {
    "PaymentRequest": [
      { "name": "recipient",  "type": "address" },
      { "name": "tokenOut",   "type": "address" },
      { "name": "amountOut",  "type": "uint256" },
      { "name": "paymentRef", "type": "bytes32" },
      { "name": "expiry",     "type": "uint256" },
      { "name": "singleUse",  "type": "bool" }
    ]
  },
  "message": { "...": "the data from section 3.1" }
}
```

With viem or ethers, use `signTypedData` with those same `domain`, `types` and `message`.

**Wallets with EIP-7702 delegation** (EOAs "upgraded" to a smart account): they work with their normal signature; the contract validates ECDSA first.

**Merchants with a smart wallet (Safe or another with ERC-1271):** the contract accepts their signature. The Safe must sign the message with its message-signing flow; the contract validates it by calling the Safe's `isValidSignature`.

### 3.3 Link and QR code

The QR code contains a link to Trueka's static frontend (IPFS + ENS) with the payment request and the signature:

```
https://<frontend-trueka>/pay
  ?to=0xMaria…
  &token=0xaf88…5831
  &amount=5000000
  &ref=ORD-2026-0001
  &exp=1766001800
  &once=1
  &sig=0x…
```

Any QR library (for example, `qrcode` in JavaScript) turns that link into an image. Because the link is signed, **if someone edits the amount, the signature is no longer valid and the payment is rejected**.

---

## 4. What the customer sees and does

1. Scans the QR code with the camera or with their wallet.
2. The payment page opens with the amount and the merchant.
3. Chooses what to pay with:
   - **Same token** (USDC) → `payRequest(req, sig)`, no fee.
   - **Another token** (ARB, WETH…) → the frontend quotes with `quoteSwapAndPay` and calls `swapAndPayRequest(req, sig, amountInMax, tokens, fees, deadline)`.
4. Signs once and the transaction is confirmed in seconds.

---

## 5. Confirming the payment (merchant side)

### Option A: direct query (the simplest)

```solidity
trueka.isPaid(myWallet, bytes32("ORD-2026-0001"))  // true / false
trueka.paymentStatus(trueka.paymentId(myWallet, ref)) // 0 = None, 1 = Paid, 2 = Cancelled
```

### Option B: listen to events (real time)

Filter `Payment` events by `recipient = my wallet` (indexed field) and `paymentRef` (indexed):

```
Payment(bytes32 indexed paymentRef, address indexed payer, address indexed recipient,
        address tokenIn, address tokenOut, uint256 amountIn, uint256 amountOut, uint256 fee)
```

### Verification checklist

Mark an order as paid only if all of the following hold:

- [ ] `recipient` is the merchant's wallet.
- [ ] `paymentRef` is the order.
- [ ] The transaction is confirmed on Arbitrum.

Since every payment corresponds to a payment request signed by the merchant, the token and the amount are already guaranteed by the signature: a third party cannot emit a `Payment` to the merchant with amounts or tokens different from the ones it signed.

> The merchant receives `amountOut - fee` on payments with conversion (0.10% fee) and the full `amountOut` on same-token payments.

---

## 6. Cancelling a payment request

```solidity
trueka.cancelPaymentRequest(bytes32("ORD-2026-0001"));
```

- Useful for voided orders or to withdraw a static QR code with an old price.
- It only affects the merchant's own references (the ID includes its address).
- A payment request that has already been paid cannot be cancelled.
- It costs a little gas (cents on Arbitrum).

---

## 7. Linking it to products and orders

| Merchant | Suggested integration |
|---|---|
| **Small** (coffee shop, market stall) | Trueka web dashboard: product catalog with signed static QR codes, plus one-off payment requests with dynamic QR codes on a tablet or phone |
| **Own online store** | When creating the order: `paymentRef = order id`, `singleUse = true`, `expiry = 15–30 min`. Sign with the merchant wallet and show the QR code or a "Pay with Trueka" button. Confirm with `isPaid` or with events |
| **E-commerce (WooCommerce, Shopify…)** | Future plugin that automates the above |
| **Accounting** | Export `Payment` events (for example, via a The Graph subgraph) to CSV |

**Best practices:**
- Use **unique** references for orders. Do not reuse an order reference as a product reference.
- Short expiries (15–30 minutes) for orders priced in volatile tokens.
- Sign with a wallet dedicated to payment requests.

---

## 8. Privacy

Payments are public on the blockchain: anyone can see the amounts and addresses. We recommend **not** putting personal data in `paymentRef` (names, emails); only opaque IDs.
