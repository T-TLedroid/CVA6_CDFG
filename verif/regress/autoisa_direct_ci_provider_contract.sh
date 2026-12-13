#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_direct_ci_provider_contract.sh -- self-test of the CDFG provider
# contract checker (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md).
#
#   1. legal run  : cdfg_prov_ref + randomized legal engine model -> must PASS
#   2. mutations  : each +VIOL=n corrupts what the checker sees -> the run must
#                   die with "CONTRACT VIOLATION <expected rule>". A mutation that
#                   is not caught, or caught by the wrong rule, fails the script.
#   3. real providers : the providers with a standalone +DUT= run (delay, demo,
#                   varmul) and cdfg_dispatch, which presents every provider of
#                   the table to the engine as one provider, under the same
#                   random driver, checker and a scoreboard of its result and
#                   exact latency -> must PASS. Each provider module also carries
#                   a bound checker (cdfg_prov_binds.svh, generated), so the
#                   dispatcher's routing is checked too.
#   4. every table index : the dispatch run restricted to one CDFG (+IDX=n),
#                   once per entry of the CDFG table, as the build reports it
#                   (+NB_CDFG). The dispatch runs take each job's result and
#                   latency from cdfg_ref_pkg, generated from the table, so a
#                   new CDFG is covered here without a change (Phase-2 step 12a).
#
# The provider files compiled are the ones the CDFG table names, as
# util/gen_cdfg_cfg.py --providers lists them (needs PyYAML: use the venv).
# Builds into $CDFG_PROV_OBJDIR (default tools/cdfg_provider_contract_obj, which
# is git-ignored). Exit status 0 only if everything behaves as described.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"

VL="${VERILATOR:-${VERILATOR_INSTALL_DIR:-$REPO/tools/verilator-v5.008}/bin/verilator}"
[ -x "$VL" ] || VL="$(command -v verilator || true)"
[ -n "$VL" ] || { echo "Error: verilator not found"; exit 1; }

PY="${PYTHON:-python3}"

OBJDIR="${CDFG_PROV_OBJDIR:-$REPO/tools/cdfg_provider_contract_obj}"
TBDIR="$REPO/verif/tb/cvxif_cdfg"

# The provider files of the CDFG table, each once, in table order.
if ! PROVIDERS="$("$PY" "$REPO/util/gen_cdfg_cfg.py" --providers)" || [ -z "$PROVIDERS" ]; then
  echo "FAILED: cannot list the providers (python3 util/gen_cdfg_cfg.py --providers)"; exit 1
fi
PROV_RTL=()
while read -r _ _ _ path; do
  [[ " ${PROV_RTL[*]} " == *" $REPO/$path "* ]] || PROV_RTL+=("$REPO/$path")
done <<<"$PROVIDERS"

echo "=== AutoISA Direct-CI provider contract self-test ==="
echo "[provider_contract] building with $VL"
rm -rf "$OBJDIR"
# -fno-split: without it Verilator may split the testbench's negedge driver block
# into separately ordered pieces, and the order of its $urandom calls then
# changes with unrelated edits elsewhere in the testbench or the RTL, giving
# every run a different random stream (seen in Phase-2 steps 9b and 9c). With
# it, the draws keep the order of the committed statistics.
if ! "$VL" --binary --timing -fno-split -Mdir "$OBJDIR" --top-module cdfg_provider_contract_tb \
     "$REPO/core/cvxif_example/include/cvxif_instr_pkg.sv" \
     "$REPO/core/cvxif_example/include/cdfg_cfg_pkg.sv" \
     "$TBDIR/cdfg_ref_pkg.sv" \
     "$TBDIR/cdfg_provider_checker.sv" "$TBDIR/cdfg_prov_ref.sv" \
     "${PROV_RTL[@]}" \
     "$REPO/core/cvxif_example/cdfg_prov_bank.sv" \
     "$REPO/core/cvxif_example/cdfg_dispatch.sv" \
     "$TBDIR/cdfg_provider_contract_tb.sv" -I"$TBDIR" \
     -Wno-UNUSED -Wno-WIDTH -Wno-DECLFILENAME -Wno-TIMESCALEMOD -Wno-fatal \
     > "$OBJDIR.build.log" 2>&1; then
  echo "FAILED: build (see $OBJDIR.build.log)"; tail -20 "$OBJDIR.build.log"; exit 1
fi
BIN="$OBJDIR/Vcdfg_provider_contract_tb"

rc=0

# legal_run <dut> <cycles> [plusargs...]  (<dut> as for +DUT: ref, delay, demo,
# dispatch, varmul; e.g. +IDX=n for dispatch)
legal_run() {
  local dut="$1" ncyc="$2" out
  shift 2
  if out="$("$BIN" +VIOL=0 +DUT="$dut" +NCYC="$ncyc" "$@" 2>&1)" \
       && grep -q "provider_contract\] PASS (" <<<"$out"; then
    grep "provider_contract\]" <<<"$out"
  else
    echo "FAILED: legal run of +DUT=$dut $*"; echo "$out" | tail -15; rc=1
  fi
}

echo "--- legal run, reference provider ---"
legal_run ref 20000

# mutation -> expected rule
declare -A EXPECT=([1]=C6 [2]=C6 [3]=C4 [4]=C4 [5]=C5 [6]=C1 [7]=C3 [8]=C2)
for n in 1 2 3 4 5 6 7 8; do
  want="${EXPECT[$n]}"
  out="$("$BIN" +VIOL=$n 2>&1)"; st=$?
  if [ $st -ne 0 ] && grep -q "CONTRACT VIOLATION $want " <<<"$out"; then
    printf "  mutation %d  caught by %s  ok\n" "$n" "$want"
  else
    printf "  mutation %d  expected %s  FAILED (exit=%d)\n" "$n" "$want" "$st"
    echo "$out" | grep -E "VIOLATION|NOT DETECTED|SCOREBOARD" | head -3
    rc=1
  fi
done

echo "--- legal run, providers used by the engine ---"
legal_run delay 200000
legal_run demo 200000
legal_run dispatch 200000
legal_run varmul 200000

echo "--- legal run, the dispatcher for each table index ---"
nb="$("$BIN" +NB_CDFG 2>&1 | sed -n 's/.*\[provider_contract\] NbCdfg=\([0-9][0-9]*\).*/\1/p')"
if [ -z "$nb" ] || [ "$nb" -lt 1 ]; then
  echo "FAILED: cannot read the number of CDFG table entries (+NB_CDFG)"; rc=1
else
  for ((i = 0; i < nb; i++)); do legal_run dispatch 50000 +IDX="$i"; done
fi

if [ $rc -eq 0 ]; then echo "=== provider contract self-test: PASS ==="; else echo "=== provider contract self-test: FAIL ==="; fi
exit $rc
