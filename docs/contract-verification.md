# Contract source code verification: Arbiscan (Etherscan) and Sourcify

## 1. What "verifying" a contract means and why it matters

Only the **bytecode** (machine code) lives on the blockchain. Verifying means publishing the source code and the compiler configuration so that anyone can recompile it and check that it produces **exactly** that bytecode. For Trueka it matters because:

- **Trust without asking for it:** merchants and customers can check that the contract moving their money is the audited one (`v1.0.2-audit-candidate`) and not another.
- **Wallets and explorers:** with verified code, wallets and explorers decode calls ("payRequest with 5 USDC") instead of showing hexadecimal data.
- **Auditing and incident response:** auditors and security tools read the code directly from the address.

**Important:** verifying makes the contract code **public**. The repo is private today, but the code of a contract that handles payments must be public anyway: that is how the market audits it.

## 2. The two methods

| | **Arbiscan** (Etherscan) | **Sourcify** |
|---|---|---|
| What it is | Commercial block explorer (Etherscan company). Arbiscan is its Arbitrum version | **Open, decentralized** verification service (an Ethereum Foundation project, open source) |
| Requires | **API key** (Etherscan v2: a single one for all its networks) | **Nothing**: no account or key |
| Cost | Free plan with limits: ~3 requests/s and 100,000/day; does not include every network | Free, with no limits of its own for verifying |
| Where the code is shown | On sepolia.arbiscan.io / arbiscan.io (the most used explorer) | On repo.sourcify.dev, on **Blockscout** and in tools that query Sourcify (wallets, Remix, Foundry, etc.) |
| Match level | "Verified" (yes/no) | **`exact_match`** (byte for byte, including the metadata hash: the source code is identical, down to the comments) or `match` (identical except for the metadata hash) |
| Where the files are kept | In Etherscan's private database | In a **public, downloadable** repository (full metadata, compiler standard input, ABI and NatSpec documentation), mirrored by others |
| Command (Foundry) | `forge verify-contract … --verifier etherscan` (key in `ETHERSCAN_API_KEY`) | `forge verify-contract … --verifier sourcify` |

## 3. What happened with TruekaRouter on Arbitrum Sepolia (2026-12-17)

Contract `0x0c30073a039f336b3D993e488EB7920A22A710C4`:

1. **Sourcify** → `exact_match` (creation and runtime code), no key.
2. Sourcify **automatically forwards** each verification to other explorers. According to the Sourcify job result:
   - **Blockscout:** accepted (arbitrum-sepolia.blockscout.com). I could not confirm it automatically because the site blocks automated requests with Cloudflare; it can be checked in the browser.
   - **Etherscan / Arbiscan:** **rejected**: `Daily limit of 500 source code submissions reached`. Sourcify uses a **daily quota shared** with all its users, and that day it was used up.
3. That is why Arbiscan still did not show the code, and it was verified **directly with our API key** → `Pass - Verified`.

**Practical conclusion:** Sourcify's forwarding to Arbiscan exists, but it is **best effort** (it depends on a shared quota). It cannot be relied on for the explorer people use most.

## 4. Is Sourcify a better alternative?

**As the only method, no. As a complement, yes, and at no cost.** They are complementary, not substitutes.

### Advantages of Sourcify
- **No key, no account and no limits of its own:** it fits "no costs at the start" and does not depend on a company.
- **Stronger verification:** `exact_match` proves the source code is *identical* (metadata included), not just that it compiles to the same bytecode.
- **Open and portable:** the files are public and downloadable. If an explorer disappears or changes its terms, the verification still exists.
- **Consistent with Trueka:** "no custody, no sign-up, no one can block you" also applies to verification: it does not depend on an account with a commercial service.
- **Reaches Blockscout and tools** that query Sourcify.

### Disadvantages of Sourcify
- **Arbiscan does not show it reliably:** forwarding fails when the shared quota runs out. Most users (and many wallets) look at **Arbiscan**: if it says "not verified" there, it breeds distrust even if Sourcify says `exact_match`.
- **Less known** among merchants and end users.

### Advantages of Arbiscan
- **It is where people look:** Arbiscan's green check is the most recognized trust signal.
- It decodes transactions and events in Arbitrum's most used explorer.

### Disadvantages of Arbiscan
- **Requires an API key** and depends on a company (free plan with limits that may change).
- Yes/no verification, with files in a closed database.

## 5. Recommendation (what `scripts/deploy-sepolia.sh` already does)

**Always verify on both**, in the same deployment:

1. **Arbiscan** with our key (`forge script --verify` + API check): the visible trust signal.
2. **Sourcify** (no key): a public, open and permanent `exact_match`, which also reaches Blockscout.

The script fails if either of them is not verified, and saves both results in `deployments/arbitrum-sepolia.json` (`verification.arbiscan` and `verification.sourcify`).

**For mainnet** the same criterion applies, with two additions:
- Use a **Trueka-specific Etherscan API key** (one key per project prevents one project's usage from exhausting the other's quota and allows revoking it separately).
- Publish links to **both** verifications in the merchant documentation, together with the audited tag, so that anyone can check that the deployed contract is the audited one.

## 6. How to check it yourself

```bash
# Sourcify (no key)
curl -s https://sourcify.dev/server/v2/contract/421614/0x0c30073a039f336b3D993e488EB7920A22A710C4 | jq .match
# Arbiscan: https://sepolia.arbiscan.io/address/0x0c30073a039f336b3D993e488EB7920A22A710C4#code
# Re-run the verification of the current deployment (no transactions):
./scripts/deploy-sepolia.sh --resume
```

## Sources

- Sourcify: [exact match vs match](https://docs.sourcify.dev/docs/exact-match-vs-match/), [external verifiers (forwarding)](https://docs.sourcify.dev/docs/external-verifiers/), [FAQ](https://docs.sourcify.dev/docs/faq), [2025 recap](https://docs.sourcify.dev/blog/recap-2025/).
- Blockscout: [verification via Sourcify](https://docs.blockscout.com/devs/verification/contracts-verification-via-sourcify).
- Etherscan: [API v2 rate limits](https://docs.etherscan.io/etherscan-v2/rate-limits), [supported chains](https://docs.etherscan.io/etherscan-v2/supported-chains).
- Sourcify job result for TruekaRouter: `https://sourcify.dev/server/v2/verify/39ad0655-35b9-4f4a-9a6e-34bfdca9d01c` (`externalVerifications` field).
