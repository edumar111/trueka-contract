#!/usr/bin/env bash
# Guided deployment of TruekaRouter to Arbitrum Sepolia (421614), verified on Arbiscan and Sourcify.
# See docs/plan-arbitrum-sepolia.md and docs/contract-verification.md.
#
#   ./scripts/deploy-sepolia.sh            # checks, runs the tests, simulates, asks for confirmation, deploys and verifies
#   ./scripts/deploy-sepolia.sh --dry-run  # only checks and simulates (sends no transactions)
#   ./scripts/deploy-sepolia.sh --resume   # does not redeploy: resumes from the checks using the latest
#                                          # deployment (broadcast/Deploy.s.sol/421614/run-latest.json)
#
# Reads .env from the repo root (ignored by git; see .env.example). Variables already set in the environment win.
#   TREASURY, GUARDIAN        treasury and guardian (must differ)
#   ETHERSCAN_API_KEY         Etherscan v2 API key (a single one for all networks): verifies on Arbiscan
#   DEPLOYER_ACCOUNT          Foundry keystore account (default: deployer)
#   DEPLOYER_ADDRESS          (optional) public address of that account; if missing, derived by asking for the password
#   ARBITRUM_SEPOLIA_RPC_URL  (optional) your own RPC
# The private key never goes through this script: forge takes it from the keystore (--account) and asks for the password.
#
# Records (versioned in git; public data only):
#   deployments/logs/arbitrum-sepolia-<date>.log      full output of this run, with its result
#   deployments/arbitrum-sepolia.json                 current deployment (address, L2 block, tx, parameters, verification)
#   deployments/history/arbitrum-sepolia-<date>.json  copy of the Foundry broadcast (transaction and receipt)
set -euo pipefail
cd "$(dirname "$0")/.."

DRY_RUN=false
RESUME=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true
[[ "${1:-}" == "--resume" ]] && RESUME=true

CHAIN_ID=421614
EXPLORER=https://sepolia.arbiscan.io
SWAP_ROUTER=0x101F443B4d1b059569D643917553c771E1b9663E
QUOTER=0x2779a0CC1c3e0E44D2542EC3e79e3864Ae93Ef0B
WETH=0x980B62Da83eFf3D4576C647993b0c1D7faf17c73
PERMIT2=0x000000000022D473030F116dDEE9F6B43aC78BA3
MIN_BALANCE_WEI=1000000000000000 # 0.001 ETH (the deployment uses ~3.4M gas: less than 0.0003 ETH)

# ------------------------------------------------------------------ log
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p deployments/logs deployments/history
LOG="deployments/logs/arbitrum-sepolia-$STAMP.log"
# All output (forge's included) goes to the screen and to the log, without colors. The keystore password does not
# go through here (forge reads it directly from the terminal) and .env is never printed.
exec > >(tee >(perl -pe 'BEGIN { $| = 1 } s/\e\[[0-9;]*m//g' >>"$LOG")) 2>&1
echo "Arbitrum Sepolia deployment — $STAMP (UTC) — deploy-sepolia.sh $* — commit $(git rev-parse --short HEAD)$(git diff --quiet || echo ' (with uncommitted changes)') — $(forge --version 2>/dev/null | head -1)"
on_exit() {
  local code=$?
  if ((code == 0)); then echo "--- Result: OK"; else echo "--- Result: ERROR (code ${code})"; fi
  sleep 0.5 # let the log finish writing
}
trap on_exit EXIT

ok() { printf '  \033[32m✓\033[0m %s\n' "$*"; }
info() { printf '\n\033[1m%s\033[0m\n' "$*"; }
fail() {
  printf '  \033[31m✗ %s\033[0m\n' "$*" >&2
  exit 1
}

