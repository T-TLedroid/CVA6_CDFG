#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_direct_ci_phase1_diff.sh -- Phase-2 step 8 regression gate
# (AUTOISA_DIRECT_CI_PHASE2_PLAN.md §4.2).
#
# Runs the same CV-X-IF tests on the Phase-1 RTL (default ref 2d1b07e68) and on
# the RTL in the working tree, on cv32a60x, cv32a65x and a 64-bit derived target,
# and compares per test: verdict, cycle count, the raw RVFI commit trace and the
# [cdfg] engine event lines. Phase 2 changed only core/cvxif_example/ and
# core/Flist.cva6{,_gate}; swapping those three paths back reproduces the
# Phase-1 hardware exactly (checked before anything runs).
#
# Since Phase-2 step R the reference also gets that step's two fixes (plan
# §4.4), so the tests that exercise them compare equal instead of differing only
# by the fault:
#   R.1  rs3 guards: its "NrRgprPorts == 3" tests become ">= 3", 1 place in
#        instr_decoder.sv and 7 in copro_alu.sv. Without it, the tests that use
#        rs3 on cv32a65x (6 register ports) differ because Phase 1 dropped rs3.
#   R.4  ADD_RS3_R destination: "rd_n = 5'b01010;" becomes "rd_n = rd_i;", 1
#        place in copro_alu.sv. Without it, cvxif_full and cvxif_add_rs3_rtype
#        differ because Phase 1 wrote that instruction's result to x10.
# Any other count stops the run. --ref-patch none compares against the plain
# reference.
#
# Since Phase-2 step 10 the working tree's event lines end with "cdfg_id=<n>
# job_seq=<n>". The comparison drops that suffix (decision 17); on the Phase-2
# side cdfg_events_to_csv.py check tests the two fields, and a failure turns the
# test's verdict into TRACE-CHECK.
#
# Since Phase-2 step 12b both sides are built with CVXIF_ISSUE_CHECK as well. On
# the Phase-2 side it binds cvxif_issue_checker.sv to the coprocessor, which
# stops a test ("CVXIF ISSUE VIOLATION" in its .log.iss) if an instruction is
# accepted before the registers it reads are valid; it prints nothing
# otherwise. The Phase-1 side has no such file, so the define changes nothing
# there.
#
#   bash verif/regress/autoisa_direct_ci_phase1_diff.sh
#        [--targets "cv32a65x ..."] [--tests "cvxif_delay ..."] [--ref <commit>]
#        [--ref-patch step-r|none]
#
# Targets: any cva6.py target, plus cv64a6_imafdc_sv39_copro: CVA6's 64-bit default
# with one field changed, CoproType = COPRO_EXAMPLE. The default itself has
# CoproType = COPRO_NONE, so ariane.sv builds no coprocessor (and no CDFG engine)
# there. The derived package is written to core/include/hwconfig_config_pkg.sv
# (git-ignored) with util/user_config.py and selected through TARGET_CFG, so the
# Makefiles still see target=cv64a6_imafdc_sv39 (XLEN 64, its ISA and linker).
# A target whose package has no example coprocessor is reported "not applicable".
#
# Cost: one full Verilator build per (target, RTL version), six for the default
# targets. Not part of run_autoisa_direct_ci_all.sh. Do not run it at the same
# time as that command: both use work-ver/ and verif/sim/trace_rvfi_hart_00.dasm.
#
# The swapped paths are restored on every exit, Ctrl-C included, from a tar taken
# before the swap and checked against a sha256 manifest.
#
# Exit status: 0 every target gated and every check passed; 1 a difference or a
# failed check; 2 the RTL could not be restored; 3 the only problem is a target
# that is inconclusive, not gated or not applicable.

REF=2d1b07e68
REF_PATCH=step-r
TARGETS="cv64a6_imafdc_sv39_copro cv32a60x cv32a65x"
TESTS_OVERRIDE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --targets) TARGETS="$2"; shift 2 ;;
    --tests)   TESTS_OVERRIDE="$2"; shift 2 ;;
    --ref)     REF="$2"; shift 2 ;;
    --ref-patch) REF_PATCH="$2"; shift 2 ;;
    *) echo "usage: $0 [--targets \"t1 t2\"] [--tests \"test1 test2\"] [--ref <commit>] [--ref-patch step-r|none]"; exit 1 ;;
  esac
