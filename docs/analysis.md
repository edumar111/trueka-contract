# Analysis: Trueka, decentralized swaps and payments on Arbitrum

**Scope:** Arbitrum only and fully decentralized, with no cross-chain bridges and no crypto ↔ fiat conversion.

---

## 0. Starting point: the `SwapApp` prototype

`SwapApp` is a Solidity 0.8.24 contract (Foundry project) built on top of the **Uniswap V2 Router on Arbitrum** (`0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24`).

Flow of `swapTokens(amountIn, amountOutMin, path, deadline)`:

1. Takes `amountIn` from the user with `safeTransferFrom`.
2. Authorizes the Router to spend those tokens (`approve`).
3. Executes `swapExactTokensForTokens` along a route (`path`), with a minimum output (`amountOutMin`) and a deadline (`deadline`).
4. The resulting tokens go straight to the user and the `SwapTokens` event is emitted.

The test runs on an Arbitrum mainnet fork and swaps 5 USDT for DAI.

In short, it is **our own layer on top of an AMM**: non-custodial, permissionless and open to anyone. It is the building block of any swap product.

---

## 1. The problem it solves within these constraints

By removing bridges and fiat, the project stops being a "global gateway" and becomes a **swap and payments protocol that lives inside Arbitrum**. It still addresses a global need: anyone in the world with a wallet can use it, without asking anyone for permission.

| Need | 100% Arbitrum solution |
|---|---|
| **Protect value against volatility** | Swap ETH, ARB or any token to USDC/USDT/DAI in one click, with fees of a few cents |
| **Pay and get paid in crypto without intermediaries** | The customer pays with whatever token they hold and the merchant receives a stablecoin in the same transaction |
| **Person-to-person transfers** | A user sends USDC and the recipient receives the token they chose, all within Arbitrum |
| **Fair price** | Compare pools across several Arbitrum DEXs and pick the best route |
| **Scheduled savings (DCA)** | Automatic periodic purchases, for example 10 USDC into ETH every week |
| **No counterparty risk** | The contract never holds funds: they come in and go out in the same transaction |

**Value proposition:**

> *"Swap and pay with any token on Arbitrum, at the best price, non-custodial, with no sign-up and with no one able to block you."*

---

## 2. Decentralized architecture

```
┌──────────────────────────────────────────────────────────┐
│ Static frontend on IPFS + ENS domain                     │
│ (serverless: reads the blockchain via public RPC)        │
├──────────────────────────────────────────────────────────┤
│ On-chain quoting: Uniswap V3 QuoterV2                    │
│ + Chainlink oracle (Arbitrum) as a price reference       │
├──────────────────────────────────────────────────────────┤
│ Trueka Router (immutable, ownerless)                     │
│  • swapTokens          token → token                     │
│  • swapETHForTokens    ETH → token                       │
│  • swapTokensForETH    token → ETH                       │
│  • swapAndPay          token → stable → recipient        │
│  • swapWithPermit      signature + swap in a single tx   │
├──────────────────────────────────────────────────────────┤
│ Liquidity on Arbitrum: Uniswap V3 (implemented); future: │
│ Camelot, Curve (stablecoins)                             │
└──────────────────────────────────────────────────────────┘
```

### Decentralized design principles

- **Immutable contract:** no `Ownable`, no `pause`, no upgradeable proxy. Nobody can change the rules or freeze the protocol. If something needs improving, a new version is deployed and users choose which one to use.
- **Non-custodial:** the contract balance should always be zero at the end of each transaction.
- **No backend:** the frontend on IPFS reads data from the blockchain directly and anyone can host a copy.
- **Optional and immutable fee:** it can be set in the constructor, for example 0.1% to a treasury controlled by a DAO or multisig, with no way to modify it afterwards. With a 0% fee it would be a pure public good.

---

## 3. Technical findings in the prototype (applied to Arbitrum)

| # | Finding | Location | Recommendation |
|---|---|---|---|
| 1 | `approve` instead of `forceApprove` | `src/SwapApp.sol:21` | Use SafeERC20's `forceApprove`. It is more robust with non-standard tokens |
| 2 | `path` and `amountIn` are not validated | `src/SwapApp.sol:19` | `require(path_.length >= 2 && amountIn_ > 0)`, with custom errors |
| 3 | Only works token→token | — | Add native ETH swaps: on Arbitrum gas is paid in ETH and many users only hold that |
| 4 | Only uses Uniswap V2 | — | **Resolved:** `TruekaRouter` uses Uniswap V3 (SwapRouter02 + QuoterV2). See Iteration 1b in `docs/plan-development.md`. Curve or other DEXs remain a future improvement |
| 5 | The event does not record the user | `src/SwapApp.sol:13` | Add `address indexed user` so indexers (The Graph) can track activity |
| 6 | No protection against an `amountOutMin` of 0 | — | Validate in the frontend against Chainlink. Optionally, reject an `amountOutMin` equal to 0 on-chain |
| 7 | No support for fee-on-transfer tokens | — | Add the `...SupportingFeeOnTransferTokens` variant |
| 8 | Two transactions are needed (approve + swap) | — | Support EIP-2612 `permit` or Permit2 to do it all in one |
| 9 | Test with a hardcoded `deadline` and no negative cases | `test/SwapApp.t.sol:29` | Use `block.timestamp + 300`. Add tests for exceeded slippage, expired deadline, invalid `path`, and amount fuzzing |
| 10 | `out/` and `cache/` tracked in git | repo | Add them to `.gitignore` |

> **Deliberately ruled out (for now):** `Pausable` and `rescueTokens`. Both need an administrator, which contradicts the immutability principle. For the pilot, a limited and renounceable emergency guardian was documented: see `docs/guardian-security.md`. The cost is that tokens someone sends to the contract by mistake remain trapped. This is the usual trade-off in immutable protocols.

---

## 4. Remaining risks

- **MEV and sandwich attacks:** on Arbitrum the sequencer orders transactions first-come, first-served (FCFS), which reduces this risk, but a well-computed `amountOutMin` is still mandatory.
- **Low liquidity in some pairs:** causes high price impact. The frontend must show it and warn the user.
- **Stablecoin issuer risk:** USDC and USDT can freeze addresses. DAI/USDS is more decentralized.
- **Arbitrum sequencer:** it is centralized for now. If it goes down, there is the forced inclusion path from L1, although it is slower.
- **Audit:** since it is immutable there is no way to fix bugs after deployment, so tests, fuzzing and an external review are critical before going to mainnet.

---

## 5. Roadmap (Arbitrum only)

1. **Phase 1, harden the core:** findings 1, 2, 5, 9 and 10, plus native ETH swaps.
2. **Phase 2, payments:** `swapAndPay(tokenIn, amountIn, stableOut, minOut, recipient)` so that merchants and individuals always receive a stablecoin.
3. **Phase 3, best price:** adapters for Uniswap V3 and Curve, with the route chosen off-chain in the frontend by comparing on-chain quotes.
4. **Phase 4, user experience:** Permit2 (a single transaction) and a frontend on IPFS + ENS.
5. **Phase 5 (optional), automation:** limit orders and DCA executed by open keepers. Anyone can execute them in exchange for a small reward, without depending on a central operator.

---

## Conclusion

Even without bridges or fiat, Trueka can be a **non-custodial, immutable swap and payments protocol on Arbitrum**. Anyone with a wallet could use it to protect themselves from volatility, pay, get paid and save in stablecoins, with fees of a few cents and without depending on any company. The most urgent work is hardening the contract (findings 1 to 3) and adding `swapAndPay`, which is what turns it from "just another swap" into a payments tool.