# ------------------------------------------------------------------ configuration
# Load .env without overriding what is already in the environment (and without executing it as code)
if [[ -f .env ]]; then
  while IFS='=' read -r key value; do
    [[ "$key" =~ ^(TREASURY|GUARDIAN|DEPLOYER_ACCOUNT|DEPLOYER_ADDRESS|ETHERSCAN_API_KEY|ARBITRUM_SEPOLIA_RPC_URL)$ ]] || continue
    value="${value%%#*}"
    value="$(echo "$value" | tr -d '"'"'"' ')"
    [[ -z "${!key:-}" ]] && export "$key=$value"
  done < <(grep -E '^[A-Z_]+=' .env)
fi
ACCOUNT="${DEPLOYER_ACCOUNT:-deployer}"
RPC="${ARBITRUM_SEPOLIA_RPC_URL:-https://sepolia-rollup.arbitrum.io/rpc}"

info "1/7 Configuration"
# Read the full list before searching: with pipefail, `cast wallet list | grep -q` fails if grep exits
# early (SIGPIPE).
WALLETS="$(cast wallet list 2>/dev/null || true)"
grep -q "^${ACCOUNT} " <<<"$WALLETS" || fail "Account '${ACCOUNT}' does not exist in the keystore (cast wallet list)"
ok "Keystore: ${ACCOUNT}"
if [[ -z "${DEPLOYER_ADDRESS:-}" ]]; then
  echo "  DEPLOYER_ADDRESS is not in .env: deriving it from the keystore (asks for the password)."
  DEPLOYER_ADDRESS="$(cast wallet address --account "$ACCOUNT")"
fi
for var in DEPLOYER_ADDRESS TREASURY GUARDIAN; do
  value="${!var:-}"
  [[ "$value" =~ ^0x[0-9a-fA-F]{40}$ ]] || fail "$var is not a valid address: '${value}'"
  [[ "$value" != "0x0000000000000000000000000000000000000000" ]] || fail "$var cannot be the zero address"
done
[[ "$(echo "$TREASURY" | tr 'A-F' 'a-f')" != "$(echo "$GUARDIAN" | tr 'A-F' 'a-f')" ]] ||
  fail "GUARDIAN must differ from TREASURY"
[[ -n "${ETHERSCAN_API_KEY:-}" ]] || fail "ETHERSCAN_API_KEY missing in .env (needed to verify on Arbiscan)"
ok "Deployer: ${DEPLOYER_ADDRESS}"
ok "Treasury: ${TREASURY}"
ok "Guardian: ${GUARDIAN}"

# ------------------------------------------------------------------ network and balance
info "2/7 Network and balance"
chain="$(cast chain-id --rpc-url "$RPC")"
[[ "$chain" == "$CHAIN_ID" ]] || fail "The RPC points to network ${chain}; expected ${CHAIN_ID}"
ok "RPC on Arbitrum Sepolia (${CHAIN_ID})"
balance="$(cast balance "$DEPLOYER_ADDRESS" --rpc-url "$RPC")"
python3 -c "import sys; sys.exit(0 if int('$balance') >= $MIN_BALANCE_WEI else 1)" ||
  fail "Insufficient balance: $(cast from-wei "$balance") ETH (minimum 0.001 Arbitrum Sepolia ETH)"
ok "Balance: $(cast from-wei "$balance") ETH"

RUN="broadcast/Deploy.s.sol/${CHAIN_ID}/run-latest.json"
if $RESUME; then
  [[ -f "$RUN" ]] || fail "--resume: no previous deployment in ${RUN}"
  info "3-5/7 Resuming the existing deployment (no tests, simulation or new transactions)"