done
case "$REF_PATCH" in
  step-r) REF_DESC="$REF + step-R fixes (rs3 guards, ADD_RS3_R rd)" ;;
  none)   REF_DESC="$REF" ;;
  *)      echo "Error: --ref-patch must be step-r or none"; exit 1 ;;
esac

[ -n "${UVM_VERBOSITY:-}" ] || UVM_VERBOSITY=UVM_NONE
export UVM_VERBOSITY

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"
[ -n "${RISCV:-}" ] || { echo "Error: no RISC-V toolchain (RISCV is not set): bash verif/regress/autoisa_setup.sh --check -- see AUTOISA_DIRECT_CI_SETUP.md"; exit 1; }
export PATH="${VERILATOR_INSTALL_DIR:-$REPO/tools/verilator-v5.008}/bin:$PATH"
source verif/sim/setup-env.sh >/dev/null 2>&1
DV_OPTS="--issrun_opts=+debug_disable=1+UVM_VERBOSITY=$UVM_VERBOSITY"

P="[phase1_diff]"
SWAP_PATHS=(core/cvxif_example core/Flist.cva6 core/Flist.cva6_gate)
OUT_REL=out_phase1_diff                      # relative to verif/sim (git-ignored: sim/out_*)
OUT="$REPO/verif/sim/$OUT_REL"
MODEL="$REPO/work-ver/Variane_testharness"
TRACE="$REPO/verif/sim/trace_rvfi_hart_00.dasm"
FINGERPRINT="CDFG DECODE CLAIMED TWICE"      # 7c's run-time check: Phase-2 RTL only
ENGINE_MARK="[cdfg] ACCEPT"                  # the engine's CDFG_EVENT_TRACE line, both versions
CONV="$REPO/verif/tests/custom/cv_xif/cdfg_events_to_csv.py"   # event-line reader and checker
HWCFG="$REPO/core/include/hwconfig_config_pkg.sv"

# target_spec <token>: CTARGET = cva6.py --target, CFG = config package (TARGET_CFG)
target_spec() {
  case "$1" in
    cv64a6_imafdc_sv39_copro) CTARGET=cv64a6_imafdc_sv39; CFG=hwconfig ;;
    *)                        CTARGET=$1; CFG=$1 ;;
  esac
}
# derive_cfg <token>: write the derived package, if the token has one
derive_cfg() {
  [ "$1" = cv64a6_imafdc_sv39_copro ] || return 0
  local base="$REPO/core/include/cv64a6_imafdc_sv39_config_pkg.sv"
  python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import user_config as u
u.derive_config(sys.argv[2], sys.argv[3], [("*CoproType", "config_pkg::COPRO_EXAMPLE")])' \
    "$REPO/util" "$base" "$HWCFG" || { echo "$P Error: could not derive $HWCFG"; exit 1; }
  # exactly one line may differ from the base package
  [ "$(diff "$base" "$HWCFG" | grep -c '^[<>]')" = 2 ] ||
    { echo "$P Error: $HWCFG differs from its base in more than the CoproType line"; exit 1; }
}

# Test sets (plan §4.2): every enabled test of testlist_cvxif.yaml that builds
# for the target. On 64-bit targets the four bench tests are left out: they
# address their result table absolutely (lui %hi), which does not link there
# ("relocation truncated to fit: R_RISCV_HI20"). crt.S also enables the FPU on
# 64-bit targets, so R4 opcodes (MADD/MSUB/NMADD/NMSUB) run there instead of being
# offloaded: only the CUSTOM-3 tests are compared, and cvxif_full (R4 and
# compressed custom instructions) is 32-bit only. Disabled in the testlist
# (iterations: 0) and so not run: cvxif_s_mode / cvxif_u_mode (their instructions
# were removed in upstream CVXIF 1.0.0). cvxif_cdfg_rs3_raw and cvxif_add_rs3_rtype
# (step R) are pairs: the reference with the step-R fixes must pass them too.
# cvxif_add_rs3_rtype is CUSTOM-3 only and needs no data addressing, so it is a
# 64-bit pair as well.
PAIRS32="cvxif_add_nop cvxif_full cvxif_mac cvxif_delay cvxif_cdfg_demo
         autoisa_direct_ci_correctness autoisa_direct_ci_overlap cvxif_cycle_count
         cvxif_cpi_diff cvxif_add_curve cvxif_frontend_probe cvxif_cdfg_rs3_raw
         cvxif_add_rs3_rtype"
