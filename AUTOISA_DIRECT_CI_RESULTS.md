# AutoISA Direct-CI — Phase 1 Progress & Verification Status

> Companion to [`AUTOISA_DIRECT_CI_DESIGN.md`](./AUTOISA_DIRECT_CI_DESIGN.md).
> Spec reference: [`AUTOISA_DIRECT_CI_TUTORIAL.md`](./AUTOISA_DIRECT_CI_TUTORIAL.md).
> Phase-2 results: [`AUTOISA_DIRECT_CI_PHASE2_RESULTS.md`](./AUTOISA_DIRECT_CI_PHASE2_RESULTS.md).

## 1. Current verification status

| Layer | What | Result |
|---|---|---|
| Engine, module-level | `cdfg_tb` unit TB — functional, queue-depth, **queue-full (§11.5)**, **result-backpressure 1/2/4/8 (§11.6)**, **kill queued/running/done + race (§11.7/§8.4)**, commit-gate (§8.1), **randomized 270 vectors (§11.1)** | ✅ 332 checks, 0 fail |
| Engine latency | in-engine event tracer — `engine_lat` = 1/2/4/8/16 (delay), 3/6/12/24 (cdfg) | ✅ exact |
| Full core, functional | `cvxif_mac`, `cvxif_delay`, `cvxif_cdfg_demo` (regression intact) | ✅ SUCCESS |
| Full core, randomized | `autoisa_direct_ci_correctness` — 150 randomized `cus_delay` vectors | ✅ SUCCESS |
| Full core, overlap | `autoisa_direct_ci_overlap` — distance-to-consumer sweep + dependency check | ✅ SUCCESS |

### 1.1 The one command

```bash
source .venv/bin/activate        # sets RISCV, Verilator 5.008, Spike, ... (AUTOISA_DIRECT_CI_SETUP.md)
bash verif/regress/run_autoisa_direct_ci_all.sh
```

Without the venv active, the script loads the same tool environment itself
(`verif/regress/autoisa_env.sh`). On a new machine, `bash verif/regress/autoisa_setup.sh`
installs the tools first; see [`AUTOISA_DIRECT_CI_SETUP.md`](./AUTOISA_DIRECT_CI_SETUP.md).

Runs the unit TB + all directed/randomized/overlap tests (built with
`+define+CDFG_EVENT_TRACE`) and writes `results/autoisa_direct_ci/{delay,cdfg}_{events,latency}.csv`
and `overlap.csv`.
Phase 2 added four more stages to the same command: the provider contract self-test
(`autoisa_direct_ci_provider_contract.sh`), the CDFG configuration checks
(`autoisa_direct_ci_cfg.sh`), the engine equivalence check (`autoisa_direct_ci_equiv.sh`) and
the CDFG timing check (`autoisa_direct_ci_timing.sh`). Phase 2 step 7d added two full-core tests
of the class encoding, `cvxif_cdfg_class` and `cvxif_cdfg_class_illegal`, and two CSVs from the
first (`class_events.csv`, `class_latency.csv`); see the Phase-2 plan §0. How to add a CDFG,
and what each stage checks for it: [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md).
Exit 0 only if every unit case, every directed test and all Phase-2 stages pass.

The results in this document were measured on the Phase-1 engine. Phase 2 (step 3) has since
moved the datapath out of `cdfg_engine.sv` into a provider; the equivalence stage shows the
refactored engine produces identical outputs and event traces in every cycle, so every number
below still holds. The CSVs regenerate byte-identically, except that `cvxif_delay.S` gained
three cases on 2026-12-04 (`lat_sel` 5/6/7, Phase-2 plan decision 5). That run replaced
`delay_events.csv` and `delay_latency.csv`, the earlier jobs' latencies unchanged.

**Re-verified 2026-11-12** on the current machine (Ubuntu 24.04, toolchain at
`/home/user/cva6toolchain`, freshly built Verilator 5.008 and Spike): 332 unit checks, all five
full-core tests `SUCCESS`, and all seven CSVs byte-identical to the committed ones. This run is
the baseline (step 0) for Phase 2.
*Corrected 2026-12-10:* two of those seven, `events.csv` and `latency.csv`, were never written by
the regression; they were the converter's default outputs, committed with the first harness. The
check covered the five regenerated files. The two were removed (Phase-2 plan §0).
*Corrected 2026-12-10 (Phase-2 step 10):* the per-job rows of `*_latency.csv` were keyed by the
core's transaction id, which the core reuses, so a later job with the same id replaced an
earlier one. Just before step 10b, `delay_latency.csv` held 6 of its 10 jobs and
`cdfg_latency.csv` 5 of 6 (the Phase-2 reports: 8 of 21 class jobs, 8 of 90 varmul). The rows that were there are right, and
so are the `#` means and the latencies in §1.2, which pair events in order. Since step 10b
every event line ends with `cdfg_id` and `job_seq`, a number the engine gives each job and
never reuses; `*_latency.csv` has one row per job, and both CSV kinds end with these two
columns. `cdfg_id` plays the part of the tutorial's `subgraph_id` (§10); the earlier columns
are unchanged.

