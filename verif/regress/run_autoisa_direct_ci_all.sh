#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# run_autoisa_direct_ci_all.sh -- the one documented command for AutoISA
# Direct-CI verification: the Phase-1 checks (AUTOISA_DIRECT_CI_TUTORIAL.md §13
# reproducibility) and the Phase-2 stages (AUTOISA_DIRECT_CI_PHASE2_PLAN.md).
#
# Runs, in order:
#   1. the cdfg_engine module unit testbench (commit/kill matrix, backpressure,
#      queue-full, randomized correctness -- engine driven directly; since Phase 2
#      step 11 for every CDFG in the table, plus mixed back-to-back CDFGs);
#   2. the directed + randomized + overlap tests through the full CVA6 core,
#      built with event instrumentation (since Phase 2 step 13b also every CDFG
#      of the table against the C reference generated from it);
#   3. produces the {delay,cdfg,class,varmul}_{events,latency}.csv and overlap.csv
#      reports in results/autoisa_direct_ci/;
#   4. the Phase-2 CDFG provider contract self-test (legal run + mutations,
#      AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md);
#   5. the Phase-2 CDFG configuration checks (config/cdfg/cdfg_table.yaml and
#      its generated package against the Phase-1 decoder);
#   6. the Phase-2 engine equivalence check: the refactored engine in lockstep
#      with the frozen Phase-1 engine, plus mutations;
#   7. the CDFG timing check: every provider and the engine synthesized with
#      Yosys onto Nangate45 must have a worst register path of at most 0.9 of
#      the core multiplier's (pd/cdfg_timing/README.md; needs the tools of
#      AUTOISA_DIRECT_CI_SETUP.md §4.7).
#
# Exit status: 0 only if every unit case, every directed test, the provider
# contract self-test, the configuration checks, the equivalence check and the
# timing check PASS.
set -o pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"
[ -n "${RISCV:-}" ] || { echo "Error: no RISC-V toolchain (RISCV is not set): bash verif/regress/autoisa_setup.sh --check -- see AUTOISA_DIRECT_CI_SETUP.md"; exit 1; }

echo "############################################################"
echo "# AutoISA Direct-CI verification (Phase 1 + Phase 2)"
echo "############################################################"

echo
echo "=== [1/6] module unit testbench ==="
if ! bash verif/regress/autoisa_direct_ci_unit.sh; then
  echo "FAILED: unit testbench"; exit 1
fi

echo
echo "=== [2/6] directed + randomized + overlap (full core) + CSV reports ==="
if ! bash verif/regress/autoisa_direct_ci.sh; then
  echo "FAILED: directed/regression"; exit 1
fi

echo
echo "=== [3/6] provider contract self-test ==="
if ! bash verif/regress/autoisa_direct_ci_provider_contract.sh; then
  echo "FAILED: provider contract self-test"; exit 1
fi

echo
echo "=== [4/6] CDFG configuration checks ==="
if ! bash verif/regress/autoisa_direct_ci_cfg.sh; then
  echo "FAILED: CDFG configuration checks"; exit 1
fi

echo
echo "=== [5/6] engine equivalence vs frozen Phase-1 engine ==="
if ! bash verif/regress/autoisa_direct_ci_equiv.sh --mutations; then
  echo "FAILED: engine equivalence"; exit 1
fi

echo
echo "=== [6/6] CDFG timing: providers and engine vs the core multiplier ==="
if ! bash verif/regress/autoisa_direct_ci_timing.sh; then
  echo "FAILED: CDFG timing check"; exit 1
fi

echo
echo "############################################################"
echo "# ALL AUTOISA DIRECT-CI VERIFICATION PASSED"
echo "# reports:"
ls -1 "$REPO"/results/autoisa_direct_ci/*.csv 2>/dev/null | sed 's/^/#   /'
echo "############################################################"
