#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_direct_ci_timing.sh -- do the CDFG providers still fit in one cycle?
#
# Runs pd/cdfg_timing/cdfg_timing.py (Yosys + the open Nangate45 library, about
# 10 s): it synthesizes every provider in config/cdfg/cdfg_table.yaml, the engine
# with all of them, and the core's multiplier, in three synthesis variants. Every
# provider and the engine must have a worst register-to-register path of at most
# MAX_RATIO times the core multiplier's in the same variant. A result that cannot
# be measured fails too.
#
# Method, limits, why 0.9, and what to do when this fails: pd/cdfg_timing/README.md.
# Tools: YOSYS and LIBERTY (default tools/oss-cad-suite, tools/nangate45; install
# with "bash verif/regress/autoisa_setup.sh synth", AUTOISA_DIRECT_CI_SETUP.md §4.7).
# Needs the venv (PyYAML, to read the CDFG table), which the environment activates.
#
# Writes the tables to pd/cdfg_timing/out/ (git-ignored) and the full output to
# pd/cdfg_timing/out/check.log.
#
# Exit status 0 only if every provider and the engine fit.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"

PY="${PYTHON:-python3}"
MAX_RATIO=0.9
OUT="$REPO/pd/cdfg_timing/out"
LOG="$OUT/check.log"

echo "=== AutoISA Direct-CI CDFG timing check (worst register path <= $MAX_RATIO x core multiplier) ==="
mkdir -p "$OUT"
"$PY" pd/cdfg_timing/cdfg_timing.py --max-ratio "$MAX_RATIO" > "$LOG" 2>&1
rc=$?

if grep -q '^\[cdfg_timing\]' "$LOG"; then
  grep '^\[cdfg_timing\]' "$LOG"
else
  echo "FAILED: the timing flow did not run; last lines of $LOG:"
  tail -15 "$LOG"
  echo "(tools: bash verif/regress/autoisa_setup.sh --check; AUTOISA_DIRECT_CI_SETUP.md §4.7)"
  rc=1
fi
echo "tables: pd/cdfg_timing/out/summary.md, full output: pd/cdfg_timing/out/check.log"

if [ $rc -eq 0 ]; then echo "=== CDFG timing check: PASS ==="; else echo "=== CDFG timing check: FAIL ==="; fi
exit $rc