P2ONLY32="cvxif_cdfg_class cvxif_cdfg_class_illegal cvxif_cdfg_varmul autoisa_direct_ci_varmul
          autoisa_direct_ci_table"
CANARY32="cvxif_cdfg_class"                   # must fail on Phase 1: it cannot decode the class
PAIRS64="cvxif_add_nop cvxif_delay autoisa_direct_ci_correctness autoisa_direct_ci_overlap
         cvxif_add_rs3_rtype"

pairs_for()  { if [ -n "$TESTS_OVERRIDE" ]; then echo $TESTS_OVERRIDE; elif [[ $1 == cv32* ]]; then echo $PAIRS32; else echo $PAIRS64; fi; }
p2only_for() { if [ -z "$TESTS_OVERRIDE" ] && [[ $1 == cv32* ]]; then echo $P2ONLY32; fi; }
canary_for() { if [ -z "$TESTS_OVERRIDE" ] && [[ $1 == cv32* ]]; then echo $CANARY32; fi; }

# ---------------------------------------------------------------- preconditions
git rev-parse --verify -q "$REF^{commit}" >/dev/null || { echo "$P Error: unknown ref $REF"; exit 1; }
if pgrep -f "^[^ ]*work-ver/Variane_testharness" >/dev/null || pgrep -x verilator_bin >/dev/null; then
  echo "$P Error: a simulation or Verilator build is already running (work-ver/ is shared)"; exit 1
fi
OUTSIDE=$(git diff --name-only "$REF" -- core corev_apu common vendor Makefile \
            verilator_config.vlt verif/sim verif/core-v-verif |
          grep -vE '^(core/cvxif_example/|core/Flist\.cva6$|core/Flist\.cva6_gate$)')
# A file whose only differences from $REF are licence change notices ("// Modified <year> by
# <holder>: ...", clause 4(b) of the Solderpad licence), empty comment lines or blank lines
# has the same RTL, so it does not count. Any other change, other comments included, does.
notice_only() {
  local d
  d=$(git diff -U0 "$REF" -- "$1" | grep -E '^[-+]' | grep -vE '^(\+\+\+ (b/|/dev/null)|--- (a/|/dev/null))' || true)
  [ -n "$d" ] || return 1
  ! grep -qvE '^[-+]((//|#) Modified [0-9]{4} by [^:]+: .*|(//|#)|[[:space:]]*)$' <<<"$d"
}
OUTSIDE=$(for f in $OUTSIDE; do notice_only "$f" || echo "$f"; done)
if [ -n "$OUTSIDE" ]; then
  echo "$P Error: hardware or simulation inputs outside the swapped paths differ from $REF,"
  echo "$P so swapping core/cvxif_example and the file lists would not reproduce its RTL:"
  echo "$OUTSIDE" | sed 's/^/    /'
  exit 1
fi
UNTRACKED=$(git ls-files --others -- core/cvxif_example)
if [ -n "$UNTRACKED" ]; then
  echo "$P Error: untracked files in core/cvxif_example (the swap would leave them in the ref's tree):"
  echo "$UNTRACKED" | sed 's/^/    /'
  exit 1
fi
if [ -n "$(git status --porcelain -- "${SWAP_PATHS[@]}")" ]; then
  echo "$P Warning: the swapped paths differ from HEAD; comparing the working tree, not HEAD"
fi

case "$OUT" in */verif/sim/out_phase1_diff) rm -rf -- "$OUT" ;; *) echo "$P bad OUT=$OUT"; exit 1 ;; esac
mkdir -p "$OUT"

# ------------------------------------------------------- swap, always restored
manifest() { find "${SWAP_PATHS[@]}" -type f -print0 | sort -z | xargs -0 sha256sum; }
manifest > "$OUT/manifest.before"
tar -cf "$OUT/rtl_backup.tar" "${SWAP_PATHS[@]}"
NFILES=$(wc -l < "$OUT/manifest.before")

