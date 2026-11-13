#!/usr/bin/env bash
#
# autoisa_direct_ci_provider_contract.sh -- self-test of the CDFG provider
# contract checker (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md).
#
#   1. legal run  : cdfg_prov_ref + randomized legal engine model -> must PASS
#   2. mutations  : each +VIOL=n corrupts what the checker sees -> the run must
#                   die with "CONTRACT VIOLATION <expected rule>". A mutation that
#                   is not caught, or caught by the wrong rule, fails the script.
#
# Builds into $CDFG_PROV_OBJDIR (default tools/cdfg_provider_contract_obj, which
# is git-ignored). Exit status 0 only if everything behaves as described.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"

VL="${VERILATOR:-$REPO/tools/verilator-v5.008/bin/verilator}"
[ -x "$VL" ] || VL="$(command -v verilator || true)"
[ -n "$VL" ] || { echo "Error: verilator not found"; exit 1; }

OBJDIR="${CDFG_PROV_OBJDIR:-$REPO/tools/cdfg_provider_contract_obj}"
TBDIR="$REPO/verif/tb/cvxif_cdfg"

echo "=== AutoISA Direct-CI provider contract self-test ==="
echo "[provider_contract] building with $VL"
rm -rf "$OBJDIR"
if ! "$VL" --binary --timing -Mdir "$OBJDIR" --top-module cdfg_provider_contract_tb \
     "$TBDIR/cdfg_provider_checker.sv" "$TBDIR/cdfg_prov_ref.sv" \
     "$TBDIR/cdfg_provider_contract_tb.sv" \
     -Wno-UNUSED -Wno-WIDTH -Wno-DECLFILENAME -Wno-TIMESCALEMOD -Wno-fatal \
     > "$OBJDIR.build.log" 2>&1; then
  echo "FAILED: build (see $OBJDIR.build.log)"; tail -20 "$OBJDIR.build.log"; exit 1
fi
BIN="$OBJDIR/Vcdfg_provider_contract_tb"

rc=0

echo "--- legal run (+VIOL=0) ---"
if out="$("$BIN" +VIOL=0 2>&1)" && grep -q "provider_contract\] PASS" <<<"$out"; then
  grep "provider_contract\]" <<<"$out"
else
  echo "FAILED: legal run"; echo "$out" | tail -15; rc=1
fi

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

if [ $rc -eq 0 ]; then echo "=== provider contract self-test: PASS ==="; else echo "=== provider contract self-test: FAIL ==="; fi
exit $rc
