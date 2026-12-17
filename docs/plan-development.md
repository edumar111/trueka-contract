# Development plan: `swapAndPay` (Iteration 1)

## 1. Goal

Implement Trueka's payment core: an **immutable, ownerless, non-custodial** contract on Arbitrum that provides:

- **`swapAndPay`**: the payer hands over any token and the recipient receives an **exact amount** of the token they chose (usually a stablecoin), in a single transaction.
- **`payDirect`**: payment without conversion (same token), **with no fee**.
- **`quoteSwapAndPay`**: read-only quote for the frontend (how much the payer must hand over and how much the recipient receives).

## 2. Scope

### Included in this iteration
| Item | Detail |
|---|---|
| Foundry project | `foundry.toml`, dependencies (`forge-std`, OpenZeppelin v5.2.0), `.gitignore` |
| `TruekaRouter.sol` | `swapAndPay`, `payDirect`, `quoteSwapAndPay` |
| Fee | `PAY_FEE_BPS = 10` (0.10%) **constant**, charged in the output token and deducted from the recipient |
| Treasury | `immutable` address set in the constructor (intended for a Safe multisig) |
| Security | `SafeERC20` + `forceApprove`, router allowance reset to 0, `ReentrancyGuard`, custom errors |
| Unit tests | With a *mock* router and tokens: deterministic, no network |
| Integration tests | On an **Arbitrum One fork** using real Uniswap V2 liquidity |

### Outside this iteration (upcoming)
| Item | Iteration |
|---|---|
| Native ETH payments (`swapETHAndPay`) | 2 |
| Capped integrator fee | 2 |
| Permit / Permit2 (a single signature) | 3 |
| Uniswap V3 / Curve adapters | 3 |
| Fee-on-transfer tokens | Not supported (documented) |
| Deployment and verification script | 2 |
| Frontend (IPFS + ENS) | 4 |

## 3. Design

### 3.1 Interface

```solidity
function swapAndPay(
    uint256 amountOut,      // exact (gross) amount of the payment request, in tokenOut
    uint256 amountInMax,    // maximum the payer agrees to hand over, in tokenIn
    address[] calldata path,// [tokenIn, ..., tokenOut]
    address recipient,      // who gets paid
    bytes32 paymentRef,     // payment request reference (order / invoice)
    uint256 deadline
) external returns (uint256 amountIn);

function payDirect(address token, uint256 amount, address recipient, bytes32 paymentRef) external;

function quoteSwapAndPay(uint256 amountOut, address[] calldata path)
    external view returns (uint256 amountIn, uint256 fee, uint256 netToRecipient);
```

> `paymentRef` is used instead of `reference` because `reference` is a reserved word in Solidity.

### 3.2 `swapAndPay` flow

1. Validate: `recipient != 0`, amounts > 0, `path.length >= 2`, `tokenIn != tokenOut`.
2. Transfer `amountInMax` of `tokenIn` from the payer to the contract.
3. `forceApprove(router, amountInMax)`.
4. `router.swapTokensForExactTokens(amountOut, amountInMax, path, address(this), deadline)`.
5. Reset the router allowance to 0.
6. Return the leftover (`amountInMax - amountIn`) to the payer.
7. `fee = amountOut * 10 / 10_000`: send `amountOut - fee` to the recipient and `fee` to the treasury.
8. Emit `Payment(paymentRef, payer, recipient, tokenIn, tokenOut, amountIn, amountOut, fee)`.

**Invariant:** at the end of any call, the contract has a **balance of 0** of every token involved and an **allowance of 0** to the router.

### 3.3 Decisions

| Decision | Reason |
|---|---|
| The fee is paid by whoever gets paid (deducted from `amountOut`) | Same as with a card; the payer sees a clean price |
| Fee in the output token | The treasury accumulates stablecoins: simple accounting and no volatility |
| `payDirect` with no fee | Encourages adoption; there is no conversion to charge for |
| No owner, no pause, no proxy | Principle of immutability and censorship resistance |
| `immutable` Uniswap V2 router | Only liquidity source in this iteration; V3/Curve will come as a new version |

## 4. Test plan