SWAPPED=0
CHILD=""
# core/include/hwconfig_config_pkg.sv is only written for the derived target; put
# back whatever was there before (coremark.sh and others generate it too)
HWCFG_STATE=absent
[ -f "$HWCFG" ] && { cp -p "$HWCFG" "$OUT/hwconfig_config_pkg.sv.orig"; HWCFG_STATE=saved; }
restore_cfg() {
  case "$HWCFG_STATE" in
    saved)  cp -p "$OUT/hwconfig_config_pkg.sv.orig" "$HWCFG" ;;
    absent) rm -f "$HWCFG" ;;
  esac
  HWCFG_STATE=done
}
restore() {
  [ "$SWAPPED" = 1 ] || return 0
  SWAPPED=0
  tar -xmf "$OUT/rtl_backup.tar"
  manifest > "$OUT/manifest.after"
  if cmp -s "$OUT/manifest.before" "$OUT/manifest.after"; then
    echo "$P restored $NFILES files, checksums match"
  else
    echo "$P RESTORE FAILED: the swapped paths do not match the backup; see"
    echo "$P   $OUT/manifest.before / manifest.after and $OUT/rtl_backup.tar"
    exit 2
  fi
}
# patch_ref: step R's fixes in the reference (see the header). R.1, the rs3
# guards: the reference has 8 places, the working tree 9 (Phase 1 decoded CDFGs in
# instr_decoder.sv, one guard for both paths, and its engine already tested >= 3).
# R.4, the ADD_RS3_R destination: 1 place. Each entry is file|count|old|new; old
# and new are literal strings.
REF_PATCH_SPEC=(
  "core/cvxif_example/instr_decoder.sv|1|NrRgprPorts == 3|NrRgprPorts >= 3"
  "core/cvxif_example/copro_alu.sv|7|NrRgprPorts == 3|NrRgprPorts >= 3"
  "core/cvxif_example/copro_alu.sv|1|rd_n = 5'b01010;|rd_n = rd_i;"
)
patch_ref() {
  [ "$REF_PATCH" = step-r ] || return 0
  local spec
  for spec in "${REF_PATCH_SPEC[@]}"; do
    python3 - "$spec" <<'PYEOF' || { echo "$P Error: reference patch failed: $spec"; return 1; }
import sys
f, n, old, new = sys.argv[1].split("|")
s = open(f).read()
c = s.count(old)
if c != int(n):
    sys.exit(f"{f} has {c} '{old}', expected {n}")
open(f, "w").write(s.replace(old, new))
PYEOF
  done
  echo "$P reference patched: step-R fixes (8 rs3 guards, 1 ADD_RS3_R destination)"
}
swap_to_ref() {
  git restore --source="$REF" --worktree -- "${SWAP_PATHS[@]}" || { echo "$P Error: git restore failed"; restore; exit 1; }
  SWAPPED=1
  patch_ref || { restore; exit 1; }
  echo "$P RTL swapped to $REF ($(find core/cvxif_example -name '*.sv' | wc -l) .sv files in core/cvxif_example)"
}
# cva6.py starts make / Verilator / the simulator in sessions of their own
# (lib.py: start_new_session=True), and dies from SIGTERM without stopping them, so
# killing our child's process group is not enough. Every process of a test carries
# RUN_TAG in its environment (lib.py passes os.environ on); kill_tagged finds and
# kills them all, orphans included.
RUN_TAG="phase1_diff_$$_$(date +%s%N)"
kill_tagged() {
  local p pids=""
  for p in /proc/[0-9]*; do
    tr '\0' '\n' 2>/dev/null < "$p/environ" | grep -qx "AUTOISA_PHASE1_DIFF_TAG=$RUN_TAG" && pids="$pids ${p#/proc/}"
  done
  [ -n "$pids" ] || return 0
  kill -TERM $pids 2>/dev/null; sleep 1; kill -KILL $pids 2>/dev/null
  return 0
}
kill_child() {
  [ -n "$CHILD" ] && kill -TERM -- "-$CHILD" 2>/dev/null   # timeout's own process group
  kill_tagged
  [ -n "$CHILD" ] && wait "$CHILD" 2>/dev/null
  CHILD=""
}
on_signal() { echo; echo "$P interrupted"; kill_child; restore; restore_cfg; exit 130; }
on_exit()   { kill_child; restore; restore_cfg; }
trap on_signal INT TERM HUP
trap on_exit EXIT

# ------------------------------------------------------------------- one test
declare -A VER CYC          # key: target|version|test  (version: phase1, phase2, rerun)
declare -A MODEL_STATE      # key: target|version  -> ok / BUILD-FAIL / MODEL-NOT-SWAPPED

