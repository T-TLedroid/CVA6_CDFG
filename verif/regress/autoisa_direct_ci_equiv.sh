#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_direct_ci_equiv.sh -- lockstep equivalence of the refactored CDFG
# engine (core/cvxif_example/cdfg_engine.sv + its provider) against the frozen
# Phase-1 engine (verif/tb/cvxif_cdfg/cdfg_engine_phase1_ref.sv).
#
# For each seed, 300000 cycles of random issue / commit / kill / backpressure
# stimulus (cdfg_engine_equiv_tb.sv):
#   * every output of the two engines is identical in every cycle;
#   * their event traces (ACCEPT / DISPAT / DONE / RESULT, with cycle numbers and
#     engine_lat) are identical. Since Phase-2 step 10 the new engine's lines also
#     end with "cdfg_id=<n> job_seq=<n>", which the frozen engine cannot print:
#     that suffix is stripped before the comparison (decision 17), and the two
#     fields are checked on their own by cdfg_events_to_csv.py check (verdict
#     TRACE CHECK);
#   * the provider contract holds on the new engine <-> dispatcher boundary and
#     on every provider behind the dispatcher (every provider the CDFG table
#     names; the checkers are bound by cdfg_prov_binds.svh, generated);
#   * coverage floors prove kills, commits and backpressure hit every job state.
#
# With --mutations (about 30 extra seconds; the regression command passes it) it
# also proves the check has teeth: deliberately broken engines / dispatchers /
# providers must each be rejected in the expected way. Twelve are fixed; one more,
# ack_bcast_<provider>, is made per CDFG table entry (fifteen in all with three
# entries). An expected contract violation may name the checker that must catch
# it, e.g. "CONTRACT VIOLATION C3 [cdfg_prov_demo]"; without a name any checker
# will do.
#
# The provider files compiled are the ones the CDFG table names, as
# util/gen_cdfg_cfg.py --providers lists them (needs PyYAML: use the venv).
#
# Exit status 0 only if everything behaves as described.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
# The tool environment (verif/regress/autoisa_env.sh), unless already loaded.
[ -n "${AUTOISA_ENV_ROOT:-}" ] || . "$REPO/verif/regress/autoisa_env.sh"

MUTATIONS=0
[ "${1:-}" = "--mutations" ] && MUTATIONS=1
SEEDS="${CDFG_EQUIV_SEEDS:-1 2 3}"
ulimit -c 0   # a rejected mutation ends in $fatal (abort); no core files wanted

VL="${VERILATOR:-${VERILATOR_INSTALL_DIR:-$REPO/tools/verilator-v5.008}/bin/verilator}"
[ -x "$VL" ] || VL="$(command -v verilator || true)"
[ -n "$VL" ] || { echo "Error: verilator not found"; exit 1; }
PY="${PYTHON:-python3}"
CONV="$REPO/verif/tests/custom/cv_xif/cdfg_events_to_csv.py"

OBJDIR="${CDFG_EQUIV_OBJDIR:-$REPO/tools/cdfg_equiv_obj}"
TBDIR="$REPO/verif/tb/cvxif_cdfg"
# The RTL under test: the providers of the CDFG table (each once, in table
# order), the provider bank, the dispatcher and the engine. A mutation edits a
# copy of one of these files, named by its basename.
if ! PROVIDERS="$("$PY" "$REPO/util/gen_cdfg_cfg.py" --providers)" || [ -z "$PROVIDERS" ]; then
  echo "FAILED: cannot list the providers (python3 util/gen_cdfg_cfg.py --providers)"; exit 1
fi
RTL=()
while read -r _ _ _ path; do
  [[ " ${RTL[*]} " == *" $REPO/$path "* ]] || RTL+=("$REPO/$path")
done <<<"$PROVIDERS"
RTL+=("$REPO/core/cvxif_example/cdfg_prov_bank.sv"
      "$REPO/core/cvxif_example/cdfg_dispatch.sv"
      "$REPO/core/cvxif_example/cdfg_engine.sv")

# build <objdir> <rtl.sv>...
build() {
  local obj="$1"; shift
  rm -rf "$obj"
  "$VL" --binary --timing -j 4 -Mdir "$obj" --top-module cdfg_engine_equiv_tb \
      "$REPO/core/cvxif_example/include/cvxif_instr_pkg.sv" \
      "$REPO/core/cvxif_example/include/cdfg_cfg_pkg.sv" "$@" \
      "$TBDIR/cdfg_engine_phase1_ref.sv" "$TBDIR/cdfg_provider_checker.sv" \
      "$TBDIR/cdfg_engine_equiv_tb.sv" -I"$TBDIR" +define+CDFG_EVENT_TRACE \
      -Wno-UNUSED -Wno-WIDTH -Wno-DECLFILENAME -Wno-TIMESCALEMOD -Wno-UNOPTFLAT -Wno-LATCH \
      -Wno-fatal -CFLAGS -O1 > "$obj.build.log" 2>&1 < /dev/null
}