### 4.1 Unit (mocks, no network): `test/TruekaRouter.t.sol`
- Constructor: rejects zero addresses and stores router and treasury.
- `swapAndPay`: the recipient receives the net amount, the treasury the fee, the payer is charged only `amountIn` and receives the leftover.
- Invariant: contract balance = 0 and router allowance = 0.
- Emits the `Payment` event with the correct values.
- Reverts: zero recipient, zero amount, invalid `path`, same token, insufficient `amountInMax`, expired `deadline`.
- `payDirect`: transfers 100%, no fee, emits the event and applies its reverts.
- `quoteSwapAndPay` matches the actual execution.
- **Fuzzing:** for any `amountOut`, `net + fee == amountOut` holds and the contract balance is 0.

### 4.2 Integration (Arbitrum One fork): `test/TruekaRouter.fork.t.sol`
Uses real Uniswap V2 liquidity on Arbitrum:
- ARB → USDC (direct pair).
- WETH → USDC.
- ARB → WETH → USDC (multi-hop).
- USDT → USDC (stablecoins).
- Revert when `amountInMax` is lower than the quote.

```bash
forge test                                   # everything (the fork uses the public RPC by default)
forge test --no-match-contract Fork          # unit tests only, no network
ARBITRUM_RPC_URL=<your_rpc> forge test --match-contract Fork -vvv
```

## 5. Network strategy: Arbitrum Sepolia vs. Arbitrum One

| Environment | What it is for | Limitation |
|---|---|---|
| **Local Arbitrum One fork** (Anvil / `forge test --fork-url`) | **Main development and testing environment.** Real liquidity and tokens, zero cost | Not useful for testing with real wallets and users |
| **Arbitrum Sepolia** (testnet) | Test the deployment, the frontend, the wallets and the payment request QR codes end to end | Liquidity almost nonexistent or artificial; you have to create your own tokens and pools. It is worth checking the Uniswap documentation for which versions have an official deployment there |
| **Arbitrum One** (mainnet), controlled pilot | Validate with real merchants and users | Real money: requires a prior security review |

**Recommendation:**
1. Develop and test against a **mainnet fork** (this plan).
2. Use **Arbitrum Sepolia** only once the frontend exists, with our own *mock* tokens and pools, to rehearse the deployment and the user experience.
3. Launch a **pilot on Arbitrum One** with a few known merchants and small amounts, after the tests, the fuzzing and an independent security review. Since the contract does not hold funds, the maximum risk per user is limited to the transaction they are signing. Even so, a formal audit is mandatory before an open launch.

## 6. Acceptance criteria
- [x] `forge build` with no errors or relevant warnings.
- [x] All unit and fork tests pass.
- [x] The 0-balance and 0-allowance invariant is verified in the tests.
- [x] `forge fmt --check` clean.
- [x] Documentation updated (README).

---

# Development plan: migration to Uniswap V3 (Iteration 1b)

## 1. Reason

Measurements on Arbitrum One (December 2026):

| Pair | V2 liquidity | V3 liquidity | Pool fee V2 → V3 |
|---|---|---|---|
| WETH/USDC | ~19,600 USDC | ~2,191,000 USDC (0.05% pool) | 0.30% → 0.05% |
| USDT/USDC | ~1,200 USDC | ~120,500 USDC (0.01% pool) | 0.30% → 0.01% |
| ARB/USDC | ~5,400 USDC | ~4,300 USDC (0.05% pool); ARB/WETH 0.05% with ~498 WETH | 0.30% → 0.05% |

Example: collecting **1,000 USDC** paid with WETH costs **0.7244 WETH on V3** versus **0.7666 WETH on V2** (V2 is ~5.8% more expensive). For medium and large payments, V2 is not competitive.

## 2. Scope

| Included | Detail |
|---|---|
| Liquidity source | The V2 Router is replaced by Uniswap V3's **SwapRouter02** (`0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45`) |
| Quoting | **QuoterV2** (`0x61fFE014bA17989E743c5F6cB21bF9697530B21e`) |
| Routes | Up to several hops, each with its own *fee tier* (0.01%, 0.05%, 0.30%, 1%) |
| Tests | Unit tests with V3 mocks + Arbitrum One fork with real V3 pools, including a 1,000 USDC payment |
| Out of scope | Guardian (only documented in `docs/guardian-security.md`), native ETH, Permit2, integrator fee |

V2 support is removed: this is a new immutable version of the contract and V3 is superior on the relevant pairs.

## 3. Design changes

