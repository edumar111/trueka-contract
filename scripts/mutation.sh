#!/usr/bin/env bash
# Mutation testing: Gambit (Certora) generates the mutants of src/ and scripts/mutation_runner.py runs the Foundry
# suite against each one, in parallel, in copies of the repo outside the working tree (src/ is not modified).
# See docs/audit/mutation-testing.md.
#
# Requires the Gambit binary (official release from github.com/Certora/gambit, tested with v1.0.6):
#   GAMBIT=/path/to/gambit ./scripts/mutation.sh
# Optional variables: JOBS (workers, default 4), WORK (working directory), FOUNDRY_FUZZ_RUNS,
# FOUNDRY_INVARIANT_RUNS, FOUNDRY_INVARIANT_DEPTH, MUTATION_TIMEOUT (seconds per mutant).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"

GAMBIT="${GAMBIT:-gambit}"
JOBS="${JOBS:-4}"
WORK="${WORK:-$(mktemp -d)}"
SOLC=$( (find "$HOME/Library/Application Support/svm" "$HOME/.svm" -name "solc-0.8.24" -type f 2>/dev/null || true) | head -1)
[ -n "$SOLC" ] || { echo "solc 0.8.24 not found (run forge build first)." >&2; exit 1; }
mkdir -p "$WORK"
ln -sf "$SOLC" "$WORK/solc" # the svm path may contain spaces

# Gambit configuration. Absolute paths: Gambit resolves relative ones from the JSON's folder.
# solc_allow_paths: solc only allows imports inside the authorized folders (src/interfaces, src/base...).
# skip_validate: Gambit validates by compiling without via_ir and the contract needs via_ir; mutants that don't
# compile are detected by forge in the runner ("invalid" status).
python3 -I - "$REPO" "$WORK" <<'EOF'
import json, sys
repo, work = sys.argv[1], sys.argv[2]
files = ["src/TruekaRouter.sol", "src/base/PaymentRequests.sol", "src/base/SwapSettlement.sol",
         "src/base/EmergencyGuardian.sol", "src/libraries/UniswapV3Path.sol"]
cfg = [{"filename": f"{repo}/{f}", "sourceroot": repo, "solc": f"{work}/solc",
        "solc_remappings": [f"@openzeppelin/contracts/={repo}/lib/openzeppelin-contracts/contracts/"],
        "solc_allow_paths": [repo],
        "outdir": f"{work}/gambit_out", "skip_validate": True} for f in files]
json.dump(cfg, open(f"{work}/gambit.json", "w"), indent=1)
EOF

echo "› Gambit: generating mutants (commit $(git rev-parse --short HEAD))"
(cd "$WORK" && "$GAMBIT" mutate --json "$WORK/gambit.json")

echo "› Running the suite against each mutant ($JOBS workers). Results: $WORK/results.jsonl"
python3 -I scripts/mutation_runner.py "$REPO" "$WORK/gambit_out" "$WORK/workers" "$JOBS" "$WORK/results.jsonl"

python3 -I - "$WORK/results.jsonl" <<'EOF'
import json, sys, collections
rows = [json.loads(l) for l in open(sys.argv[1])]
c = collections.Counter(r["status"] for r in rows)
valid = len(rows) - c["invalid"]
detected = c["killed"] + c["timeout"]
print(f"\nMutants: {len(rows)} | valid: {valid} | detected: {detected} | survived: {c['survived']} | invalid (don't compile): {c['invalid']}")
if valid:
    print(f"Mutation score: {100 * detected / valid:.1f}%")
EOF