# run_seed <objdir> <seed> : sets VERDICT to PASS, or to the reason of failure
run_seed() {
  local log="$1/seed$2.log"
  # The group redirect keeps bash's "Aborted" notice of a $fatal run out of the output.
  local st=0
  { "$1/Vcdfg_engine_equiv_tb" +SEED="$2" > "$log" 2>&1 < /dev/null; st=$?; } 2> /dev/null
  if grep -q "CONTRACT VIOLATION" "$log"; then
    # rule and the checker that caught it, e.g. "CONTRACT VIOLATION C3 [cdfg_prov_demo]"
    VERDICT="$(grep -o "CONTRACT VIOLATION C[0-9] \[[^]]*]" "$log" | head -1)"
  elif grep -q "EQUIV MISMATCH" "$log"; then
    VERDICT="EQUIV MISMATCH"
  elif [ $st -ne 0 ] || ! grep -q "cdfg_equiv\] PASS" "$log"; then
    VERDICT="FAILED: $(grep -E "cdfg_equiv\]|%Error" "$log" | head -2 | tr '\n' ' ')"
  elif ! cmp -s <(grep '^\[cdfg\] ' "$log" | cut -c8- | sed -E 's/ cdfg_id=[0-9]+ job_seq=[0-9]+$//') \
                <(grep '^\[cdfg-ref\] ' "$log" | cut -c12-) \
       || [ "$(grep -c '^\[cdfg\] ' "$log")" -lt 1000 ]; then
    VERDICT="TRACE MISMATCH"
  elif ! CHECK_OUT="$("$PY" "$CONV" check "$log" 2>&1)"; then
    VERDICT="TRACE CHECK: $(echo "$CHECK_OUT" | head -1 | sed 's/^\[cdfg_check\] [^:]*: //')"
  else
    VERDICT="PASS"
    TRACE_LINES="$(grep -c '^\[cdfg\] ' "$log")"
    CHECK_JOBS="$(echo "$CHECK_OUT" | grep -oE '[0-9]+ jobs')"
  fi
  [ "$VERDICT" = "PASS" ] || return 1
  rm -f "$log"   # the passing trace is large and reproducible
}

# verdict_matches <verdict> <expected>: equal, or <expected> names only the rule
# ("CONTRACT VIOLATION C2") and <verdict> adds the checker that caught it, or
# <expected> is "TRACE CHECK" and <verdict> adds the first error.
verdict_matches() {
  [ "$1" = "$2" ] && return 0
  [ "$2" = "TRACE CHECK" ] && [[ "$1" == "TRACE CHECK:"* ]] && return 0
  [[ "$2" != *"["* ]] && [ "${1%% \[*}" = "$2" ]
}

echo "=== AutoISA Direct-CI engine equivalence (refactored vs frozen Phase-1) ==="
rc=0
if ! build "$OBJDIR" "${RTL[@]}"; then
  echo "FAILED: build (see $OBJDIR.build.log)"; tail -15 "$OBJDIR.build.log"; exit 1
fi
for s in $SEEDS; do
  if run_seed "$OBJDIR" "$s"; then
    printf "  seed %-3s PASS: 300000 cycles, outputs identical, event traces identical (%s lines), cdfg_id/job_seq checked (%s)\n" \
           "$s" "$TRACE_LINES" "$CHECK_JOBS"
  else
    printf "  seed %-3s %s  (log: %s)\n" "$s" "$VERDICT" "$OBJDIR/seed$s.log"; rc=1
  fi
done

if [ $MUTATIONS -eq 1 ]; then
  echo "--- mutations (each must be rejected as stated) ---"
  MUTDIR="$OBJDIR.mut"
  rm -rf "$MUTDIR"; mkdir -p "$MUTDIR"
  # name | file | expected verdict | old text | new text
  # start_route rotates the routing (a job of index k starts provider (k-1) mod
  # NbCdfg), so each job still reaches exactly one, wrong, provider for any table
  # size; idx != i (its form up to step 9b) starts two providers at once from
  # three entries on, which cdfg_dispatch's own check stops first.
  # The step-10 mutations break the trace fields only (TRACE CHECK). Not used:
  # RESULT printing the engine slot's cdfg_id instead of the buffer's. It is
  # equivalent, because the slot takes no new job while the buffer is full
  # (eng_take_run needs bbuf_free), so the slot still holds the same job.
  # Dropping the buffer's copy is the fault that shows (cdfg_id_buf_copy).
  # ack_bcast_<p>, one per table entry: the dispatcher also acks the provider of
  # that entry while it is idle, which the checker bound to its module must
  # catch (C3). <p> is the provider's name without cdfg_prov_, plus _<index>
  # if two entries share the provider. The mutations are read from a here-string,
  # not a pipe, so that rc=1 inside the loop reaches the end of the script.
  MUT_HEAD="$(cat <<'MUTATIONS'