### 1.2 Engine latency — verified via in-engine event instrumentation (Task 6)

`cdfg_engine.sv` carries an `` `ifdef CDFG_EVENT_TRACE ``-gated tracer; `engine_lat`
(DONE − DISPATCH) is the pure engine compute latency, isolated from fetch/issue.

| Op | lat | configured | measured `engine_lat` |
|---|---|---|---|
| `cus_delay` | 0 / 1 / 2 / 3 / 4 | 1 / 2 / 4 / 8 / 16 | **1 / 2 / 4 / 8 / 16** |
| `cus_delay` (undocumented, added 2026-12-04) | 5 / 6 / 7 | 32 / 1 / 1 (6-bit stage counter wraps) | **32 / 1 / 1** |
| `cus_cdfg_demo` | 0 / 1 / 2 / 3 | 3 / 6 / 12 / 24 | **3 / 6 / 12 / 24** |

### 1.3 Overlap / distance-to-consumer sweep (§11.2 / §11.4)

`autoisa_direct_ci_overlap` measures T(K) = cycles(producer `cus_delay` lat=4 →
K independent scalars → dependent consumer). The `max(producer, K·scalar)` shape
— flat at ~20 for K≤2 then rising — is the overlap evidence:

| K | 0 | 1 | 2 | 4 | 8 | 16 | 32 | producer-only |
|---|---|---|---|---|---|---|---|---|
| T (cyc) | 20 | 20 | 20 | 21 | 23 | 27 | 38 | 19 |

## 2. Conformance vs. the tutorial

### ✅ Protocol/control substrate — conforms (engine unit TB)
`issue_ready = queue_has_free` (not `!engine_busy`); accept-while-engine-busy;
atomic capture; id-keyed results/commits/kills; `result_valid = done && commit_seen && !killed`;
kill QUEUED→drop / RUNNING→abort / DONE→delete; **kill wins the same-cycle race**;
result buffer holds payload stable under backpressure and never overwrites.
The commit interface and `result_ready` backpressure are consumed by the engine.

### ⚠️ Known limitation — CV-X-IF rs3 unreliable under RAW (cv32a65x)
Even after the rs3-width fixes (see design doc §6), the core's `forward_rs3`
path intermittently delivers `rs3=0` on the accept cycle when rs3 has a pending
producer. rs1/rs2 are fine. Consequence: **randomized `cus_cdfg_demo` is verified
by driving the engine directly in the unit TB** (120 vectors, deterministic), not
through the core. Directed `cvxif_cdfg_demo.S` passes (scheduling lets rs3 commit).
A real fix lives in the core's rs3 forwarding/scoreboard, out of Phase-1 scope.

> Phase 2 step 7d found a likely cause in the coprocessor rather than the core: on `cv32a65x`
> it receives `NrRgprPorts = 6`, so its `NrRgprPorts == 3` guards are false and it accepts
> without waiting for `rs_valid[2]`, while the core still stalls on rs3 and offers the
> instruction again (design doc §5, "rs3 gating").
> **Confirmed 2026-12-10, not fixed.** The reproducer `cvxif_cdfg_rs3_raw.S` puts a long divide
> into the rs3 of `cus_cdfg_demo`. On the Phase-1 RTL and on the Phase-2 RTL alike, the
> instruction is accepted nine times, computes with rs3's old value, and the core hangs in
> the second run. On `cv32a60x` (3 ports) it passes.
> **The coprocessor's rs3 guard fault on 6-port configurations is fixed in Phase 2 step R
> (2026-12-10).** Its guards test `NrRgprPorts >= 3` (Phase-2 plan §4.4, design doc §5). The
> reproducer passes on both targets, with one `ACCEPT` per CDFG instruction, and runs in the
> regression command. This limitation is not closed: Phase 1's randomized `cus_cdfg_demo`
> through the core was not rerun. Since Phase 2 step 13b `autoisa_direct_ci_table` runs
> `cdfg_demo` (class-encoded) through the core with random and corner values on all three
> registers; no randomized test puts a pending long-latency producer on rs3 (Phase-2 results §5).
> A separate, pre-existing issue, fixed in Phase 2 step R.4: the upstream `ADD_RS3_R` wrote
> x10 while the core tracked its rd field, so back-to-back dependent uses read wrong values
> on both targets. It now writes its rd field (Phase-2 plan §6 risk 6, decision 15;
> regression test `cvxif_add_rs3_rtype.S`).

### ⚠️ Structure
The spec *suggests* three RTL files; all three blocks (queue / engine / result
buffer + job state) live in one module (`cdfg_engine.sv`) for Phase-1's single
engine. The §8.5 job state machine is modeled as `commit_seen`/`killed` flags.

## 3. Phase-1 checklist (tutorial §13)

| Item | Status |
|---|---|
| Direct encoding (`rd/rs1/rs2/rs3`, no pack/pop) | ✅ |
| Acceptance (`valid && ready && accept` captures job) | ✅ unit TB |
| Queue semantics (engine busy ≠ block; capacity does) | ✅ unit TB queue_full |
| Asynchronous execution (independent scalar before CI result) | ✅ overlap sweep |
| Dependency correctness (consumer of pending rd waits) | ✅ overlap + unit TB |
| In-order boundary | ✅ core behavior |
| Result protocol (stable until `valid && ready`) | ✅ unit TB backpressure |
| ID correctness (request/result/commit/kill share `hartid+id`) | ✅ |
| Commit gate (compute before commit ≠ writeback) | ✅ unit TB commit_gate |
| Kill handling (queued/running/done discardable) | ✅ unit TB kill matrix |
| Race handling (kill priority) | ✅ unit TB kill_done_race |
| Measurement (accept/dispatch/done/result/consumer cycles) | ✅ `*_events.csv` + `*_latency.csv` + `overlap.csv` |
| Functional testing (randomized vectors) | ✅ delay 300 + cdfg 120 vectors |
| Regression (existing CV-X-IF tests pass) | ✅ cvxif_mac/cycle_count path intact |
| Reproducibility (one documented command) | ✅ run_autoisa_direct_ci_all.sh |

## 4. Files added by the verification layer

- `verif/tb/cvxif_cdfg/` — `cdfg_tb.sv` (engine unit TB), `cdfg_tb_main.cpp`
  (C++ clk driver), `Flist.cdfg`, `run.sh`. The Verilator output directory `obj_dir/` was
  committed by mistake (machine-specific paths) and has been removed from git; `run.sh` now
  builds in the git-ignored `tools/cdfg_tb_obj` (override with `CDFG_TB_OBJDIR`).
- `verif/tests/custom/cv_xif/autoisa_direct_ci_correctness.c` — randomized delay.
- `verif/tests/custom/cv_xif/autoisa_direct_ci_overlap.S` — overlap/sweep.
- `verif/tests/custom/cv_xif/cdfg_events_to_csv.py` — events/latency/overlap → CSV.
- `verif/regress/autoisa_direct_ci_unit.sh`, `autoisa_direct_ci.sh`,
  `run_autoisa_direct_ci_all.sh`.
- Reports: `results/autoisa_direct_ci/{delay,cdfg}_{events,latency}.csv` and `overlap.csv`
  (since Phase 2 step 7d also `class_{events,latency}.csv`).

## 5. Follow-on work (post-Phase-1)

Item 4 (real, configurable CDFG datapaths) is now Phase 2: see
[`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md) for the plan and its
current status. Multi-engine concurrency and items 1-3 are not in Phase 2 scope.

1. Fix CV-X-IF rs3 under RAW so randomized `cus_cdfg_demo` can run through the full core
   (currently engine-direct only). The cause sits in the coprocessor, not the core's forwarding:
   its `NrRgprPorts == 3` guards (found in Phase 2 step 7d, confirmed by `cvxif_cdfg_rs3_raw.S`
   on 2026-12-10; §2 note, design doc §5). *The guard fault is fixed in Phase 2 step R. Since
   step 13b `autoisa_direct_ci_table` runs randomized `cdfg_demo` values through the core; a
   randomized stream with a pending producer on rs3 is not written (Phase-2 results §5).*
2. Full-core `commit_kill` generation + a controlled misprediction rollback test.
3. Audit `copro_alu.sv` `NrRgprPorts==3` exact checks (cus_mac rs3). *Done in Phase 2 step R:
   all seven test `>= 3`.*
4. Multiple CDFG engines + per-engine dispatch; real AutoISA CDFG datapaths.