### 3.1 New interface

```solidity
constructor(address swapRouter_, address quoter_, address treasury_);

function swapAndPay(
    uint256 amountOut,
    uint256 amountInMax,
    address[] calldata tokens, // [tokenIn, ..., tokenOut]
    uint24[]  calldata fees,   // fee tier of each hop; fees.length == tokens.length - 1
    address recipient,
    bytes32 paymentRef,
    uint256 deadline
) external returns (uint256 amountIn);

function quoteSwapAndPay(uint256 amountOut, address[] calldata tokens, uint24[] calldata fees)
    external returns (uint256 amountIn, uint256 fee, uint256 netToRecipient); // use with eth_call
```

### 3.2 Decisions

| Decision | Reason |
|---|---|
| The user passes `tokens[]` and `fees[]`; the contract encodes the `path` | Avoids mistakes when building bytes by hand and guarantees that the validated `tokenIn`/`tokenOut` match the actual route |
| The `exactOutput` `path` is encoded **reversed** (`tokenOut, fee, …, tokenIn`) | Uniswap V3 requires it for exact-output swaps |
| `deadline` validated in Trueka (`error Expired`) | `SwapRouter02` does not include `deadline` in its parameters |
| `quoteSwapAndPay` is not `view` | `QuoterV2` simulates the swap and reverts internally; it is called with `eth_call` (no gas for the user) |
| Kept: 0.10% fee, immutable treasury, `payDirect`, `nonReentrant`, allowance to 0, balance 0 | No changes to the business model or the guarantees |

## 4. Test plan

**Unit (mocks):** everything from iteration 1, adapted, plus:
- Validation of `fees.length == tokens.length - 1`.
- `Expired` revert when `deadline < block.timestamp`.
- The `path` sent to the router matches the expected reversed encoding byte for byte (1 and 2 hops).