abort_stale|cdfg_engine.sv|CONTRACT VIOLATION C2|assign prov_abort = eng_kill;|assign prov_abort = commit_valid_i && commit_i.commit_kill && (eng_q.hartid == commit_i.hartid) && (eng_q.id == commit_i.id);
kill_race|cdfg_engine.sv|CONTRACT VIOLATION C2|eng_q.valid && prov_done && !eng_kill && bbuf_free;|eng_q.valid && prov_done && bbuf_free;
dispatch_busy|cdfg_engine.sv|CONTRACT VIOLATION C1|eng_take_run  = !eng_q.valid && q0_v && bbuf_free && !q0_cu.killed;|eng_take_run  = q0_v && bbuf_free && !q0_cu.killed;
commit_carry|cdfg_engine.sv|EQUIV MISMATCH|rbuf_d.commit_seen = eng_d.commit_seen;|rbuf_d.commit_seen = eng_q.commit_seen;
operand_swap|cdfg_engine.sv|EQUIV MISMATCH|{q0_q.op_c, q0_q.op_b, q0_q.op_a}|{q0_q.op_c, q0_q.op_a, q0_q.op_b}
late_done_delay|cdfg_prov_delay.sv|EQUIV MISMATCH|assign stage_done = (cnt_q <= 6'd1);|assign stage_done = (cnt_q == 6'd0);
late_done_demo|cdfg_prov_demo.sv|EQUIV MISMATCH|assign stage_done = (cnt_q <= 6'd1);|assign stage_done = (cnt_q == 6'd0);
start_route|cdfg_dispatch.sv|EQUIV MISMATCH|assign p_start[i] = start_ok && (idx_i == cdfg_idx_t'(i));|assign p_start[i] = start_ok && (idx_i == cdfg_idx_t'((i + 1) % NbCdfg));
MUTATIONS
)"
  MUT_ACK=""
  while read -r idx cname prov _; do
    label="${prov#cdfg_prov_}"
    [ "$(grep -c " $prov " <<<"$PROVIDERS")" -gt 1 ] && label="${label}_$idx"
    MUT_ACK+="ack_bcast_$label|cdfg_dispatch.sv|CONTRACT VIOLATION C3 [$prov]|"
    MUT_ACK+="assign p_ack[i]   = ack_i   && !p_idle[i];|"
    MUT_ACK+="assign p_ack[i]   = ack_i   && (!p_idle[i] || i == CDFG_IDX_${cname^^});"$'\n'
  done <<<"$PROVIDERS"
  MUT_TAIL="$(cat <<'MUTATIONS'
trace_done|cdfg_engine.sv|TRACE MISMATCH|assign trace_done = eng_q.valid && prov_done && !eng_kill && !done_traced_q;|assign trace_done = eng_q.valid && prov_done && !done_traced_q;
seq_stuck|cdfg_engine.sv|TRACE CHECK|if (issue_valid_i) seq_q <= seq_q + 1'b1;|if (issue_valid_i) seq_q <= seq_q;
seq_run_copy|cdfg_engine.sv|TRACE CHECK|      eng_d.job_seq     = q0_cu.job_seq;|
cdfg_id_buf_copy|cdfg_engine.sv|TRACE CHECK|      rbuf_d.cdfg_id     = eng_q.cdfg_id;|
MUTATIONS
)"
  while IFS='|' read -r name file want old new; do
    [ -n "$name" ] || continue
    MUT_RTL=()
    for f in "${RTL[@]}"; do cp "$f" "$MUTDIR/"; MUT_RTL+=("$MUTDIR/$(basename "$f")"); done
    if ! "$PY" - "$MUTDIR/$file" "$old" "$new" <<'EOF'
import sys
path, old, new = sys.argv[1:4]
text = open(path).read()
if text.count(old) != 1:
    sys.exit(f"mutation text occurs {text.count(old)} times in {path}: {old!r}")
open(path, "w").write(text.replace(old, new))
EOF
    then printf "  mutation %-15s could not be applied  FAILED\n" "$name"; rc=1; continue; fi
    if ! build "$MUTDIR/obj" "${MUT_RTL[@]}"; then
      printf "  mutation %-15s does not build  FAILED\n" "$name"; rc=1; continue
    fi
    VERDICT="PASS"
    for s in $SEEDS; do run_seed "$MUTDIR/obj" "$s" || break; done
    if verdict_matches "$VERDICT" "$want"; then
      printf "  mutation %-15s rejected: %s  ok\n" "$name" "$VERDICT"
    else
      printf "  mutation %-15s expected %s, got %s  FAILED\n" "$name" "$want" "$VERDICT"; rc=1
    fi
  done <<<"$MUT_HEAD"$'\n'"$MUT_ACK$MUT_TAIL"
fi

if [ $rc -eq 0 ]; then echo "=== engine equivalence: PASS ==="; else echo "=== engine equivalence: FAIL ==="; fi
exit $rc
