#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_direct_ci_cfg.sh -- checks of the CDFG configuration table
# (config/cdfg/cdfg_table.yaml) and its generator (util/gen_cdfg_cfg.py).
#
#   1. the committed core/cvxif_example/include/cdfg_cfg_pkg.sv,
#      core/cvxif_example/cdfg_prov_bank.sv, the testbench reference package
#      verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv and the test macros
#      verif/tests/custom/cv_xif/cvxif_cdfg_macros.h are exactly what the
#      generator produces from the YAML table;
#   2. generator tests: derived encodings, one negative case per validation
#      rule, the reference package against the generator's evaluator (Verilator),
#      assembler round trip of the .insn templates, of the Phase-1 macros and
#      of the generated class-encoded macros, parameters packed above bit 0 (a
#      synthetic table), latency expressions against the measured Phase-1 CSVs;
#   3. SystemVerilog consistency check (cdfg_cfg_check_tb.sv): the generated
#      table against the real instr_decoder, bound once to the live
#      cvxif_instr_pkg table and once to the frozen Phase-1 table
#      (verif/tb/cvxif_cdfg/cdfg_phase1_decode_ref_pkg.sv).
#
# With --mutations (about 2 minutes, not part of the default regression) it also
# proves the consistency check has teeth: seven deliberately wrong packages must
# each be rejected by the intended rule.
#
# Exit status 0 only if everything behaves as described.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"

MUTATIONS=0
[ "${1:-}" = "--mutations" ] && MUTATIONS=1

VL="${VERILATOR:-${VERILATOR_INSTALL_DIR:-$REPO/tools/verilator-v5.008}/bin/verilator}"
[ -x "$VL" ] || VL="$(command -v verilator || true)"
[ -n "$VL" ] || { echo "Error: verilator not found"; exit 1; }
PY="${PYTHON:-python3}"

OBJDIR="${CDFG_CFG_OBJDIR:-$REPO/tools/cdfg_cfg_check_obj}"
TBDIR="$REPO/verif/tb/cvxif_cdfg"
PKG="$REPO/core/cvxif_example/include/cdfg_cfg_pkg.sv"

# build_and_run <cdfg_cfg_pkg.sv> <objdir> ; output of the run in $RUN_OUT
build_and_run() {
  rm -rf "$2"
  if ! "$VL" --binary --timing -j 4 -Mdir "$2" --top-module cdfg_cfg_check_tb \
       "$REPO/core/cvxif_example/include/cvxif_instr_pkg.sv" \
       "$TBDIR/cdfg_phase1_decode_ref_pkg.sv" "$1" \
       "$REPO/core/cvxif_example/instr_decoder.sv" "$TBDIR/cdfg_cfg_check_tb.sv" \
       -Wno-UNUSED -Wno-WIDTH -Wno-DECLFILENAME -Wno-TIMESCALEMOD -Wno-fatal -CFLAGS -O0 \
       > "$2.build.log" 2>&1; then
    RUN_OUT="BUILD FAILED (see $2.build.log)"$'\n'"$(tail -15 "$2.build.log")"
    return 2
  fi
  RUN_OUT="$("$2/Vcdfg_cfg_check_tb" 2>&1)"
}

echo "=== AutoISA Direct-CI CDFG configuration checks ==="
rc=0

echo "--- generated files are up to date ---"
"$PY" util/gen_cdfg_cfg.py --check || rc=1

echo "--- generator tests ---"
"$PY" util/test_gen_cdfg_cfg.py --require-toolchain || rc=1

echo "--- consistency with instr_decoder: live table and frozen Phase-1 table ---"
if build_and_run "$PKG" "$OBJDIR" && grep -q "cdfg_cfg_check\] PASS" <<<"$RUN_OUT"; then
  grep "cdfg_cfg_check\]" <<<"$RUN_OUT"
else
  echo "FAILED: consistency check"; echo "$RUN_OUT" | tail -15; rc=1
fi

if [ $MUTATIONS -eq 1 ]; then
  echo "--- mutations (each must be rejected by the named rule) ---"
  MUTDIR="$OBJDIR.mut"
  rm -rf "$MUTDIR"; mkdir -p "$MUTDIR"
  n=0
  while read -r name want; do
    n=$((n + 1))
    if ! "$PY" util/test_gen_cdfg_cfg.py --emit-mutation "$name" "$MUTDIR/cdfg_cfg_pkg.sv"; then
      printf "  mutation %-13s could not be generated  FAILED\n" "$name"; rc=1; continue
    fi
    build_and_run "$MUTDIR/cdfg_cfg_pkg.sv" "$MUTDIR/obj"; st=$?
    if [ $st -ne 0 ] && grep -q "CFG CHECK FAIL $want " <<<"$RUN_OUT"; then
      printf "  mutation %-13s caught by %s  ok\n" "$name" "$want"
    else
      printf "  mutation %-13s expected %s  FAILED (exit=%d)\n" "$name" "$want" "$st"
      echo "$RUN_OUT" | grep -E "CFG CHECK FAIL|PASS|BUILD FAILED|%Error" | head -4
      rc=1
    fi
  done < <("$PY" util/test_gen_cdfg_cfg.py --list-mutations)
  [ $n -ge 7 ] || { echo "FAILED: only $n mutations listed"; rc=1; }
fi

if [ $rc -eq 0 ]; then echo "=== CDFG configuration checks: PASS ==="; else echo "=== CDFG configuration checks: FAIL ==="; fi
exit $rc