# run_test <target> <version> <test> [artifact-suffix]
run_test() {
  local T=$1 V=$2 t=$3 sfx=${4:-} D="$OUT/$1.$2" S="$OUT/$1.$2/veri-testharness_sim"
  local key="$T|$V|$t$sfx" CTARGET CFG
  target_spec "$T"
  mkdir -p "$D"
  rm -f "$S/$t.$CTARGET.log" "$S/$t.$CTARGET.log.iss" "$TRACE"
  ( cd "$REPO/verif/sim" && exec env AUTOISA_PHASE1_DIFF_TAG="$RUN_TAG" TARGET_CFG="$CFG" \
      timeout 1800 python3 cva6.py \
      --testlist=../tests/testlist_cvxif.yaml --test "$t" --iss_yaml cva6.yaml \
      --target "$CTARGET" --iss=veri-testharness --isscomp_opts="+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK" \
      -o "$OUT_REL/$T.$V" $DV_OPTS ) > "$D/$t$sfx.cva6.log" 2>&1 &
  CHILD=$!
  wait "$CHILD"; local rc=$?
  CHILD=""
  kill_tagged          # nothing of this test may outlive it (a timeout leaves orphans)
  local L="$S/$t.$CTARGET.log.iss" M=""
  # the testbench prints "*** SUCCESS *** (tohost = 0) after N cycles" / "*** FAILED *** (tohost = N) ..."
  [ -f "$L" ] && M=$(grep -oE '\*\*\* (SUCCESS|FAILED) \*\*\*' "$L" | tail -1 | grep -oE 'SUCCESS|FAILED')
  CYC[$key]=$( [ -f "$L" ] && grep -oE 'after [0-9]+ cycles' "$L" | tail -1 | grep -oE '[0-9]+')
  if [ -s "$TRACE" ]; then
    cp "$TRACE" "$D/$t$sfx.trace"
    # The [cdfg] lines, without the cdfg_id / job_seq suffix that only Phase 2 prints
    # (step 10, decision 17). The testbench's final line can split an event line
    # wherever stdout was last flushed, which differs between the two versions once
    # their lines differ in length: the converter's reader rejoins such a line.
    : > "$D/$t$sfx.events"
    [ -f "$L" ] && { python3 "$CONV" lines --strip "$L" > "$D/$t$sfx.events" 2> "$D/$t$sfx.events.err" ||
                     echo "EVENT LINES COULD NOT BE READ" >> "$D/$t$sfx.events"; }
    if [ "$rc" = 124 ]; then VER[$key]=TIMEOUT; else VER[$key]=${M:-NO-MARKER}; fi
    # Phase 2: the two fields themselves (cdfg_events_to_csv.py check).
    if [ "$V" != phase1 ] && [ "${VER[$key]}" = SUCCESS ] &&
       ! python3 "$CONV" check "$L" > "$D/$t$sfx.check" 2>&1; then
      VER[$key]=TRACE-CHECK
    fi
  elif [ "$rc" = 124 ]; then
    VER[$key]=TIMEOUT
  elif [ ! -f "$L" ]; then
    VER[$key]=COMPILE-FAIL      # the test program did not build; the simulator was never invoked
  elif grep -qE '%Error|error:|Error [0-9]+' "$L" && [ -z "$M" ]; then
    VER[$key]=BUILD-FAIL
  else
    VER[$key]=NO-RUN
  fi
  printf "  %-8s %-32s %-11s %s\n" "$V" "$t$sfx" "${VER[$key]}" "${CYC[$key]:+${CYC[$key]} cycles}"
}

# check_model <target> <version>: after the first test of a model
check_model() {
  local T=$1 V=$2 t=$3 n=0 e=0
  case "${VER[$T|$V|$t]}" in BUILD-FAIL|NO-RUN) MODEL_STATE[$T|$V]=BUILD-FAIL; echo "$P $T $V: model did not build or run"; return 1 ;; esac
  [ -f "$MODEL" ] && e=$(LC_ALL=C grep -a -c -F "$ENGINE_MARK" "$MODEL")
  if [ "$e" = 0 ]; then
    MODEL_STATE[$T|$V]=NO-ENGINE
    echo "$P $T $V: NO-ENGINE ('$ENGINE_MARK' not in the model: no CDFG engine was built)"
    return 1
  fi
  n=$(LC_ALL=C grep -a -c "$FINGERPRINT" "$MODEL")
  if { [ "$V" = phase2 ] && [ "$n" -gt 0 ]; } || { [ "$V" = phase1 ] && [ "$n" = 0 ]; }; then
    MODEL_STATE[$T|$V]=ok
    echo "$P $T $V: model ok (engine present; '$FINGERPRINT' $([ "$n" -gt 0 ] && echo present || echo absent))"
  else
    MODEL_STATE[$T|$V]=MODEL-NOT-SWAPPED
    echo "$P $T $V: MODEL-NOT-SWAPPED (fingerprint count $n)"
    return 1
  fi
}

