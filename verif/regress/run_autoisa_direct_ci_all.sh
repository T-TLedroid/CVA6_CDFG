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
#      AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md);
#   5. the Phase-2 CDFG configuration checks (config/cdfg/cdfg_table.yaml and
#      its generated package against the Phase-1 decoder);
#   6. the Phase-2 engine equivalence check: the refactored engine in lockstep
#      with the frozen Phase-1 engine, plus mutations.
#
# Exit status: 0 only if every unit case, every directed test, the provider
# contract self-test, the configuration checks and the equivalence check PASS.
set -o pipefail

[ -n "${RISCV:-}" ] || { echo "Error: RISCV variable undefined (activate the venv: source .venv/bin/activate -- see AUTOISA_DIRECT_CI_SETUP.md)"; exit 1; }

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"

echo "############################################################"
echo "# AutoISA Direct-CI Phase-1 verification"
echo "############################################################"

echo
echo "=== [1/5] module unit testbench ==="
if ! bash verif/regress/autoisa_direct_ci_unit.sh; then
  echo "FAILED: unit testbench"; exit 1
fi

echo
echo "=== [2/5] directed + randomized + overlap (full core) + CSV reports ==="
if ! bash verif/regress/autoisa_direct_ci.sh; then
  echo "FAILED: directed/regression"; exit 1
fi

echo
echo "=== [3/5] provider contract self-test ==="
if ! bash verif/regress/autoisa_direct_ci_provider_contract.sh; then
  echo "FAILED: provider contract self-test"; exit 1
fi

echo
echo "=== [4/5] CDFG configuration checks ==="
if ! bash verif/regress/autoisa_direct_ci_cfg.sh; then
  echo "FAILED: CDFG configuration checks"; exit 1
fi

echo
echo "=== [5/5] engine equivalence vs frozen Phase-1 engine ==="
if ! bash verif/regress/autoisa_direct_ci_equiv.sh --mutations; then
  echo "FAILED: engine equivalence"; exit 1
fi

echo
echo "############################################################"
echo "# ALL PHASE-1 VERIFICATION PASSED"
echo "# reports:"
ls -1 "$REPO"/results/autoisa_direct_ci/*.csv 2>/dev/null | sed 's/^/#   /'
echo "############################################################"