**Arbitrum One fork (real V3 pools):**
- WETH → USDC (0.05%).
- ARB → USDC (0.05%).
- ARB → WETH → USDC (0.05% + 0.05%).
- USDT → USDC (0.01%).
- **1,000 USDC payment with WETH** (demonstrates V3's depth).
- Revert when `amountInMax` is lower than the quote.

## 5. Acceptance criteria
- [x] All unit and fork tests pass.
- [x] `forge fmt --check` and `forge lint` clean.
- [x] Documentation updated (README, payments, analysis).

---

# Development plan: payment requests with a unique ID, merchant signature and expiry (Iteration 2)

## 1. Problem

The contract already records `paymentRef` and the `Payment` event, but it lacks what a payment gateway needs:

| Missing | Consequence |
|---|---|
| Preventing duplicate payments | A customer who scans an order's QR code twice pays twice |
| Queryable "paid" status | The store has to go through events to know whether an order is paid |
| Payment request expiry | An old QR code remains valid with an outdated price |
| Tamper-proof amount | Anyone can edit the amount in the link; the store has to check it by hand |

## 2. Solution

**Payment requests signed by the merchant (EIP-712).** The merchant signs a `PaymentRequest` in their browser (no gas, no server):

```solidity
struct PaymentRequest {
    address recipient;   // who gets paid (and who signs)
    address tokenOut;    // token they want to receive
    uint256 amountOut;   // exact (gross) amount
    bytes32 paymentRef;  // order ID, e.g. "ORD-2026-0001"
    uint256 expiry;      // payment request expiry (timestamp)
    bool    singleUse;   // true = order (paid only once); false = reusable static QR code
}
```

The contract verifies the signature. Therefore, nobody can alter the amount, the token or the recipient, or use an expired payment request.

**Unique payment ID and on-chain status:**

```solidity
enum PaymentStatus { None, Paid, Cancelled }
paymentId = keccak256(abi.encode(recipient, paymentRef)); // unique per merchant
mapping(bytes32 => PaymentStatus) public paymentStatus;
```

## 3. New functions

| Function | Who calls it | What it does |
|---|---|---|
| `payRequest(req, sig)` | Payer | Pays a signed payment request with the same token (no fee) |
| `swapAndPayRequest(req, sig, amountInMax, tokens, fees, deadline)` | Payer | Pays a signed payment request with any token (0.10% fee); `tokens[last]` must be `req.tokenOut` |
| `cancelPaymentRequest(paymentRef)` | Merchant | Voids one of their own payment requests (for example, a cancelled order or a static QR code with an old price) |
| `isPaid(recipient, paymentRef)` | Anyone (`view`) | `true` if the single-use payment request has already been paid |
| `paymentStatus(paymentId)` | Anyone (`view`) | `None`, `Paid` or `Cancelled` |
| `paymentId(recipient, paymentRef)` | Anyone (`pure`) | Computes the unique ID |
| `hashPaymentRequest(req)` / `domainSeparator()` | Frontend (`view`) | Helpers for signing and verifying |

The open functions `swapAndPay` and `payDirect` **are kept** for unsigned payments (for example, tips or very simple QR codes). They neither read nor modify `paymentStatus`. If they did, a third party could mark someone else's order as "paid" by paying 1 cent.

The `Payment` event adds the field `bool verified`: `true` when the payment corresponds to a payment request signed by the merchant.

## 4. Rules

1. **Signer = `recipient`.** Accepts regular wallets (EOAs) and **smart wallets via ERC-1271** (for example, a Safe). *Updated during the frontend work:* ECDSA is validated first and then ERC-1271, because plain `SignatureChecker` rejected EOAs with an EIP-7702 delegation (see the frontend plan in the dApp repository, section 9).
2. **EIP-712 domain:** `name = "Trueka"`, `version = "1"`, `chainId` and the contract address. A signature is not valid on another network or another contract.
3. **Single-use:** if `paymentStatus` is `Paid`, it reverts with `AlreadyPaid`. Otherwise, it is marked as `Paid` in the same transaction.
4. **Reusable:** can be paid many times as long as it is not expired or cancelled; it does not change the status.
5. **Cancelled:** any signed payment request with that reference reverts with `RequestCancelled`. The merchant can only cancel their own references, because the ID includes `msg.sender`.
6. **Expired:** if `block.timestamp > expiry`, it reverts with `RequestExpired`.
7. Kept: the 0.10% fee on swaps, 0% on direct payments, the immutable treasury and the 0-balance and 0-allowance guarantee.

## 5. Test plan

**Unit:**
- The EIP-712 digest computed independently in the test matches `hashPaymentRequest` (validates the typehash and the domain).
- `payRequest`: pays, marks `Paid` and emits `Payment` with `verified = true`.
- Duplicate payment of a single-use payment request → `AlreadyPaid`.
- Reusable payment request: can be paid twice and does not mark `Paid`.
- Expired → `RequestExpired`; someone else's signature → `InvalidSignature`; altered amount → `InvalidSignature`.
- `cancelPaymentRequest`: blocks single-use and reusable payment requests; something already paid cannot be cancelled, nor cancelled twice; a third party cannot cancel someone else's references.
- `swapAndPayRequest`: pays with conversion and fee; `tokens[last] != req.tokenOut` → `TokenMismatch`; duplicate → `AlreadyPaid`.
- Merchant with a smart wallet (ERC-1271): the signature is valid.
- Open payments do not alter `paymentStatus`.

**Arbitrum One fork:** `swapAndPayRequest` with a signed payment request paid with WETH through V3; a second attempt reverts with `AlreadyPaid`.

## 6. Acceptance criteria
- [x] All unit and fork tests pass.
- [x] `forge fmt --check` and `forge lint` clean.
- [x] Integration guide for merchants (`docs/merchant-integration.md`).

---

# Frontend

The frontend (merchant dashboard and payment page) lives in the dApp repository; this repository contains only the contracts.

---

# Iteration 3a: native ETH payments

The plan is in [`plan-eth-payments.md`](plan-eth-payments.md).

---

# Iteration 3b: Permit2 payments

The plan is in [`plan-permit2.md`](plan-permit2.md).

---

# Refactor and audit preparation

- Plan for the modular refactor (A + B): [`plan-refactor.md`](plan-refactor.md)
- Pending decision on open payments (C): [`decision-open-payments.md`](decision-open-payments.md)
- Audit preparation (D): [`pre-audit.md`](pre-audit.md)
- Plan to remove open payments (decision C, option 2): [`plan-remove-open-payments.md`](plan-remove-open-payments.md)
- Emergency guardian (option B) and execution of the audit preparation: [`plan-guardian-and-pre-audit.md`](plan-guardian-and-pre-audit.md)