else
  # The record points to a commit: a real deployment requires everything committed.
  if ! $DRY_RUN; then
    [[ -z "$(git status --porcelain)" ]] || fail "There are uncommitted changes: commit before deploying"
    ok "Clean tree at commit $(git rev-parse --short HEAD)"
  fi

  # ---------------------------------------------------------------- quality
  info "3/7 Tests (includes the Arbitrum Sepolia fork with the same addresses)"
  forge build >/dev/null
  ARBITRUM_SEPOLIA_RPC_URL="$RPC" forge test --no-match-contract '^TruekaRouterForkTest$' >/dev/null ||
    fail "Some tests are failing: not deploying (forge test -vv for details)"
  ok "Tests and Sepolia fork green"

  # ---------------------------------------------------------------- simulation
  info "4/7 Simulation (sends nothing)"
  TREASURY="$TREASURY" GUARDIAN="$GUARDIAN" forge script script/Deploy.s.sol --rpc-url "$RPC" \
    --sender "$DEPLOYER_ADDRESS" 2>&1 | grep -E 'TruekaRouter:|SwapRouter02|QuoterV2|WETH:|Estimated (total gas|amount)' | sed 's/^/  /'

  if $DRY_RUN; then
    info "Dry run finished. To deploy: ./scripts/deploy-sepolia.sh"
    exit 0
  fi

  # ---------------------------------------------------------------- deployment
  info "5/7 Deployment"
  read -r -p "  Deploy to Arbitrum Sepolia with this configuration? Type 'deploy': " answer
  [[ "$answer" == "deploy" ]] || fail "Cancelled"
  TREASURY="$TREASURY" GUARDIAN="$GUARDIAN" forge script script/Deploy.s.sol --rpc-url "$RPC" \
    --account "$ACCOUNT" --sender "$DEPLOYER_ADDRESS" --broadcast --verify --slow
fi

ADDR=$(cast to-check-sum-address "$(jq -r '.transactions[] | select(.transactionType=="CREATE" and .contractName=="TruekaRouter") | .contractAddress' "$RUN")")
TX=$(jq -r '.transactions[] | select(.transactionType=="CREATE" and .contractName=="TruekaRouter") | .hash' "$RUN")
# L2 block from the receipt (on Arbitrum, block.number inside the script is an approximate L1 block)
BLOCK=$(cast to-dec "$(jq -r --arg tx "$TX" '.receipts[] | select(.transactionHash==$tx) | .blockNumber' "$RUN")")
GAS=$(cast to-dec "$(jq -r --arg tx "$TX" '.receipts[] | select(.transactionHash==$tx) | .gasUsed' "$RUN")")
ok "TruekaRouter: ${ADDR} (block ${BLOCK})"

# ------------------------------------------------------------------ on-chain checks
info "6/7 On-chain checks"
[[ "$(cast code "$ADDR" --rpc-url "$RPC")" != "0x" ]] || fail "No code at ${ADDR}"
expect() { # description, actual value, expected value
  local got
  got="$(echo "$2" | sed -E 's/ \[[^]]*\]$//' | tr 'A-F' 'a-f')"
  [[ "$got" == "$(echo "$3" | tr 'A-F' 'a-f')" ]] && ok "$1" || fail "$1: got '$2', expected '$3'"
}
call() { cast call "$ADDR" "$1" --rpc-url "$RPC"; }
expect "treasury()" "$(call 'treasury()(address)')" "$TREASURY"
expect "guardian()" "$(call 'guardian()(address)')" "$GUARDIAN"
expect "swapRouter()" "$(call 'swapRouter()(address)')" "$SWAP_ROUTER"
expect "quoter()" "$(call 'quoter()(address)')" "$QUOTER"
expect "weth()" "$(call 'weth()(address)')" "$WETH"
expect "permit2()" "$(call 'permit2()(address)')" "$PERMIT2"
expect "PAY_FEE_BPS() = 10 (0.10%)" "$(call 'PAY_FEE_BPS()(uint256)')" "10"
expect "Not paused" "$(call 'isPaused()(bool)')" "false"

# ------------------------------------------------------------------ source code verification
info "7/7 Source code verification"
ARGS=$(cast abi-encode "c(address,address,address,address,address,address)" \
  "$SWAP_ROUTER" "$QUOTER" "$TREASURY" "$WETH" "$PERMIT2" "$GUARDIAN")