# run_set <target> <version> <tests...>: the model is checked after the first
# test that reached the simulation stage; stops at a bad model
run_set() {
  local T=$1 V=$2 checked=0 t; shift 2
  for t in "$@"; do
    run_test "$T" "$V" "$t"
    if [ $checked = 0 ] && [ "${VER[$T|$V|$t]}" != COMPILE-FAIL ]; then
      checked=1; check_model "$T" "$V" "$t" || return 1
    fi
  done
  [ $checked = 1 ] || { MODEL_STATE[$T|$V]=BUILD-FAIL; echo "$P $T $V: no test reached the simulator"; }
}

same_run() {  # same_run <target> <test> <versionA> <versionB> <sfxB>
  local T=$1 t=$2 A=$3 B=$4 sb=${5:-} DA="$OUT/$1.$3" DB="$OUT/$1.$4"
  [ "${VER[$T|$A|$t]}" = "${VER[$T|$B|$t$sb]}" ] && [ "${CYC[$T|$A|$t]}" = "${CYC[$T|$B|$t$sb]}" ] &&
  [ -f "$DA/$t.trace" ] && [ -f "$DB/$t$sb.trace" ] && cmp -s "$DA/$t.trace" "$DB/$t$sb.trace" &&
  cmp -s "$DA/$t.events" "$DB/$t$sb.events"
}

