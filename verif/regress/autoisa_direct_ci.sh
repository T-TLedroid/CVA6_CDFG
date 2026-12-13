#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_direct_ci.sh -- run the Direct-CI directed + randomized + overlap tests
# through the full CVA6 core (Verilator, cv32a65x) and produce the event/latency
# and overlap CSV reports. Since Phase-2 step 7d it also runs the class-encoded
# CDFG tests (cvxif_cdfg_class: positive cases, with class_events.csv /
# class_latency.csv; cvxif_cdfg_class_illegal: rejected encodings), and since
# step 9d the cus_varmul tests (cvxif_cdfg_varmul: directed, with
# varmul_events.csv / varmul_latency.csv; autoisa_direct_ci_varmul: randomized),
# and since step R cvxif_cdfg_rs3_raw (instructions that read an rs3 still being
# written) and cvxif_add_rs3_rtype (cus_add_rs3_rtype writes its rd field, step
# R.4); no CSV for either. Since step 13b autoisa_direct_ci_table: every CDFG of
# the table with every legal parameter value against the C reference generated
# from the table (cvxif_cdfg_ref.h); no CSV.
#
# Built with +define+CDFG_EVENT_TRACE so cdfg_engine.sv prints the per-job event
# lines that cdfg_events_to_csv.py turns into <test>_events.csv /
# <test>_latency.csv (delay_, cdfg_, class_, varmul_) and overlap.csv.
# And, since Phase-2 step 12b, with CVXIF_ISSUE_CHECK: the simulation-only
# checker core/cvxif_example/cvxif_issue_checker.sv stops a test whose
# coprocessor accepts an instruction before the registers it reads are valid
# ("CVXIF ISSUE VIOLATION" in <test>.cv32a65x.log.iss; the test shows here as
# "(no marker)"). It prints nothing otherwise. Both defines go in one
# "+define+A+B": verif/sim/Makefile strips every "+define+" from isscomp_opts.
set -o pipefail

[ -n "${DV_SIMULATORS:-}" ] || DV_SIMULATORS=veri-testharness
[ -n "${UVM_VERBOSITY:-}" ] || UVM_VERBOSITY=UVM_NONE
export UVM_VERBOSITY

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"
[ -n "${RISCV:-}" ] || { echo "Error: no RISC-V toolchain (RISCV is not set): bash verif/regress/autoisa_setup.sh --check -- see AUTOISA_DIRECT_CI_SETUP.md"; exit 1; }
# Verilator 5.008 must be on PATH for setup-env / cva6.py
export PATH="${VERILATOR_INSTALL_DIR:-$REPO/tools/verilator-v5.008}/bin:$PATH"
source verif/sim/setup-env.sh >/dev/null 2>&1

DV_OPTS="--issrun_opts=+debug_disable=1+UVM_VERBOSITY=$UVM_VERBOSITY"
TESTS="cvxif_mac cvxif_delay cvxif_cdfg_demo autoisa_direct_ci_correctness autoisa_direct_ci_overlap cvxif_cdfg_class cvxif_cdfg_class_illegal cvxif_cdfg_varmul autoisa_direct_ci_varmul autoisa_direct_ci_table cvxif_cdfg_rs3_raw cvxif_add_rs3_rtype"
# A fixed output directory (git-ignored by verif/.gitignore "sim/out_*"). The
# script used to take the most recently modified out_*/veri-testharness_sim,
# which a manual "cva6.py -o out_<name>" run could make point elsewhere.
OUTDIR=out_autoisa_direct_ci
D="$OUTDIR/veri-testharness_sim"

echo "=== AutoISA Direct-CI: directed + randomized + overlap (target cv32a65x) ==="
cd verif/sim
rc=0
STAMP=$(mktemp)
trap 'rm -f "$STAMP"' EXIT
for T in $TESTS; do
  touch "$STAMP"
  python3 cva6.py --testlist=../tests/testlist_cvxif.yaml --test "$T" \
      --iss_yaml cva6.yaml --target cv32a65x --iss=$DV_SIMULATORS -o "$OUTDIR" \
      --isscomp_opts="+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK" $DV_OPTS >/dev/null 2>&1 || true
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
cd "$REPO"

echo "=== generating CSV reports -> results/autoisa_direct_ci/ ==="
# Each report fails the stage if it cannot be made: the converter checks the
# trace's cdfg_id / job_seq fields first and writes nothing when they are wrong,
# so without the rc the previous run's CSVs would stay and look current.
csv_events() {  # csv_events <test> <events.csv> <latency.csv>
  python3 verif/tests/custom/cv_xif/cdfg_events_to_csv.py events \
      "$REPO/verif/sim/$D/$1.cv32a65x.log.iss" "$2" "$3" || { echo "  FAILED: CSV report of $1"; rc=1; }
}
csv_events cvxif_delay       delay_events.csv  delay_latency.csv
csv_events cvxif_cdfg_demo   cdfg_events.csv   cdfg_latency.csv
csv_events cvxif_cdfg_class  class_events.csv  class_latency.csv
csv_events cvxif_cdfg_varmul varmul_events.csv varmul_latency.csv
O="verif/sim/$OUTDIR/directed_tests/autoisa_direct_ci_overlap.o"
if [ -f "$O" ]; then
  python3 verif/tests/custom/cv_xif/cdfg_events_to_csv.py overlap "$O" \
      "$REPO/verif/sim/$D/autoisa_direct_ci_overlap.cv32a65x.log" || { echo "  FAILED: overlap.csv"; rc=1; }
else
  echo "  FAILED: overlap.csv ($O missing)"; rc=1
fi

echo "=== done (rc=$rc) ==="
exit $rc