# Arbiscan (Etherscan v2). If the deployment's --verify already did it, it replies that it is already verified.
forge verify-contract "$ADDR" src/TruekaRouter.sol:TruekaRouter --chain "$CHAIN_ID" --verifier etherscan \
  --constructor-args "$ARGS" --watch 2>&1 | grep -E 'verified|Verified|Pass|Fail|Error' | sed 's/^/  /' || true
ARBISCAN=$(curl -s "https://api.etherscan.io/v2/api?chainid=${CHAIN_ID}&module=contract&action=getsourcecode&address=${ADDR}&apikey=${ETHERSCAN_API_KEY}" |
  jq -r 'if (.result[0].SourceCode // "") != "" then "verified" else "not_verified" end')
[[ "$ARBISCAN" == "verified" ]] && ok "Arbiscan: verified" || fail "Arbiscan: the code did not get verified"
# Sourcify (open, no API key)
forge verify-contract "$ADDR" src/TruekaRouter.sol:TruekaRouter --chain "$CHAIN_ID" --verifier sourcify \
  --constructor-args "$ARGS" --watch >/dev/null 2>&1 || true
SOURCIFY=$(curl -s "https://sourcify.dev/server/v2/contract/${CHAIN_ID}/${ADDR}" | jq -r '.match // "not_verified"')
[[ "$SOURCIFY" == "exact_match" || "$SOURCIFY" == "match" ]] && ok "Sourcify: ${SOURCIFY}" ||
  fail "Sourcify: the code did not get verified (${SOURCIFY})"

# ------------------------------------------------------------------ records
# Deployment date: the broadcast's (not this run's, which may be a later --resume)
DEPLOYED_AT=$(python3 -c "import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])/1000, datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ'))" "$(jq -r .timestamp "$RUN")")
RECORD=deployments/arbitrum-sepolia.json
COMMIT=$(git rev-parse HEAD)
DEPLOY_LOG="$LOG"
if $RESUME && [[ -f "$RECORD" ]] && [[ "$(jq -r .truekaRouter "$RECORD")" == "$ADDR" ]]; then
  # Same deployment: keep the commit and log from when it was deployed; this run is recorded as a re-check
  COMMIT=$(jq -r .commit "$RECORD")
  DEPLOY_LOG=$(jq -r .log "$RECORD")
fi
HISTORY="deployments/history/arbitrum-sepolia-${DEPLOYED_AT}.json"
[[ -f "$HISTORY" ]] || cp "$RUN" "$HISTORY"
jq -n \
  --arg network "arbitrum-sepolia" --argjson chainId "$CHAIN_ID" \
  --arg truekaRouter "$ADDR" --argjson blockNumber "$BLOCK" --arg transactionHash "$TX" --argjson gasUsed "$GAS" \
  --arg deployer "$DEPLOYER_ADDRESS" --arg treasury "$TREASURY" --arg guardian "$GUARDIAN" \
  --arg swapRouter "$SWAP_ROUTER" --arg quoter "$QUOTER" --arg weth "$WETH" --arg permit2 "$PERMIT2" \
  --arg commit "$COMMIT" --arg deployedAt "$DEPLOYED_AT" \
  --arg explorer "${EXPLORER}/address/${ADDR}#code" --arg log "$DEPLOY_LOG" --arg lastCheckLog "$LOG" \
  --argjson verification "{\"arbiscan\":\"${ARBISCAN}\",\"sourcify\":\"${SOURCIFY}\",\"sourcifyUrl\":\"https://repo.sourcify.dev/${CHAIN_ID}/${ADDR}\"}" \
  '$ARGS.named' >"$RECORD"
ok "Record in ${RECORD}"

info "Done"
echo "  TruekaRouter: ${EXPLORER}/address/${ADDR}#code"
echo "  Deployment block: ${BLOCK} (index Payment events from there)"
echo "  Next: review the contract on Arbiscan and commit deployments/."
echo "  Log: ${LOG}"
