#!/usr/bin/env bash
#
# run_autoisa_direct_ci_all.sh -- the one documented command for AutoISA
# Direct-CI Phase-1 verification (AUTOISA_DIRECT_CI_TUTORIAL.md §13 reproducibility).
#
# Runs, in order:
#   1. the cdfg_engine module unit testbench (commit/kill matrix, backpressure,
#      queue-full, randomized correctness -- engine driven directly);
#   2. the directed + randomized + overlap tests through the full CVA6 core,
#      built with event instrumentation;
#   3. produces events.csv / latency.csv / overlap.csv reports;
#   4. the Phase-2 CDFG provider contract self-test (legal run + mutations,
#      AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md).
#
# Exit status: 0 only if every unit case, every directed test and the provider
# contract self-test PASS.
set -o pipefail

[ -n "${RISCV:-}" ] || { echo "Error: RISCV variable undefined (activate the venv: source .venv/bin/activate -- see AUTOISA_DIRECT_CI_SETUP.md)"; exit 1; }

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"

echo "############################################################"
echo "# AutoISA Direct-CI Phase-1 verification"
echo "############################################################"

echo
echo "=== [1/3] module unit testbench ==="
if ! bash verif/regress/autoisa_direct_ci_unit.sh; then
  echo "FAILED: unit testbench"; exit 1
fi

echo
echo "=== [2/3] directed + randomized + overlap (full core) + CSV reports ==="
if ! bash verif/regress/autoisa_direct_ci.sh; then
  echo "FAILED: directed/regression"; exit 1
fi

echo
echo "=== [3/3] provider contract self-test ==="
if ! bash verif/regress/autoisa_direct_ci_provider_contract.sh; then
  echo "FAILED: provider contract self-test"; exit 1
fi

echo
echo "############################################################"
echo "# ALL PHASE-1 VERIFICATION PASSED"
echo "# reports:"
ls -1 "$REPO"/results/autoisa_direct_ci/*.csv 2>/dev/null | sed 's/^/#   /'
echo "############################################################"