# ---------------------------------------------------------------------- main
echo "=== AutoISA Direct-CI: Phase-1 ($REF_DESC) vs working-tree RTL ==="
echo "    targets: $TARGETS"
RC=0; SOFT=0
SUMMARY="$OUT/summary.txt"
: > "$SUMMARY"
for T in $TARGETS; do
  target_spec "$T"
  echo "--- $T$([ "$CFG" != "$CTARGET" ] && echo "   (cva6.py target $CTARGET, config package ${CFG}_config_pkg.sv)")"
  derive_cfg "$T"
  PKG="$REPO/core/include/${CFG}_config_pkg.sv"
  # The coprocessor (and the CDFG engine in it) exists only with CoproType =
  # COPRO_EXAMPLE (ariane.sv gen_COPRO_EXAMPLE); otherwise there is nothing to compare.
  if [ ! -f "$PKG" ] || ! grep -qE 'CoproType:[[:space:]]*config_pkg::COPRO_EXAMPLE' "$PKG"; then
    {
      echo "== $T"
      echo "   target: not applicable (no example coprocessor: $(grep -oE 'CoproType:[^,]*' "$PKG" 2>/dev/null || echo "no $PKG"))"
    } >> "$SUMMARY"
    echo "$P $T: not applicable, ${CFG}_config_pkg.sv builds no example coprocessor"
    SOFT=1
    continue
  fi
  PAIRS=$(pairs_for "$T"); P2ONLY=$(p2only_for "$T"); CANARY=$(canary_for "$T")
  # Phase-1 RTL first, then back to the working tree: the last model is Phase 2.
  swap_to_ref
  run_set "$T" phase1 $PAIRS $CANARY
  restore
  run_set "$T" phase2 $PAIRS $P2ONLY
  # Determinism before blame: rerun the Phase-2 side of every differing pair.
  declare -A RERUN=()
  if [ "${MODEL_STATE[$T|phase1]}" = ok ] && [ "${MODEL_STATE[$T|phase2]}" = ok ]; then
    for t in $PAIRS; do
      [[ "${VER[$T|phase1|$t]} ${VER[$T|phase2|$t]}" == *COMPILE-FAIL* ]] && continue
      same_run "$T" "$t" phase1 phase2 || { run_test "$T" phase2 "$t" .rerun; RERUN[$t]=1; }
    done
  fi

  {
    echo "== $T   (phase1 = $REF_DESC, phase2 = working tree)"
    [ "$CFG" != "$CTARGET" ] && echo "   derived: $CTARGET with CoproType = COPRO_EXAMPLE (${CFG}_config_pkg.sv)"
    echo "   model phase1: ${MODEL_STATE[$T|phase1]:-not built}   model phase2: ${MODEL_STATE[$T|phase2]:-not built}"
    printf "   %-32s %-20s %-20s %s\n" test phase1 phase2 result
  } >> "$SUMMARY"
  TV=gated; npass=0; tfail=0
  if [ "${MODEL_STATE[$T|phase2]}" != ok ]; then
    TV="FAILED (phase-2 model: ${MODEL_STATE[$T|phase2]:-not built})"; RC=1
  elif [ "${MODEL_STATE[$T|phase1]}" = MODEL-NOT-SWAPPED ] || [ "${MODEL_STATE[$T|phase1]}" = NO-ENGINE ]; then
    TV="FAILED (phase-1 model: ${MODEL_STATE[$T|phase1]})"; RC=1
  elif [ "${MODEL_STATE[$T|phase1]}" != ok ]; then
    TV="not gated (phase-1 model did not build)"; SOFT=1
  fi
  for t in $PAIRS; do
    a="${VER[$T|phase1|$t]} ${CYC[$T|phase1|$t]}"; b="${VER[$T|phase2|$t]} ${CYC[$T|phase2|$t]}"
    [ "${VER[$T|phase1|$t]}" = SUCCESS ] && [ "${VER[$T|phase2|$t]}" = SUCCESS ] && npass=$((npass+1))
    if [[ $TV != gated ]]; then r="-"
    elif [[ "${VER[$T|phase1|$t]} ${VER[$T|phase2|$t]}" == *COMPILE-FAIL* ]]; then
      r="COMPILE-FAIL (the test does not build)"; RC=1; tfail=$((tfail+1))
    elif same_run "$T" "$t" phase1 phase2; then
      if [ "${VER[$T|phase2|$t]}" = SUCCESS ]; then r=identical; else r="identical (both ${VER[$T|phase2|$t]}: pre-existing)"; fi
    elif [ -n "${RERUN[$t]:-}" ] && ! same_run "$T" "$t" phase2 phase2 .rerun; then
      r="NONDETERMINISTIC (phase-2 rerun differs from itself)"; RC=1; tfail=$((tfail+1))
    else
      r=DIFFERENT; RC=1; tfail=$((tfail+1))
    fi
    printf "   %-32s %-20s %-20s %s\n" "$t" "$a" "$b" "$r" >> "$SUMMARY"
  done
  for t in $P2ONLY; do
    b="${VER[$T|phase2|$t]} ${CYC[$T|phase2|$t]}"
    if [ "${VER[$T|phase2|$t]}" = SUCCESS ]; then r="ok (phase 2 only)"; else r="FAILED (phase 2 only, must pass)"; RC=1; tfail=$((tfail+1)); fi
    printf "   %-32s %-20s %-20s %s\n" "$t" "-" "$b" "$r" >> "$SUMMARY"
  done
  for t in $CANARY; do
    a="${VER[$T|phase1|$t]} ${CYC[$T|phase1|$t]}"
    case "${VER[$T|phase1|$t]}" in
      SUCCESS) r="CANARY PASSED ON PHASE 1: model is not Phase 1"; RC=1; tfail=$((tfail+1)) ;;
      FAILED)  r="ok (canary fails on phase 1)" ;;
      *)       r="canary did not run (${VER[$T|phase1|$t]:-none})"; [ "$TV" = gated ] && { RC=1; tfail=$((tfail+1)); } ;;
    esac
    printf "   %-32s %-20s %-20s %s\n" "$t (canary)" "$a" "-" "$r" >> "$SUMMARY"
  done
  if [ "$TV" = gated ] && [ "$tfail" -gt 0 ]; then TV="FAILED ($tfail check(s) above)"
  elif [ "$TV" = gated ] && [ "$npass" = 0 ]; then TV="inconclusive (no pair passes on both versions)"; SOFT=1; fi
  echo "   target: $TV" >> "$SUMMARY"
  unset RERUN
done

echo "=== summary (also in $SUMMARY) ==="
cat "$SUMMARY"
if [ $RC != 0 ]; then echo "=== Phase-1 vs Phase-2 differential: FAIL ==="; exit 1; fi
if [ $SOFT != 0 ]; then echo "=== Phase-1 vs Phase-2 differential: INCOMPLETE (a target is inconclusive, not gated or not applicable) ==="; exit 3; fi
echo "=== Phase-1 vs Phase-2 differential: PASS ==="
exit 0
