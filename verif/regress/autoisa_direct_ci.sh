#!/usr/bin/env bash
#
# autoisa_direct_ci.sh -- run the Direct-CI directed + randomized + overlap tests
# through the full CVA6 core (Verilator, cv32a65x) and produce the event/latency
# and overlap CSV reports. Since Phase-2 step 7d it also runs the class-encoded
# CDFG tests (cvxif_cdfg_class: positive cases, with class_events.csv /
# class_latency.csv; cvxif_cdfg_class_illegal: rejected encodings).
#
# Built with +define+CDFG_EVENT_TRACE so cdfg_engine.sv prints the per-job event
# lines that cdfg_events_to_csv.py turns into events.csv / latency.csv.
set -o pipefail

[ -n "${RISCV:-}" ] || { echo "Error: RISCV variable undefined (activate the venv: source .venv/bin/activate -- see AUTOISA_DIRECT_CI_SETUP.md)"; exit 1; }
[ -n "${DV_SIMULATORS:-}" ] || DV_SIMULATORS=veri-testharness
[ -n "${UVM_VERBOSITY:-}" ] || UVM_VERBOSITY=UVM_NONE
export UVM_VERBOSITY

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# toolchain must be on PATH for setup-env / cva6.py
export PATH="$REPO/tools/verilator-v5.008/bin:$PATH"
source verif/sim/setup-env.sh >/dev/null 2>&1

DV_OPTS="--issrun_opts=+debug_disable=1+UVM_VERBOSITY=$UVM_VERBOSITY"
TESTS="cvxif_mac cvxif_delay cvxif_cdfg_demo autoisa_direct_ci_correctness autoisa_direct_ci_overlap cvxif_cdfg_class cvxif_cdfg_class_illegal"

echo "=== AutoISA Direct-CI: directed + randomized + overlap (target cv32a65x) ==="
cd verif/sim
rc=0
STAMP=$(mktemp)
trap 'rm -f "$STAMP"' EXIT
for T in $TESTS; do
  touch "$STAMP"
  python3 cva6.py --testlist=../tests/testlist_cvxif.yaml --test "$T" \
      --iss_yaml cva6.yaml --target cv32a65x --iss=$DV_SIMULATORS \
      --isscomp_opts="+define+CDFG_EVENT_TRACE" $DV_OPTS >/dev/null 2>&1 || true
  D=$(ls -td out_*/veri-testharness_sim 2>/dev/null | head -1)
  L="$D/$T.cv32a65x.log.iss"
  M=""
  # Only a log written by this run counts: a test that fails to build never
  # reaches the simulator, and the same day's earlier log would still be there.
  # The testbench prints "*** SUCCESS *** (tohost = 0) after N cycles" or
  # "*** FAILED *** (tohost = N) after N cycles".
  if [ -n "$(find "$L" -newer "$STAMP" 2>/dev/null)" ]; then
    M=$(grep -oE '\*\*\* (SUCCESS|FAILED) \*\*\*' "$L" | tail -1 | grep -oE 'SUCCESS|FAILED')
    M=${M:-"(no marker)"}
  else
    M="(no log from this run)"
  fi
  printf "  %-32s %s\n" "$T" "$M"
  [ "$M" = "SUCCESS" ] || rc=1
done
DD=$(ls -td out_*/veri-testharness_sim | head -1)
cd "$REPO"

echo "=== generating CSV reports -> results/autoisa_direct_ci/ ==="
python3 verif/tests/custom/cv_xif/cdfg_events_to_csv.py events \
    "$REPO/verif/sim/$DD/cvxif_delay.cv32a65x.log.iss" \
    delay_events.csv delay_latency.csv
python3 verif/tests/custom/cv_xif/cdfg_events_to_csv.py events \
    "$REPO/verif/sim/$DD/cvxif_cdfg_demo.cv32a65x.log.iss" \
    cdfg_events.csv cdfg_latency.csv
python3 verif/tests/custom/cv_xif/cdfg_events_to_csv.py events \
    "$REPO/verif/sim/$DD/cvxif_cdfg_class.cv32a65x.log.iss" \
    class_events.csv class_latency.csv
O=$(ls -t verif/sim/out_*/directed_tests/autoisa_direct_ci_overlap.o 2>/dev/null | head -1)
if [ -n "$O" ]; then
  python3 verif/tests/custom/cv_xif/cdfg_events_to_csv.py overlap "$O" \
      "$REPO/verif/sim/$DD/autoisa_direct_ci_overlap.cv32a65x.log"
fi

echo "=== done (rc=$rc) ==="
exit $rc
