#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_direct_ci_unit.sh -- run the cdfg_engine module-level unit testbench
# (commit/kill matrix, result backpressure, queue-full, randomized correctness;
# since Phase 2 step 11 for every CDFG in the table and for mixed CDFGs, with the
# reference generated from the table, cdfg_ref_pkg.sv).
#
# This is the only place the commit/kill and backpressure protocol behaviors
# can be exercised: the real CVA6 core drives commit_kill=0 and result_ready=1
# always, so they are validated by driving the engine directly here.
#
# Exit status: 0 = all TB cases passed, nonzero = build or case failure.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"

if [ ! -x "${VERILATOR_INSTALL_DIR:-tools/verilator-v5.008}/bin/verilator" ] && ! command -v verilator >/dev/null 2>&1; then
  echo "Error: verilator not found (expected ${VERILATOR_INSTALL_DIR:-tools/verilator-v5.008}/bin/verilator; bash verif/regress/autoisa_setup.sh verilator)" >&2
  exit 1
fi

echo "=== AutoISA Direct-CI unit testbench (cdfg_engine) ==="
bash verif/tb/cvxif_cdfg/run.sh
