# AutoISA Direct-CI — Phase 2 Plan: Configuration-Driven CDFG Engine

> Inputs: [`AUTOISA_DIRECT_CI_RESULTS.md`](./AUTOISA_DIRECT_CI_RESULTS.md) (Phase-1 status),
> [`AutoISA_Direct_CI_CDFG_Configuration_Plan.md`](./AutoISA_Direct_CI_CDFG_Configuration_Plan.md) (direction),
> [`AUTOISA_DIRECT_CI_DESIGN.md`](./AUTOISA_DIRECT_CI_DESIGN.md) (Phase-1 design).

## 0. Status (2026-12-12)

| Step | State | Evidence |
|---|---|---|
| 0 Baseline | **Done** | Full Phase-1 regression reproduced on this machine: 332 unit checks, 5/5 full-core tests `SUCCESS`, all 7 CSVs byte-identical to the committed ones |
| 1 Provider contract | **Done** | [`AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`](./AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md); checker + reference provider + self-test pass (legal run and 8/8 mutations); stage `[3/6]` of the regression command |
| 2 YAML table + generator v0 | **Done** | `config/cdfg/cdfg_table.yaml` → `util/gen_cdfg_cfg.py` → `core/cvxif_example/include/cdfg_cfg_pkg.sv`. Encoding settled (§7.1). Stage `[4/6]`: generator tests 8/8 (32 invalid tables rejected), 256,455 consistency checks against the real Phase-1 decoder, and 7/7 mutations caught (`--mutations`) |
| 3 Engine refactor | **Done** | `cdfg_engine.sv` has no datapath; it drives the transitional provider `cdfg_prov_legacy.sv` through the contract (replaced by `cdfg_dispatch.sv` in step 6). Evidence below |
| Decision 5 (`lat_sel` 5-7) | **Done** (2026-12-04) | §7 decision 5. Generator tests 8/8 (37 invalid tables rejected); `test_latency_matches_measured_csv` covers all 8 `lat_sel` values of `cus_delay` against the core. The CSV baseline changed once, on purpose (see below) |
| Decision 6 (provider selection) | **Done** (2026-12-09) | §7 decision 6; implemented as step 6b |
| 4 Provider `delay` | **Done** (2026-12-04) | `cdfg_prov_delay.sv`, wrapped by `cdfg_prov_legacy.sv`. Evidence below |
| 5 Provider `cdfg_demo` | **Done** (2026-12-04) | `cdfg_prov_demo.sv`; `cdfg_prov_legacy.sv` now only selects between the two providers. Evidence below |
| 6 Dispatcher | **Done** (2026-12-09) | `cdfg_dispatch.sv` + generated `cdfg_prov_bank.sv`; the engine carries `{idx, param}` from `cdfg_decode()`. Evidence below |
| 7 Decoder generalization | **Done** (2026-12-09) | Plan in §4.1: four gated sub-steps 7a-7d, one commit each. Decisions 7-11 in §7; decision 6 amended (the queue stores the CDFG id). `cdfg_decode()` alone decides which instructions are CDFGs, and class-encoded instructions run through the real core. Evidence below |
| 8 Regression gate | **Done** (2026-12-10) | Plan in §4.2. `autoisa_direct_ci_phase1_diff.sh` runs the same CV-X-IF tests on the Phase-1 and the Phase-2 RTL, on cv32a60x, cv32a65x and `cv64a6_imafdc_sv39_copro` (the 64-bit default builds no coprocessor; §4.2 correction): 21/21 pairs identical, the class tests pass, the Phase-1 canary fails; 26/26 after the follow-ups (two upstream tests ported). Not part of the one command. Evidence below; the rs3 fault is confirmed (§6 risk 3) |
| Cleanup after step 8 | **Done** (2026-12-10) | Docs and test tooling, no behaviour change: the orphan `events.csv` / `latency.csv` removed, stage 2 writes to a fixed output directory, the step-8 rs3 note corrected, two engine comments. Evidence below |
| Decode-path timing (after step 8) | **Done** (2026-12-10) | Report only: the coprocessor's issue path back to the core, `cdfg_decode()` -> `issue_ready`, 0.37 ns (0.22 of the core multiplier) with the 2-entry table; closes the timing README's step-7 item. Evidence below |
| 9 Variable-latency provider | **Done** (2026-12-10) | §4.3; decisions 12-14 in §7. `varmul`, a shift-add multiply whose latency is the bit length of rs2, added as a table entry and a provider: no change to the engine, the dispatcher or the coprocessor; the RTL change is the provider and the two generated files (the file lists, scripts and tests needed hand edits, listed below the §4 table). Through the core (directed and randomized, latency checked against the table) and through the engine (unit testbench, 664 checks). Evidence below |
| R rs3 fault | **Done** (2026-12-10) | §4.4; decision 14. The coprocessor's nine `NrRgprPorts == 3` guards test `>= 3`; `cvxif_cdfg_rs3_raw` passes and runs in the one command (ten full-core tests). The differential's reference gets the same fix: 28/28 pairs identical. R.4 (decision 15): `ADD_RS3_R` writes its rd field instead of a fixed x10; `cvxif_add_rs3_rtype` runs in the one command (eleven full-core tests); with both fixes in the reference, 31/31 pairs identical. Evidence below |
| 10 Trace/CSV: `cdfg_id`, `job_seq` | **Done** (2026-12-10) | §4.5; decisions 16-17 in §7. Every `[cdfg]` line ends with `cdfg_id` and `job_seq`, a job number that is never reused; `*_latency.csv` has one row per job (the CSV baseline changed once, in 10b). The equivalence stage strips the two fields and checks them on their own; the differential rejoins split lines and strips them: 31/31 pairs identical, and its commit traces and events match the R.4 run. No hardware change. Evidence below |
| 11 Unit-testbench protocol matrix for every CDFG | **Done** (2026-12-11) | §4.6 (sub-steps 11a-11e); decisions 18-20 in §7, decision 19 amended in 11b (latency modulo 2^XLEN, at most 65535 cycles). The generator also writes the testbench reference `verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv` (13 generator tests, the new one compares it with Python on 34,464 vectors in Verilator). `cdfg_tb.sv` runs, for every table index, the full matrix (functional, kill queued / running / done cycle / buffered, backpressure 1/2/4/8, queue-full, commit gate, randomized), every ordered pair back to back, and a 300-job mixed stream: 3,069 checks (664 in sections 1-17, unchanged). A new CDFG needs no unit-testbench change except the checker `bind`. No hardware change; `results/` unchanged. Evidence below |
| 12 Contract checks for every index; CV-X-IF issue checker | **Done** (2026-12-11) | §4.6 (sub-steps 12a-12c); decision 21 in §7. The contract self-test's dispatch run draws every table index, with result and latency from `cdfg_ref_pkg`, plus one `+IDX` run per table entry: 8 PASS lines, the four other statistics lines unchanged. A simulation-only checker, `core/cvxif_example/cvxif_issue_checker.sv` (`CVXIF_ISSUE_CHECK`, set by the one command and the differential), stops a test whose coprocessor accepts an instruction before the registers it reads are valid; it closes the step-R gap (the `instr_decoder.sv` guard break now fails two of the one command's tests). Differential: 31/31, traces and events identical to step 10. Evidence below |
| 13 Generator v1 | **Done** (2026-12-11) | §4.7 (sub-steps 13.0-13d); decisions 22-23 in §7. The generator also writes the class-encoded test macros and the free ids, a C reference with `cdfg_exec()`, the testbenches' checker binds, and the provider lines of the three file lists (between markers); the contract and equivalence scripts take the providers from `--providers`; the timing report names providers by one rule. A new full-core test, `autoisa_direct_ci_table.c`, runs every table index and legal parameter value through the core (408 jobs; 12 full-core tests). 15 generator tests. Everything that existed is unchanged: cycles and `ACCEPT` counts, CSVs, unit, contract and equivalence output, timing figures; differential 31/31. Evidence below |
| 14 "Adding a CDFG" | **Done** (2026-12-12) | §4.7 (sub-steps 14.0, 14a-14d); decisions 24-25 in §7. [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md), validated by a fresh agent adding the throw-away CDFG `addsh` (id 4, two packed parameters, latency set by one) from the document alone on a scratch branch: the first walk (14b) went green only after three fixes the document did not prescribe (the illegal-id test's fixed trap count, the generator tests' fixed ids, the timing check's 0.85 rule); 14c fixed them (decision 25) and the document; the second walk was green at its first regression run, changed exactly the files the document lists, and its rerun reproduced every cycle count and both new CSVs. Its 11 text defects were fixed in 14d, without a third walk. Both branches deleted; the one command rebuilt to 3 CDFGs and 12 tests each time with every cycle count unchanged. 14.0 made the two latency tests read every parameter from its bits of the trace's parameter field (test-only; evidence below) |
| 15 Results document | **Done** (2026-12-12) | [`AUTOISA_DIRECT_CI_PHASE2_RESULTS.md`](./AUTOISA_DIRECT_CI_PHASE2_RESULTS.md), every figure from fresh runs at `a27e7132c`: the one command (exit 0 in 3 min 54 s; 3,069 unit checks; 12/12 full-core tests with every cycle count and CSV unchanged; all six stages PASS) and then the differential alone (31/31 pairs identical, 10/10 Phase-2-only runs, both canaries fail on Phase 1; summary identical to step 13c). Each §9 criterion with its evidence, the files Phase 2 added or changed, limits and follow-on work. Documents only; the timing README's "today's worst" line corrected (it named the engine, 0.763; the worst is `cdfg_prov_demo`, 0.776). With it every §9 criterion is met |
| Third walk of "Adding a CDFG" (after step 15) | **Done** (2026-12-12) | At the user's request a fresh agent walked [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md) as fixed in 14d, at `f5fbcec5c`, adding `addsh` again on a scratch branch (§4.7): green at its first regression run, exactly the 20 files of step 7.3 with only the edits the document prescribes, every stage as the document says and as in the 14c re-walk, 19 minutes. Criteria written before the walk; all held. Its 10 defects, all minor, were fixed afterwards in the document, and in three descriptions that named the three-CDFG table (the header comment of `autoisa_direct_ci_table.c`, the timing README, SETUP) and the run times in CLAUDE.md; these fixes were not walked. Branch deleted; the one command back at 3 CDFGs and 12 tests with every cycle count unchanged |

**Evidence for step 3** (the refactor is required to change nothing observable):
- Unit testbench, unmodified: 332 checks pass and its complete output, including all 1,169 event-trace lines, is byte-identical to the Phase-1 engine's.
- Lockstep equivalence against the frozen Phase-1 engine (`verif/regress/autoisa_direct_ci_equiv.sh`, stage `[5/6]`): 3 seeds x 300,000 cycles of random issue / commit / kill / backpressure, every output identical in every cycle and the event traces identical (about 85,000 lines per seed). Per seed, kills hit the queue head, the second entry, the running job, the done cycle (143-198 kill-vs-done races) and the buffered result; a share of the stimulus is protocol-illegal.
- Seven deliberately broken engines / providers are each rejected as expected, among them the stale-kill hazard found in step 1 (`CONTRACT VIOLATION C2`), kill-vs-done, a one-cycle-late `done` and a wrong `DONE` trace line.
- The provider on its own passes the contract testbench, including late `ack` and abort-while-done, which the engine can never produce: 9,959 jobs checked for exact latency and result.
- Full core: 5/5 tests `SUCCESS`, all 7 CSVs byte-identical.

**Evidence for step 4** (again required to change nothing observable):
- `cdfg_prov_delay` on its own passes the contract testbench (`+DUT=delay`): 200,000 cycles,
  about 22,900 jobs checked for exact latency (all eight `lat_sel` values, including the
  6/7 wrap) and result, with late `ack` and abort in every state.
- Equivalence against the frozen Phase-1 engine: 3 seeds x 300,000 cycles, outputs and
  traces identical. Nine mutations rejected: `late_done` became `late_done_delay` and
  `late_done_demo`, and the new `ack_broadcast` (renamed `ack_bcast_delay` in step 5; the
  wrapper acks the idle delay provider too) is caught as C3 by the checker bound to
  `cdfg_prov_delay`. That checker is the only one that can see it.
- Full core: 5/5 tests `SUCCESS`, all 7 CSVs byte-identical to the decision-5 baseline;
  332 unit checks; no new Verilator warnings.

**Evidence for step 5** (again required to change nothing observable):
- `cdfg_prov_demo` on its own passes the contract testbench (`+DUT=demo`): 200,000 cycles,
  about 14,800 jobs checked for exact latency (all eight `lat_sel` values) and result, with
  late `ack` and abort in every state. Its coverage floor counts jobs at its shortest
  latency (3 cycles); the floor's `lat1` counter became `latmin` for that reason. The
  wrapper's statistics in the same testbench are identical to step 4's, number for number.
- Equivalence against the frozen Phase-1 engine: 3 seeds x 300,000 cycles, outputs and
  traces identical. Ten mutations rejected: `late_done_demo` moved to `cdfg_prov_demo.sv`,
  and the new `ack_bcast_demo` (the wrapper acks the idle demo provider too) is caught as C3
  by the checker bound to `cdfg_prov_demo`.
- Full core: 5/5 tests `SUCCESS`, all 7 CSVs byte-identical; 332 unit checks; unit
  testbench and core model confirmed rebuilt with the new file; no new Verilator warnings.

**Evidence for step 6** (again required to change nothing observable). Done in three
sub-steps, each with a full regression: 6a put `cdfg_cfg_pkg.sv` into the builds, 6b made the
engine carry the table entry (decision 6) while `cdfg_prov_legacy.sv` still selected, 6c
replaced that wrapper with the dispatcher and the generated bank. Baselines were captured
before the first edit.
- Engine unit testbench: its complete output, all 1,169 event-trace lines included, is
  byte-identical to the step-5 output after 6b and after 6c (only the line number of the
  testbench's own `$finish` moved).
- Equivalence against the frozen Phase-1 engine: 3 seeds x 300,000 cycles, outputs and
  traces identical, with the same trace-line counts as before step 6 (87,046 / 80,653 /
  85,463). Eleven mutations rejected: `ack_bcast_delay` / `ack_bcast_demo` moved into the
  dispatcher's loop, and their expected verdict now names the checker that must catch them
  (`CONTRACT VIOLATION C3 [cdfg_prov_delay]` / `[cdfg_prov_demo]`; the script compares
  the name, which a wrong name fails); the new `start_route` (start sent to the wrong table
  index) is rejected as an equivalence mismatch.
- Contract testbench: `+DUT=dispatch` replaces `+DUT=legacy`, and its statistics are
  identical to the wrapper's, number for number (`start=17940 ack=9875 ...`). Every
  provider module there now carries a bound checker as well; a dispatcher that acks every
  provider is caught by the one inside it (`dut_dispatch.i_bank.i_cdfg_demo`, C3).
- Coprocessor: a simulation-only check compares `cdfg_decode()` with the Phase-1 decoder on
  every job (hit through an alias, same name, `param == latency_sel`). Flipping one of its
  conditions stopped `cvxif_delay` on the real core at its first CDFG job, so it is compiled
  in and reached (the core is built without assertions, hence `if`/`$fatal`).
- Generator: also writes `cdfg_prov_bank.sv`, covered by `--check`; it rejects a table
  whose provider has no `core/cvxif_example/<provider>.sv` declaring that module. Tests
  10/10 (new: bank wiring, provider files); the configuration check still catches all
  seven package mutations (`autoisa_direct_ci_cfg.sh --mutations`).
- Full core: 5/5 tests `SUCCESS`, all 7 CSVs byte-identical, 332 unit checks; the core
  build's warning list is identical to the one before step 6.

**Evidence for step 7a** (the engine stores the CDFG id; required to change nothing
observable). Baselines were captured before the edit, in `tools/step7_baseline/`.
- Engine unit testbench: complete output, all 1,175 lines including the event trace,
  byte-identical to the baseline (and so to step 6c).
- Equivalence against the frozen Phase-1 engine: 3 seeds x 300,000 cycles, outputs and traces
  identical, same trace-line counts (87,046 / 80,653 / 85,463); 11/11 mutations rejected as
  before.
- Contract self-test: every statistics line identical.
- Timing: flop count (531), worst register path and every ratio to the multiplier unchanged
  in all three variants, so synthesis removes the field nothing reads. The engine's area
  moved by at most 0.3% and its whole-design delay by at most 1.7%: Yosys/ABC heuristics
  respond to the slightly different input netlist. The providers' rows are identical.
- Full core: 5/5 tests `SUCCESS`, all 7 CSVs byte-identical, 332 unit checks; the core was
  rebuilt and its warning list (136 lines) is identical to step 6c's.

**Evidence for step 7b** (the CDFG issue path drives the core; required to change nothing
observable).
- Full core: 5/5 tests `SUCCESS`, all 7 CSVs byte-identical, 332 unit checks; the core was
  rebuilt and its warning list is identical to step 6c's. The widened cross-check stayed
  silent in all five tests: on every issue cycle of an alias it found the same issue
  response, register-valid gating, operands, job identity, name and parameter as the
  Phase-1 decoder.
- Equivalence, contract self-test, configuration checks and timing: identical to 7a (the
  engine, providers and table are untouched).
- One-off breaks (decision 11), each run on the real core, then the file restored and checked
  against its checksum:
  - the new path reporting `register_read` 011 for delay instead of 001 stopped `cvxif_delay`
    at cycle 927, its first CDFG issue (`CDFG DECODE MISMATCH instr=000526fb opcode=DELAY
    ... resp=19 ... resp=1b`): the widened check is compiled in and reached;
  - the new path ignoring `rs_valid[0]` stopped `cvxif_delay` at cycle 1000 (`instr=0006a77b
    ... ready=0 ... ready=1`), a delay whose rs1 was still pending: the five tests do issue
    aliases while a register is not ready, and the gating comparison ran on those cycles.

**Evidence for step 7c** (the Phase-1 decode goes; required to change nothing observable).
- Full core: 5/5 tests `SUCCESS`, all 7 CSVs byte-identical, 332 unit checks; the core was
  rebuilt and its warning list is identical to step 6c's. The new check (decision 9) stayed
  silent in all five tests.
- Configuration checks, re-pointed (decision 8): 343,420 checks on 75,056 instructions, 0
  failed (before: 256,455 on 69,556; K6 now runs on every probe, and the frozen table is swept
  as well as the live one). All seven package mutations are still caught, each by the same
  rule (`--mutations`: K2, K1, K3, K4, K7, K8, K5). Generator tests 10/10.
- `cvxif_instr_pkg.sv` now differs from its pre-Phase-1 form only in the two `opcode_t`
  values; `instr_decoder.sv` is byte-identical to upstream (`211af02e5`).
- Equivalence, contract self-test and timing: identical to 7a.
- One-off break (decision 11): a twelfth `CoproInstr` entry overlapping the delay alias
  stopped `cvxif_delay` at cycle 927, its first CDFG issue (`CDFG DECODE CLAIMED TWICE
  instr=000526fb: instr_decoder opcode NOP, cdfg_decode idx=0 id=1`): the new check is
  compiled in and reached. The file was restored and checked against its checksum.

**Evidence for step 7d** (class-encoded instructions in the real core, decision 10; tests
only, no RTL change).
- Full core: 7/7 tests `SUCCESS`, the seven existing CSVs byte-identical, 332 unit checks;
  the core was rebuilt and its warning list is identical to step 6c's; the check of decision 9
  stayed silent in all seven tests. `class_events.csv` and `class_latency.csv` are new
  baseline files; a second run reproduced all nine CSVs byte for byte.
- `cvxif_cdfg_class.S`, 18 cases, `SUCCESS` after 1,356 cycles with 21 engine `ACCEPT`s:
  the first class-encoded instructions through the real core. `cus_delay_cls` for `lat_sel`
  0-7 and `cus_cdfg_demo_cls` for 0-3, every result checked; a load into rs1 just before
  `cus_delay_cls`; rs1 the pending result of an earlier class instruction; a Phase-1 alias
  and a class instruction queued together. The mean latencies in `class_latency.csv` equal
  the table's (delay 1/2/4/8/16/32/1/1, demo 3/6/12/24). Unused rs3: `cus_delay_cls` with
  `lat_sel` 5 and x1 in its rs3 field took 38 cycles right after a divide into x1, and 38
  after the same divide into t5 (each the second, warm run; both values are stored to memory
  and so appear in the commit trace). The test requires at least 32 and a difference of at
  most 4.
- `cvxif_cdfg_class_illegal.S`, `SUCCESS` after 2,316 cycles with no `ACCEPT`: ids 3-7 and
  `cus_delay_cls` with parameter bit 28 set each raise an illegal-instruction exception, with
  rd still holding its marker, `mcause == 2` and `mepc` at the instruction; six traps in
  all. Control: id 0 still reaches the ALU's `cus_add_rs3_nmadd`. Two deviations from §4.1:
  the BSP's default `handle_trap` ends the test (exit code 1337) instead of skipping the
  instruction, so the test defines its own, which records the trap count, `mcause` and
  `mepc`, skips the instruction for cause 2 and ends the test for any other cause; `mcause`
  and `mepc` are therefore checked directly. And the control uses x0 as rs3 and expects
  `~(rs1 + rs2)`, because on `cv32a65x` the ALU ignores rs3 (design doc §6 note; see the
  rs3 gating below).
- Generator tests 11/11. The new `test_class_macros_assemble` assembles both `_cls` macros
  and decodes each word against the table's `.insn` template (a deliberately wrong macro
  fails it); `test_latency_matches_measured_csv` reads `class_latency.csv` as well.
- Configuration checks (343,420 checks, 0 failed), equivalence (same trace-line counts),
  contract self-test and timing: identical to 7c. The YAML gained only a comment.
- Every CDFG instruction was accepted exactly once: in each of the seven tests the number of
  engine `ACCEPT`s equals the number of CDFG instructions in the commit trace (0, 10, 6,
  152, 8, 21, 0). An accept while the core still stalls the instruction is always followed
  by another accept of it, so equal counts also mean that no CDFG was accepted before every
  register it reads was valid, rs3 included (see the rs3 gating in the last break).
- One-off breaks (decision 11), each run on the real core, the coprocessor restored from git
  afterwards:
  - accepting every class id stopped `cvxif_cdfg_class_illegal` at case 1 (id 3 accepted
    instead of trapping; exit code 1 after 971 cycles);
  - ignoring `rs_valid[0]` on the CDFG path stopped `cvxif_cdfg_class` at case 13, the load
    into rs1 (exit code 13);
  - `register_read[2] = 1` for delay stopped `cvxif_cdfg_class` at case 18 (exit code 18):
    the run with the divide into x1 took 97 cycles against 38. The core's rs3 fault did not
    hide it. The run showed something else: the coprocessor accepted the first timed delay
    four times (cycles 1073, 1074, 1075 and, once a queue entry was free again, 1109; same
    transaction id and rd) and the second three times, so 26 `ACCEPT`s for the test's 21
    CDFG instructions. On `cv32a65x` the coprocessor does not wait for `rs_valid[2]` while
    the core does, so the core presents the stalled instruction again and the coprocessor
    takes it again: a likely cause of the Phase-1 rs3 fault, not fixed here (§6 risk 3,
    design doc §5).

**Evidence for step 8** (the gate: the Phase-1 RTL `2d1b07e68` against the Phase-2 RTL on the
real core; no RTL change). `verif/regress/autoisa_direct_ci_phase1_diff.sh`, full run: 620 s,
six core builds, `=== Phase-1 vs Phase-2 differential: PASS ===`, exit 0.
- All three targets are gated, and 21/21 pairs are identical in verdict, cycle count, the raw
  RVFI commit trace and the `[cdfg]` event lines. No difference needed a rerun.

  | Target | Pairs | Cycles, Phase 1 = Phase 2 | Compared |
  |---|---|---|---|
  | cv32a60x | 9/9 identical | `cvxif_mac` 1,104, `cvxif_delay` 1,191, `cvxif_cdfg_demo` 1,133, `correctness` 8,988, `overlap` 1,634, `cvxif_cycle_count` 9,031, `cvxif_cpi_diff` 3,619, `cvxif_add_curve` 1,322, `cvxif_frontend_probe` 1,414 | 29,316 trace lines, 788 event lines |
  | cv32a65x | 9/9 identical | 1,006, 1,098, 1,035, 8,115, 1,385, 7,254, 2,938, 1,167, 1,244 (same order) | 29,340 trace lines, 788 event lines |
  | cv64a6_imafdc_sv39_copro | 3/3 identical | `cvxif_delay` 3,984, `correctness` 14,093, `overlap` 4,424 | 21,226 trace lines, 680 event lines |

- Phase 2 only, on both 32-bit targets:
  - `cvxif_cdfg_class` passes (1,487 cycles on cv32a60x, 1,356 on cv32a65x), with 21 `ACCEPT`s
    for its 21 CDFG instructions.
  - `cvxif_cdfg_class_illegal` passes (2,423 and 2,316 cycles), with no `ACCEPT`.
- Canary: `cvxif_cdfg_class` fails on the Phase-1 model of both 32-bit targets. The first class
  instruction traps, `tohost = 1337`, after 1,143 and 1,057 cycles.
- All six models were fingerprinted. `[cdfg] ACCEPT` is in every binary, and
  `CDFG DECODE CLAIMED TWICE` is in the three Phase-2 binaries only.
- **First run at XLEN 64.** The CDFG engine and its providers had never been compiled at
  XLEN 64. They build and run on `cv64a6_imafdc_sv39_copro`, identically to Phase 1.
- **The 64-bit default builds no coprocessor.** The first full run used plain
  cv64a6_imafdc_sv39, which turned out to build no coprocessor (§4.2 correction): its three
  CUSTOM-3 tests ended with `tohost = 1337` on both versions. Its 32-bit cycle counts equal
  the ones above, number for number. The script now reports such a target "not applicable"
  before building, with exit 3.
- **rs3 gating on cv32a60x** (informational; 7d finding, left for later). On cv32a60x the
  coprocessor gets `NrRgprPorts = 3`, so its rs3 checks are live; on cv32a65x they are not.
  - The class test's unused-rs3 case took 38 and 38 cycles on both targets.
  - `cvxif_mac`, whose ALU instruction reads rs3, is identical to Phase 1.
  - In the class test, neither target accepted a CDFG twice: 21 `ACCEPT`s for 21 instructions.
  - No test issues a CDFG whose rs3 is still being written (`cdfg_demo` reads rs3, but always
    after its producer has finished), so the path where 7d's break saw repeated accepts is not
    run by any test. Step 8 neither confirms nor clears §6 risk 3. *(Corrected 2026-12-10: this
    line first said that no CDFG in the table reads rs3. The follow-ups below confirmed the
    fault with a reproducer.)*
- **Self-tests (decision 11)**, both with the final script:
  1. `late_done_delay` applied to `cdfg_prov_delay.sv`, run with `--targets cv32a65x --tests
     cvxif_delay`.
     - Result: DIFFERENT (1,098 against 1,099 cycles), target FAILED, exit 1.
     - The `[cdfg]` lines show `engine_lat=1` against `engine_lat=2`, while the commit trace
       was byte-identical. Cycles and events, not the trace, caught it.
     - The Phase-2 rerun equalled the first Phase-2 run, so the row is DIFFERENT and not
       NONDETERMINISTIC.
     - The file was restored from git with its checksum checked.
  2. A terminal-style SIGINT to the script's process group was sent while the Phase-1 RTL was
     in place and Verilator was building the derived 64-bit model.
     - The script exited with 130 after 1.3 s, with `restored 13 files, checksums match`.
     - `git status --short core/` was empty, and `core/include/hwconfig_config_pkg.sv` was
       removed again.
     - No `cva6.py`, Verilator or simulator process was left.
- The one command afterwards: all six stages pass (332 unit checks, 7/7 full-core tests
  `SUCCESS`, contract, configuration with 343,420 checks, equivalence with the trace-line counts
  unchanged since step 6, 87,046 / 80,653 / 85,463, timing), and `git status --short results/` is empty.

**Follow-ups to step 8** (2026-12-10; tests, test tooling and docs, no RTL change):
- **`autoisa_direct_ci.sh`, committed on its own.** It now matches the `*** FAILED ***`
  marker and reads only a log written by the current run (side changes below). Checked on
  sample logs: fresh SUCCESS, fresh FAILED, stale SUCCESS, no marker, missing. The one
  command was green with it.
- **`cvxif_add_nop` and `cvxif_full` ported, the `cus_add_rs3_rtype` macro fixed,
  `cvxif_s_mode` / `cvxif_u_mode` disabled** (§4.2). The gate's full run with the larger sets
  took 745 s, ended in `PASS` with exit 0, and found **26/26 pairs identical**:

  | Target | Pairs | New pairs, cycles (Phase 1 = Phase 2) | Compared |
  |---|---|---|---|
  | cv32a60x | 11/11 | `cvxif_add_nop` 1,104, `cvxif_full` 1,153 | 31,424 trace lines, 788 event lines |
  | cv32a65x | 11/11 | `cvxif_add_nop` 1,003, `cvxif_full` 1,041 | 31,454 trace lines, 788 event lines |
  | cv64a6_imafdc_sv39_copro | 4/4 | `cvxif_add_nop` 3,657 | 24,880 trace lines, 680 event lines |

  The other pairs, the class tests and the canaries gave the same cycle counts as in step 8,
  number for number.
- **rs3 fault confirmed** with the new reproducer `cvxif_cdfg_rs3_raw.S` (§6 risk 3, design doc
  §5). Run with `--targets "cv32a60x cv32a65x" --tests "cvxif_add_nop cvxif_full cvxif_cdfg_rs3_raw"`
  while it was enabled. 226 s, exit 0.
  - **cv32a60x:** `SUCCESS` after 1,876 cycles on both versions, with 17 `ACCEPT`s for 17
    CDFG instructions.
  - **cv32a65x:** `FAILED` identically on both versions (same commit trace and events),
    ended by the testbench's cycle limit at 2,000,013 cycles. The gate reports it as "both
    FAILED: pre-existing".
    - Controls (no dependency, rs1 behind the divide): correct, one `ACCEPT` each.
    - `cus_mac` with rs3 behind the divide: `0x00336633` (= rs1 x rs2, rs3 dropped) against
      `0x2ade10dd`.
    - `cus_cdfg_demo` lat 0 with rs3 behind the divide: nine `ACCEPT`s of the instruction
      in each of the two runs. `rd` = `0x0033bb66`, exactly the value computed with rs3's
      old value, against `0x0074ab66` with the divide's.
    - The core stopped committing in the second run. Cases 6-8 never ran.
- **The one command afterwards, two attempts.**
  - **First run: failed.** All seven tests showed "(no log from this run)" and the CSV step
    stopped on a missing file. The tests had run, but the two probe directories of the rs3
    investigation (`verif/sim/out_rs3_probe`, `out_rs3_macprobe`) were the newest
    `out_*/veri-testharness_sim`, so the script looked there (side changes, "known
    weakness").
  - **Rerun: green.** After moving those directories to `tools/step8/probes/`, all six
    stages passed, with the same counts as after step 8, and `git status --short results/`
    was empty.

**Cleanup after step 8** (2026-12-10; docs, test tooling and two RTL comments, no behaviour
change). It followed a review of the documents against a full rerun: the one command, the step-8
differential (26/26 identical, `summary.txt` byte-identical to the step-8 one) and
`autoisa_direct_ci_cfg.sh --mutations` (7/7, same rules in the same order).
- **Two orphan CSVs removed.** `results/autoisa_direct_ci/events.csv` and `latency.csv` were the
  converter's default outputs, committed with the first harness (`a104e4f6a`). No version of
  stage 2 ever wrote them. *Corrected:* every "all 7 CSVs byte-identical" above (steps 0-7c)
  covered the five regenerated files, and 7d's "all nine" covered seven. Without the two files
  every (CDFG, `lat_sel`) point is still measured, in `delay_` / `cdfg_` / `class_latency.csv`.
- **Stage 2 uses a fixed output directory,** `verif/sim/out_autoisa_direct_ci/` (`cva6.py -o`),
  and reads its logs and the overlap object there (the "known weakness" above). Checked with a
  decoy: an empty `verif/sim/out_zz_probe/veri-testharness_sim/`, made just before the run and
  so the newest, which the old script would have taken. The run read its own directory.
- **Corrected text:** the step-8 rs3 note (it said that no CDFG reads rs3; `cdfg_demo` does),
  the `op_b` / `op_c` comments in `cdfg_engine.sv`, the file lists in the Phase-1 results
  document and the regression scripts' headers, and run times in the setup doc.
- **Gate:** the one command green after the core rebuild (3 min 1 s): 332 unit checks; 7/7
  `SUCCESS` with unchanged cycle counts (1,006 / 1,098 / 1,035 / 8,115 / 1,385 / 1,356 / 2,316)
  and `ACCEPT` counts (0 / 10 / 6 / 152 / 8 / 21 / 0); contract; configuration (343,420
  checks); equivalence (87,046 / 80,653 / 85,463 trace lines); timing (9 pairs).
  `git status --short results/` showed only the two deletions.

**Decode-path timing** (2026-12-10; timing flow only, no RTL change). The timing README asked
for the path from `cdfg_decode()` back to the core to be checked once step 7 let the decode
decide the accept; step 7's evidence re-ran timing for the engine and the providers only.
- New report-only design `cvxif_issue_path` in `pd/cdfg_timing/cdfg_timing.py`:
  `wrappers/cvxif_copro_synth_top.sv` instantiates the real `cvxif_example_coprocessor` with the
  cv32a65x CV-X-IF types, built from `CVA6Cfg` as `core/cva6.sv` builds them, and exposes only
  `issue_ready` and `issue_resp`, so synthesis keeps only the issue path.
- Worst path into an output: 0.37 ns in all three variants, from `issue_req.instr[28]` (the
  parameter field that `cdfg_decode()` compares with each CDFG's must-be-zero bits) to
  `issue_ready`; 0.22 of the core multiplier's path in `booth_ks`.
- Report only, never checked: it is the coprocessor's share of a path that starts and ends in
  core registers, and no budget is agreed. The timing stage prints it as one `[cdfg_timing]
  info` line per variant; the 9 checked pairs and their ratios are unchanged. Step 9 repeats the
  measurement with three table entries.

**Evidence for step 9a** (generator support for the third CDFG; no table or RTL change).
Baselines were captured first, in `tools/step9_baseline/` (commit `c064d301e`): the regression
log, the unit testbench's full output with the event trace (1,175 lines, identical to the step-7
baseline apart from the `$finish` line), contract statistics, equivalence results, the check
count, the timing summary, the core build's warning list (136 lines, identical to step 7's) and
the per-test cycle and `ACCEPT` counts.
- `util/gen_cdfg_cfg.py`: expressions may call `bitlen(x)`, with exactly one positional argument;
  every other call is rejected. Zero-parameter CDFGs needed no change: the generator already
  emits `param_mask` 0 and `param_width` 0, and an `.insn` template with parameter field 0.
- `util/test_gen_cdfg_cfg.py`: `bitlen` expression cases; five new negative cases (an unknown
  function, a method, two arguments, a keyword argument, a `bitlen` latency that can be 0), so 42
  invalid tables are rejected; the existing `abs(a)` case now expects the new message.
  `test_latency_matches_measured_csv` checks only CDFGs whose latency depends on parameters
  alone (the CSVs carry the parameter field, not the operands), and needs per-`lat_sel` coverage
  only of CDFGs that have a parameter. Without this it would have failed as soon as 9c adds an
  entry without parameters.
- One-off check (`tools/step9_baseline/zero_param_lint.sh`): a table with a zero-parameter third
  entry (latency `bitlen(b) if b != 0 else 1`) generates `NbCdfg` 3, `CdfgIdxWidth` 2,
  `CDFG_IDX_VARMUL` 2, and no `[-1:0]` declaration. Verilator `-Wall` lint of that package and
  bank with the engine, dispatcher and `cdfg_decode()` gives the same result as the committed
  two-entry table: no errors, the same two existing warnings.
- Gate: `--check` unchanged; the one command green; generator tests 11/11; every count identical
  to the baseline.

**Evidence for step 9b** (the varmul provider and its contract test; not in the table, not in
the core).
- `core/cvxif_example/cdfg_prov_varmul.sv`: shift-add, one bit of `b` per cycle; `done_o =
  busy && b_q[XLEN-1:1] == 0`, `result_o = acc_q + (b_q[0] ? a_q : 0)`, so the latency is
  `max(1, bitlen(b))` and the registers stop once done is high. No counter: Verilator `-Wall`
  lint is clean at XLEN 32 and 64 apart from the unused rs3 and parameter inputs (as for
  `cdfg_prov_delay`). Added to `Flist.cdfg` and the contract script.
- Contract self-test: 5 PASS lines, 8/8 mutations; `cdfg_prov_varmul: start=14573 ack=6733
  abort(run/held/idle)=6082/1757/1206 late_ack=4190 latmin=867 lat16+=3074 hold_max=17`. The
  ref / delay / demo / dispatch lines are identical to the baseline.
- The testbench shows varmul an rs2 cut to a bit length uniform over 0..XLEN, taken from rs3's
  random bits, in combinational logic. A first version drew the length with an extra
  `$urandom_range` in the negedge driver block: Verilator then ordered that block's draws
  differently (operands after `params` and `opcode`), every other run got a new random stream,
  and mutation 1 was caught by C3 before C6. The driver block is unchanged from the baseline.
- One-off breaks, each built from a copy in the scratch directory (the repository file was not
  touched): `done_o` a cycle early (`SCOREBOARD FAIL ... latency 15, expected 16`), a cycle late
  (`done not asserted at expected latency`), the last partial product dropped (`result/status
  00000000/0, expected 1bb965ca/0`). Letting the registers keep shifting while done is held is
  not a bug and passes: once `b_q` is 0 the sum no longer changes.
- Gate: the one command green; its log identical to the baseline's apart from the two varmul
  lines and 9a's 42 negative cases; `results/` unchanged; cycle and `ACCEPT` counts identical.
  The core model was not rebuilt (its file list is unchanged), so the warning comparison moves
  to 9c.

**Evidence for step 9c** (varmul in the table and in the core; the first hardware change of
step 9).
- `config/cdfg/cdfg_table.yaml`: id 3 `varmul`, operands rs1 `a`, rs2 `b`, no parameters,
  `reference: "a * b"`, `latency: "bitlen(b) if b != 0 else 1"`, no legacy alias. Generated:
  `NbCdfg` 3, `CdfgIdxWidth` 2, `CDFG_IDX_VARMUL` 2; instr `0x0000304F`, mask `0xFE00707F`
  (all of instr[31:25] must be 0), `register_read` 011. `cus_varmul_cls` in `cvxif_macros.h`;
  the provider in `core/Flist.cva6` and `core/Flist.cva6_gate`.
- Generator tests: three assumed a two-entry table and are fixed. `test_table_values` lists
  varmul. `test_generated_file_is_current` corrupted a stale package by replacing
  `NbCdfg = 2`, which no longer occurs, so the corruption silently did nothing; it now derives
  the value from the table and asserts that the corruption applied (the bank's too). The
  negative cases' extra CDFG (`_third`, now `_extra`) had id 3 and now has id 4.
- Contract testbench: the dispatch run picks a job kind (delay / demo / varmul) from
  `opcode`'s draw and rs3's parity, combinationally; a varmul job sees the shaped rs2. One-off
  count over the 200,000 cycles: 8,879 delay, 4,442 demo, 4,511 varmul jobs started (263
  varmul jobs at latency 1, 2,333 at 16 or more). `cdfg_dispatch: start=17832 ack=9780
  abort(run/held/idle)=5482/2569/1495 late_ack=6018 latmin=3518 lat16+=2247 hold_max=19`
  (changed on purpose). The ref / delay / demo lines are identical to the baseline and the
  varmul line to 9b's (`tools/step9_baseline/contract_stats_varmul_9b.txt`).
  - Without a further fix they were not: this edit did not touch the driver block, yet
    Verilator again ordered its draws differently (the 9b symptom, mutation 1 caught by C3).
    The script now builds with `-fno-split`; with it the 9b and the 9c testbench both draw in
    the baseline's order. `-fno-reorder` alone did not help; `-O0` keeps source order but
    gives a different stream.
- Equivalence: the same trace-line counts (87,046 / 80,653 / 85,463), 12/12 mutations. The new
  `ack_bcast_varmul` is caught by `C3 [cdfg_prov_varmul]`. `start_route` (`idx_i != i`) started
  two providers at once with three entries, and `cdfg_dispatch`'s own check stopped the run
  before any mismatch; it now rotates the routing and is rejected as `EQUIV MISMATCH` again.
- `cvxif_cdfg_class_illegal.S`: rejected ids 4-7, and varmul's id with parameter bit 25 set
  (the bit the other CDFGs use for `lat_sel`); still six traps. `SUCCESS` after 2,316 cycles,
  unchanged, 0 `ACCEPT`.
- Configuration checks: 358,930 checks on 77,396 instructions, 3 CDFGs, 0 failed (was 343,420
  on 75,056); `--mutations` 7/7.
- Timing: 12 pairs, all at most 0.9. `cdfg_prov_varmul` 0.77 / 1.12 / 1.12 ns, 0.45 / 0.43 /
  0.43 of the multiplier (`b_q` -> `acc_q`); `cdfg_engine` 0.76 / 0.63 / 0.60 (was 0.78 /
  0.62 / 0.60). Issue path (report only): 0.43 ns in all variants (was 0.37), now from
  `instr[13]`, funct3[1] in the id field. Details in `pd/cdfg_timing/README.md`.
- Unit testbench: 332 checks; with the event trace, its 1,173 `[cdfg]` lines are identical to
  the baseline; only the `$finish` line moved (482 -> 489, the bind).
- Core: rebuilt with the provider (forced by a touch; the model holds `i_bank.i_varmul`); its
  warning list is identical to the baseline (136 lines), so the new file adds none. Gate: the
  one command green; `results/` unchanged; all seven tests keep their cycle and `ACCEPT`
  counts.
- Step-8 differential, run alone on the committed tree (`97e56648f`): PASS, 26/26 pairs
  identical, both canaries fail on Phase 1, and `summary.txt` is byte-identical to the run
  verified at step 8. The 64-bit target (`cv64a6_imafdc_sv39_copro`) now builds the provider
  at XLEN 64; no test there issues it (NMADD goes to the FPU on that core).

**Evidence for step 9d** (full-core tests of varmul and the data-dependent latency check).
- `verif/tests/custom/cv_xif/cvxif_cdfg_varmul.S`: 84 cases, every result checked. b = 0 and 1;
  b = 2^k for k = 1..31 (latencies 2..32); b = 2^k - 1 for k = 2..32; mixed values; rs1 and rs2
  from a load just before; rs1 and rs2 the pending result of a `cus_delay_cls`; a dependent
  delay -> varmul -> demo chain; delay, varmul and demo queued back to back. Each case is one
  `VEC*` line carrying a, b and the product written out; no `cus_varmul_cls` outside those
  macros. `SUCCESS` after 2,794 cycles; 90 `ACCEPT` (84 varmul, 4 delay, 2 demo), equal to the
  class-encoded instructions in the commit trace.
- `autoisa_direct_ci_varmul.c`: 2 directed and 165 randomized vectors against the C reference
  `a * b`. The plan said b's bit length "drawn uniformly"; instead every length 0..32 gets five
  vectors (random bits below the top one, random a), so no latency can be missed. `SUCCESS`
  after 18,339 cycles; 167 `ACCEPT`, equal to the retired instructions.
- Both tests in `testlist_cvxif.yaml`, in stage 2 (`TESTS`, now nine) and in the differential's
  `P2ONLY32`. New baseline files `varmul_events.csv` (360 rows) and `varmul_latency.csv`, the
  same byte for byte on a second run; the seven existing CSVs unchanged.
- `test_data_dependent_latency_matches_measured_csv` (generator tests: 12): pairs the i-th
  VARMUL job of `varmul_events.csv` with the i-th `VEC*` line, matching each DONE to the
  oldest open ACCEPT of its id. It checks the counts (84 = 84 = 84), every product against
  the table's `reference`, and every measured `engine_lat` against the table's `latency`:
  84 jobs, latencies 1..32, all 32 values present.
- Found on the way, fixed in `cdfg_events_to_csv.py`: the testbench prints its end-of-run
  message (`ariane_tb.cpp`, stderr) into the same log as the `[cdfg]` lines (stdout,
  block-buffered). Once a test prints more than one buffer of events, the message lands at
  the last flush point, possibly inside an event line:
  `[cdfg] DONE cyc=2610 id=3 engine_<elf> *** SUCCESS *** ...`, then `lat=4` on the next line.
  The converter dropped that `engine_lat`, and the per-job row kept the previous job's 28.
  `test_latency_matches_measured_csv` caught it as `DELAY,2,28`. The converter now joins such
  a line again: it takes the longest start that, with the next line, forms a complete event
  line, and stops with an error if a split event line cannot be joined. Three logs had a split
  (`cvxif_cdfg_varmul`, and `autoisa_direct_ci_correctness` / `autoisa_direct_ci_varmul`,
  which produce no CSV). After the fix every log gives as many events as it has `[cdfg]`
  markers, and the existing CSVs are byte-identical. The message cannot be moved at its source
  without changing `corev_apu/` or `verif/sim/`, which the differential's precondition
  covers.
- One-off breaks (decision 11): `cdfg_prov_varmul.sv` changed in the working tree,
  `cvxif_cdfg_varmul` run alone on cv32a65x into its own output directory, the provider
  restored from git and its sha256 checked against `HEAD`:
  - `stage_done` waits for `b_q == 0`, so `done` comes a cycle late for every b != 0 (b = 0
    keeps 1 cycle). The directed test still passes (`SUCCESS` after 2,861 cycles, its
    results are right), and the latency check fails at case 5 (a = 0, b = 1: measured 2,
    table 1).
  - `result_o = acc_q` drops the last partial product. The directed test fails at case 6,
    the first with a nonzero product (`FAILED`, tohost = 6, after 1,021 cycles).
- Step-8 differential, run alone on the committed tree (`0e7b4574b`): PASS, 26/26 pairs
  identical, both canaries fail on Phase 1. The two new tests run Phase-2-only on both 32-bit
  targets: cv32a60x 3,159 / 22,505 cycles, cv32a65x 2,794 / 18,339 (`cvxif_cdfg_varmul` /
  `autoisa_direct_ci_varmul`). `summary.txt` differs from the 9c run only by these four lines.

**Evidence for step 9e** (variable latency through the engine; the Phase-2 goal).
- `verif/tb/cvxif_cdfg/cdfg_tb.sv`: a task that issues by table index (`do_issue_idx`: `idx`,
  `param`, operands; the CDFG id comes from the table), a monitor of each job's latency from
  dispatch to its first `done` cycle (the trace's `engine_lat`), of kills sampled while the
  running job's `done` is high, and of the order of result transfers. Sections 1-11 and
  `do_issue` are unchanged; sections 12-17 follow them:
  - 12, varmul at latency 1 (b = 0, b = 1), 8, 12 and 32 (b = 2^31 and b = -1): result and
    latency;
  - 13, kill while running (a 32-cycle job, 5 cycles in), then a job on the same provider;
  - 14, kill in the done cycle (b = 2^15, 16 cycles): no result, and the monitor confirms the
    kill was sampled with `done` high;
  - 15, result backpressure 1/2/4/8 on a 12-cycle job: the held result stable, one transfer on
    release, the latency unchanged;
  - 16, delay (`param` 3), varmul (b = 0xABC) and demo (`param` 1) issued back to back:
    results, latencies 8/12/6, results in issue order;
  - 17, 132 randomized vectors, four for each bit length 0..32 of b, against `a * b` and
    `max(1, bitlen(b))`.
- 664 checks passed, 0 failed (332 before), in both builds (with and without
  `CDFG_EVENT_TRACE`). The output before the summary is byte-identical to the pre-9a
  baseline (the 1,169 event lines of sections 1-11), then 588 new event lines follow (148
  jobs). As in section 9, the job killed
  in its done cycle has no `DONE` line, because the engine does not trace a kill cycle.
- Phase-2 goal check: `git diff c064d301e HEAD` (the commit before 9a) of `cdfg_engine.sv`,
  `cdfg_dispatch.sv` and `cvxif_example_coprocessor.sv` is empty. Over all of step 9,
  `core/cvxif_example/` changed only by the new provider and the two generated files. The
  frozen references `cdfg_engine_phase1_ref.sv` and `cdfg_phase1_decode_ref_pkg.sv` are
  unchanged too (`git diff c064d301e HEAD` empty; neither has changed since step 7c).
- One command green (stage `[1/6]`: 664 checks); `results/` unchanged; all nine full-core
  tests keep their cycle and `ACCEPT` counts.

**Evidence for step R** (the rs3 fault fixed; plan in §4.4).
- R.1 (`767f0a8dd`): the nine guards. One command green; `results/` unchanged; the nine other
  tests keep their cycle and `ACCEPT` counts. `cvxif_cdfg_rs3_raw` passes on cv32a65x after
  1,637 cycles, with 17 `ACCEPT` for 17 CDFG instructions retired (6 delay, 11 demo). Before
  the fix, one instruction was accepted nine times. The core warning list is identical
  (136 lines). Timing: the 12 gated pairs are unchanged; the report-only issue path went from
  0.43 to 0.40 ns (`pd/cdfg_timing/README.md`).
- One-off breaks: `cvxif_cdfg_rs3_raw` on cv32a65x, the file restored from `HEAD` and its
  sha256 checked.
  - The coprocessor's CDFG guard back to `== 3`: `FAILED` at the cycle limit (2,000,013
    cycles, tohost = 2147483647), 25 `ACCEPT` for 17 instructions. That is the symptom before
    the fix.
  - The seven `copro_alu.sv` guards back to `== 3`: `FAILED`, tohost = 8, case 3 only.
  - The `instr_decoder.sv` guard back to `== 3`: still `SUCCESS`, and the commit trace and
    events are byte-identical to the fixed run. A temporary `$display` showed why. Each of
    case 3's two `cus_mac` (cold and warm run) is accepted 16 times with `rs_valid = 011`
    while the divide runs, then once with `111`, and the core keeps only the last result.
    The guard is what CV-X-IF requires (accept only once the registers read are valid), but
    no test sees it missing. A checker on the CV-X-IF issue interface would; it is a
    candidate for steps 11-12. *(Closed in step 12b: with `cvxif_issue_checker.sv` this
    break stops `cvxif_cdfg_rs3_raw` and `cvxif_add_rs3_rtype` in the one command.)*
- Step-8 differential, run alone on `767f0a8dd` against `2d1b07e68 + rs3 guard fix`
  (8 places): PASS, 28/28 pairs identical. These are the 26 from before plus
  `cvxif_cdfg_rs3_raw` on cv32a60x (1,876 cycles) and cv32a65x (1,637), so Phase 1 with the fix
  passes it too. Both canaries fail on Phase 1, and the Phase-2-only tests pass. Every existing
  test keeps its cycle count on every target, on both sides.
- Footprint, against the 9d run saved in `tools/stepR_baseline/phase1_diff_9d`:
  - cv32a60x and `cv64a6_imafdc_sv39_copro`: traces and events byte-identical, on both sides;
  - cv32a65x: exactly `cvxif_cpi_diff`, `cvxif_cycle_count`, `cvxif_full` and `cvxif_mac`
    differ, on both sides;
  - in those tests all 1,525 R4 and `MAC` results with a nonzero rs3 now equal the value with
    rs3, as on cv32a60x; before the fix, all of them were the value without rs3;
  - `cvxif_full`'s three back-to-back `ADD_RS3_R` give different values on the two targets
    from the same start: 0x666666, 0xbbbbbb, 0x1444443 on cv32a60x, and 0x666666, 0x999999,
    0x1222221 on cv32a65x after the fix. Phase 1 and Phase 2 agree on each target. Classified
    after R.2, and not an rs3 fault: upstream `copro_alu.sv` (CVXIF 1.0.0) writes this
    instruction's result to a fixed x10 (`rd_n = 5'b01010`), because its rd field names rs3.
    The core's scoreboard keeps the rd field (x12) as the destination until the result
    arrives (`scoreboard.sv:215`), so a dependent instruction close behind misses its
    dependency on x10 and takes the x10 result as rs3. Every observed value follows from
    that, as arithmetic on the traces, not from waveforms. A scratch test (outside the repo)
    confirmed on cv32a65x that the result goes to x10 even when the instructions are spaced.
    `cvxif_full.S`'s comment "result in a2", added in the step-8 follow-ups, was wrong and is
    corrected. Open: §6 risk 6. *(Fixed in R.4, below.)*
- R.4 (`e5f2e1eaa`, decision 15): `ADD_RS3_R` writes its rd field. One command green with
  eleven full-core tests; `results/` unchanged; the ten other tests keep their cycle and
  `ACCEPT` counts; the core warning list is identical (136 lines); the 12 gated timing pairs
  and the issue-path report (0.40 ns) are unchanged. `cvxif_add_rs3_rtype` passes on cv32a65x
  after 1,437 cycles, with no `ACCEPT` (it runs on the ALU path, not the engine).
- One-off break: the destination back to x10 (`rd_n = 5'b01010;`), `cvxif_add_rs3_rtype` on
  cv32a65x, the file restored from `HEAD` and its sha256 checked: `FAILED`, tohost = 62,
  cases 1-5. The first version of the test passed case 5 (rd = x0) under this break
  (tohost = 30). Its only x10 read came right after the instruction, and since the core does
  not know the instruction writes x10, that read got the old value: the hazard itself hid
  the write. Case 5 now also reads x10 a few instructions later. This was changed before the
  R.4 commit was final, and the one command was rerun on it.
- Differential, alone, on `e5f2e1eaa`, against `2d1b07e68 + step-R fixes` (8 guards and 1
  destination, `--ref-patch step-r`): PASS, 31/31 pairs identical. These are the 28 from
  step R plus `cvxif_add_rs3_rtype` on cv32a60x (1,585 cycles), cv32a65x (1,437) and the
  64-bit target (4,390). The test is in `PAIRS64` too, which the R.4 plan did not say: it is
  CUSTOM-3 and uses only registers, so it builds and is offloaded there. Every existing test
  keeps its cycle count on every target, on both sides; the canary `cvxif_cdfg_class` fails
  on Phase 1 on both 32-bit targets; the Phase-2-only tests pass.
- Footprint, against the step-R run saved in `tools/stepR_baseline/phase1_diff_R`:
  - only `cvxif_full` differs, on cv32a60x and cv32a65x, on both sides, with its cycle counts
    unchanged. Its three `ADD_RS3_R` now write x12 (a2, the rd field): 0x666666, 0x999999,
    0xcccccc on both targets. Before, they wrote x10: 0x666666, 0xbbbbbb, 0x1444443 on
    cv32a60x and 0x666666, 0x999999, 0x1222221 on cv32a65x;
  - the 64-bit target: traces and events byte-identical;
  - in `cvxif_add_rs3_rtype`, all 14 `ADD_RS3_R` commits write the rd field, on every target
    and side (the two with rd = x0 write nothing).

  This run is saved in `tools/stepR_baseline/phase1_diff_R4` (git-ignored).

**Evidence for step 10a** (the trace fields; required to change no report and no hardware).
- The one command green. `results/` byte-identical, and all 9 CSVs rewritten during the run
  (mtime). The 11 full-core tests keep their cycle and `ACCEPT` counts; the core warning list
  is identical (136 lines).
- Equivalence: the 3 seeds identical with the same line counts (87,046 / 80,653 / 85,463),
  `check` clean on each (27,425 / 24,436 / 27,558 jobs). 15/15 mutations. Deviation from §4.5:
  the planned mutation "RESULT's `cdfg_id` read from `eng_q`" survived, and it is not a fault.
  The engine slot takes no new job while the result buffer is full (`eng_take_run` needs
  `bbuf_free`), so at every RESULT the slot still holds the same job. It was replaced by
  `cdfg_id_buf_copy`, which drops the result buffer's copy of `cdfg_id`. The other two,
  `seq_stuck` and `seq_run_copy`, were caught as planned.
- No hardware change: the 12 gated timing lines and the issue-path report are identical. The
  engine synthesizes to 630 flops and 8,938.664 µm² (`booth_ks`), as before, with its
  registers at their old widths (queue entries 115 bits, engine slot 13, result buffer 46).
- Unit testbench built with the trace (one-off): 664 checks, and `check` clean on its 1,757
  event lines (443 jobs, with kills, the done-cycle race and backpressure). 1,757 is the
  line count recorded at 9e (1,169 + 588).
- Targeted differential (one-off, before the full run in 10c): `--targets cv32a65x --tests
  "autoisa_direct_ci_correctness cvxif_cdfg_demo cvxif_full"`: PASS, 3/3 identical; `check`
  clean on the Phase-2 side. The end-of-run message cut a RESULT line on the Phase-1 side
  and an ACCEPT line on the Phase-2 side of `autoisa_direct_ci_correctness`; rejoined, both
  have the same 608 lines. Without the rejoin this pair would have differed on format
  alone.
- One-off break: `check`'s rule 1 inverted (every complete line reported as incomplete),
  then `autoisa_direct_ci.sh` alone, the converter restored from `HEAD` and its sha256
  checked. Stage 2 exits 1, each of the four reports stops with "trace check failed ...;
  nothing written", and the 8 event and latency CSVs are not rewritten (only `overlap.csv`,
  which does not use the trace).
- Also in 10a, earlier than §4.5 planned: `cdfg_events_to_csv.py events` runs `check`
  (with the full-core rules) before it writes, so stage 2 already checks the four latency
  tests' traces. Its output does not change. Stage 2 also fails now if `overlap.csv` cannot
  be made; before, a missing object file was skipped.

**Evidence for step 10b** (the report format; the one intended `results/` change, decision 16).
- The one command green, twice. Exactly the 8 event and latency CSVs change; `overlap.csv` is
  byte-identical. The second run reproduces all 9 CSVs byte for byte. The 11 full-core tests
  keep their cycle and `ACCEPT` counts (no RTL change).
- Against 10a's CSVs (`git show HEAD:`), per report:
  - the new `*_events.csv` without their last two columns are byte-identical;
  - one per-job row per `ACCEPT`, in `job_seq` order: 10 delay (was 6), 6 demo (was 5), 21
    class (was 8), 90 varmul (was 8). Every old per-job row appears unchanged in the first six
    columns; `cus_delay` lat 1 and lat 2, which had no per-job row, now have one each;
  - the `#` aggregate lines are byte-identical.
- Generator tests 12/12. `test_latency_matches_measured_csv` checks 70 measured rows (51
  before: the jobs that were overwritten). `test_data_dependent_latency_matches_measured_csv`
  pairs by `job_seq` and still finds 84 varmul jobs, latencies 1..32.
- The converter raises on a line it cannot rejoin only when the line is an event line
  (`[cdfg...`), so an unexpected line elsewhere cannot fail the differential. In the stage-2
  and differential logs the only other lines starting with `[` are build output, before the
  simulation.

**Evidence for step 10c** (the differential and the footprint; documents).
- The differential, alone, on `e9660a494`: PASS, 31/31 pairs identical; the Phase-2-only
  tests pass and the canary fails on Phase 1 on both 32-bit targets. `check` passes on all 39
  Phase-2 logs. Its summary (every verdict and cycle count) is identical to the R.4 run's.
- Footprint against the R.4 run (`tools/stepR_baseline/phase1_diff_R4`), with no extra run:
  on every target and side, the commit traces are byte-identical and the events have the same
  line count and lines. The exceptions are the 9 lines the end-of-run message cut in the R.4
  run (1 per Phase-1 side, 2, 3 and 1 on the Phase-2 sides); in each, the part before the cut
  is a prefix of the rejoined line. Step 10 changed no behaviour on any target.
- This run is saved in `tools/step10_baseline/phase1_diff_10c` (git-ignored), for later
  footprints in the new format.
- Documents: CLAUDE.md (the baseline changed once in 10b; the equivalence stage and the
  differential strip the two fields), the SETUP stage table (job rows, fifteen mutations, the
  new seed line, what now fails stage 2), the Phase-1 results document (a dated correction:
  the per-job rows had lost jobs with a reused id; the values that were there, the `#` means
  and §1.2 hold), §4.5 (the replaced mutation), §4 row 10, §9. The Phase-1 tutorial, the spec,
  is not changed: its recommended CSV has a `subgraph_id` column, which `cdfg_id` corresponds
  to. The design doc has no trace section, and the contract doc's rule that neither field
  crosses the provider boundary still holds.

**Evidence for step 11** (the unit testbench for every CDFG; plan in §4.6, decisions 18-20).
Common to every sub-step 11a-11d, against `tools/step11_baseline/` (git-ignored, taken at
`7cfa88c6c`): the one command green (4 min 33 s, 3 min 41 s, 4 min 38 s, 4 min 33 s);
`results/` unchanged; the 11 full-core tests keep their cycle and `ACCEPT` counts; the contract
statistics lines, the equivalence line counts (87,046 / 80,653 / 85,463), the 23 mutation
lines and the timing lines identical. Decision 20's guard: the testbench built with
`CDFG_EVENT_TRACE` prints its first 1,757 event lines (443 jobs, sections 1-17) byte-identical
to the baseline, and, from 11c on, the subtotal `[cdfg_tb] sections 1-17: 664 checks passed,
0 FAILED`. A scan of `cdfg_tb.sv` finds every monitor variable assigned only inside its own
`always_ff` (it ignores string literals since 11d).
- **11a** (`c93547296`, no behaviour change). `seen`, `seen_data`, `transfer_count` and
  `meas_lat` lose their second writer in the `initial` block (§4 row 11): each monitor clears
  its arrays at reset (whole arrays; Verilator 5.008 rejects non-blocking array writes inside
  a `for` loop) and per job when the engine captures it. `clear_seen()` and its 12 calls go.
  `result_ready` is one continuous assignment with an optional pseudo-random source; `id_t`
  is 12 bits and a wrap stops the run. Output byte-identical, including the summary (664
  checks); the scan fails on the previous file. One-off: `id_t` at 8 bits stops the run with
  "job ids wrapped".
- **11b** (`a437a5330`, decisions 18 and 19). `gen_cdfg_cfg.py` translates each `reference`
  and `latency` into SystemVerilog (`sv_expr`) and writes `cdfg_ref_pkg.sv`:
  `cdfg_ref_result` / `cdfg_ref_latency(idx, rs1, rs2, rs3, param, xlen)` and the legal
  parameter-field values (`cdfg_nb_param_vals`, `cdfg_param_val`). Decision 19 was amended
  the same day: latency modulo 2^XLEN, like the reference, not modulo 2^64; the validator
  requires 1..65535 cycles at XLEN 32 and 64 (new negative case `lat_sel - 1`, 43 invalid
  tables). `test_ref_pkg_matches_eval` compares the package, built in Verilator, with
  `eval_expr` on 34,464 vectors (7,232 from the table, 27,232 from 46 synthetic expressions);
  13 generator tests in about 5 s; `--check` covers the new file; `cfg.sh --mutations` 7/7.
  One-off breaks, generator restored by sha256: unary `-` and `~` without their wrap, and
  `bitlen` ignoring bit 63; each fails the new test.
- **11c** (`fa3338822`). Section 18, for every table index, with no per-CDFG code: functional
  (every legal parameter value × the corner operands 0, 1, all-ones and the top bit on the
  registers the CDFG reads; 32, 256 and 16 jobs), kill queued / running / in the done cycle
  (shortest and longest job) / buffered, each confirmed by the kill-state monitor and followed
  by a job on the same provider, backpressure 1/2/4/8, queue-full, commit gate, 100
  randomized jobs. 2,123 checks; kills queued/running/done/buffered 1/1/2/1 per CDFG (3/3/6/3,
  N/A 0); latencies DELAY 1..32, CDFG_DEMO 3..24, VARMUL 1..32. A done job held in the engine
  slot is counted (`n_done_held`) and checked to be 0 (note 5 below). Traced: `check` clean on
  4,374 lines (1,107 jobs). One-off breaks, each failing the new testbench and passing the 11b
  one, so sections 1-17 miss them: `cdfg_prov_demo` ignoring `abort_i` (`CONTRACT VIOLATION
  C4` in the demo matrix); `cdfg_prov_delay` one cycle late at `lat_sel` 0 (25 failures,
  `engine_lat 2, expected 1`, and the done-cycle kill finds the job still running).
- **11d** (`ab1c88a1b`). Section 19, every ordered pair of indices back to back (9); section
  20, a 300-job mixed stream (DELAY 101, CDFG_DEMO 114, VARMUL 85) with `result_ready` low
  about a quarter of the cycles; result, latency and transfer order of every job checked;
  the issue and drain loops are bounded, so a stuck queue fails the checks. 3,069 checks.
  Two deviations from §4.6:
  - Gaps. With 0-3 idle cycles only, the queue stayed full and a job never arrived in the
    cycle the head left (0 of 300). One gap in eight is now 32-95 cycles followed by two jobs
    in consecutive cycles: a coverage monitor counts that case 28 times (0 in sections 1-19),
    and 103 cycles with a result held.
  - The break. Routing `p_ack` by `idx_i` also fails single jobs in sections 1-17 (with the
    queue empty `idx_i` is a stale index), so it shows nothing about pairs. Used instead: the
    engine's push tests `q0_q` instead of `q0_d`, so a job arriving as the head leaves lands
    behind an empty head and the queue stops. The new testbench fails (4 of 300 jobs taken),
    the 11c one passes; engine restored by sha256.
  Traced: `check` clean on 5,646 lines (1,425 jobs).
- **11e** (documents): §0, §4 rows 11-12 and the hand-edit list below the §4 table, §9, the
  notes in §4.6; CLAUDE.md, the SETUP stage table, the design doc §7, the comment headers of
  the one command and the unit script. The one command green (3 min 56 s), `results/`
  unchanged. The contract doc needs no change: it names the unit testbench only for the
  checker it binds.

**Evidence for step 12** (contract checks for every index; the CV-X-IF issue checker; plan in
§4.6, decisions 18 and 21).
- **12a** (`a9e2587bd`). The contract testbench's dispatch run draws each job's table index
  uniformly over the table, a legal parameter value and operands with bit length uniform
  over 0..XLEN; the model is `cdfg_ref_pkg`, status 0 (a CDFG with a status stops the run).
  The dispatcher has the engine's widths (7-bit parameter field). `+IDX=n` restricts the run
  to one index; the script runs one 50,000-cycle `+IDX` run per table entry. Gate: 8 PASS
  lines (5 + 3), 8/8 mutations; the ref, delay, demo and varmul statistics lines identical to
  the step-11 baseline; the dispatch line changes, as expected. Per index in the full run
  (DELAY / CDFG_DEMO / VARMUL): aborts while running 1,146 / 1,799 / 2,437, while held
  1,027 / 889 / 687, late acks 2,387 / 2,064 / 1,691, latencies 1..32 (6 distinct), 3..24
  (4), 1..32 (32). One-off break, provider restored by sha256: `cdfg_prov_demo` wrong at
  `lat_sel` 3 fails the demo `+IDX` run against the generated model ("job of idx 1
  CDFG_DEMO"), and the full dispatch and standalone demo runs; the delay and varmul `+IDX`
  runs pass. The one command green (3 min 39 s), `results/` unchanged, everything else
  identical. Three deviations from §4.6:
  - the table size comes from the built testbench (`+NB_CDFG`), not from `gen_cdfg_cfg.py`,
    so it always matches the build;
  - the dispatch line drops `latmin` / `lat16+` and their floors, which assumed today's
    table; per-index floors (starts, acks, late acks, aborts while held, aborts while
    running where a job ran 2+ cycles) replace them, and the latencies are reported, not
    gated (unit-testbench section 18 checks them);
  - the choices come from a hash of a cycle counter and one random bit per cycle, not from a
    new `$urandom`. That bit is the old job-kind draw, renamed `dx_coin`. It must be read:
    in the first build it was not, Verilator dropped the draw, and all four other statistics
    lines changed.
- **12b** (`4867d4bc2`, decision 21). `core/cvxif_example/cvxif_issue_checker.sv`, the whole
  file inside `` `ifdef CVXIF_ISSUE_CHECK ``, is bound to `cvxif_example_coprocessor` (which
  does not change). In a cycle with `issue_valid && issue_ready && issue_resp.accept`, every
  register in `register_read` must have its `rs_valid` bit, else `$fatal` "CVXIF ISSUE
  VIOLATION", written to the test's `.log.iss` (stage 2 shows "(no marker)").
  `autoisa_direct_ci.sh` and the differential build with
  `+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK` (one `+define+`: `verif/sim/Makefile` strips
  every `+define+` from `isscomp_opts`). Two deviations from §4.6:
  - `core/Flist.cva6` lists the file. Nothing uses the Makefile's `copro_src` glob; the
    Verilator build reads `Flist.cva6`. `Flist.cva6_gate` is unchanged (a checker, not a
    provider). `pd/synth` and spyglass also read `Flist.cva6` and see an empty file.
  - The width comes from `$bits(cvxif_resp_o.issue_resp.register_read)` in the bind:
    Verilator 5.008 does not resolve the coprocessor's type parameter `readregflags_t` inside
    a bind (a standalone test, before the real file).
  Gate: the instance is in the generated model and silent; the one command green (3 min
  57 s), 11/11 `SUCCESS` with unchanged cycles and `ACCEPT` counts, `results/` unchanged, the
  core warning list identical (136 lines), timing, equivalence, unit testbench and 23 mutation
  lines identical. One-off breaks on cv32a65x, run directly with `cva6.py`, each file restored
  by sha256 (the bracketed number is the testharness's time counter, the one its "after N
  cycles" prints):
  - the `instr_decoder.sv` rs3 guard back to `== 3`, the step-R gap: `cvxif_add_rs3_rtype`
    stops at [1218] (`instr 0x08f7187b ... register_read=111, rs_valid=011`), and
    `cvxif_cdfg_rs3_raw` at [991] (`instr 0x60b516c3`, the case 3 accepts step R saw); both
    are in the one command. Without the define, `cvxif_add_rs3_rtype` passes under the same
    break (1,437 cycles, as before). §4.6 expected `cvxif_full` to fail; it still passes
    with the checker, because its rs3 instructions never issue with rs3 pending;
  - the coprocessor's CDFG rs3 guard back to `== 3`: `cvxif_cdfg_rs3_raw` stops at the
    checker at [1186] (`instr 0x60b526c3`) instead of at the cycle limit (`FAILED` after
    2,000,013 cycles without the define).
  Differential, alone, on `4867d4bc2`: PASS, 31/31; its summary is byte-identical to step
  10c's, and so are all commit traces and event files on every target and side; no violation
  in any log; the define reached every build on both sides (the Phase-1 side has no checker
  file). Saved in `tools/step12_baseline/` (git-ignored), with the probe runs.
- **12c** (documents): §0, the step-R evidence (gap closed), the RTL state, note 2 below, §4
  row 12, the hand-edit list, §4.6, decision 21, §9; CLAUDE.md, the SETUP stage table and
  troubleshooting, the design doc §5 and §8, the contract doc §6.

**Evidence for step 13** (generator v1; plan in §4.7, decisions 22-23). Baselines in
`tools/step13_baseline/`, run logs in `tools/step13_runs/` (both git-ignored).
- **13.0** (`e0da05b51`). §4.7, decisions 22-24, the CLAUDE.md rs3 sentence. Baselines taken
  with the one command green (4 min 20 s): its log, the unit output and event trace, the
  contract and equivalence lines, the timing summary, per-test cycles and `ACCEPT` counts
  (with a compare script), the generator-test notes, and the `.text` bytes of the 11 linked
  full-core tests and of every `cv_xif/*.S` assembled alone for rv32 and rv64 (57 lines; the
  8 upstream tests that use the undefined `load_rs` macro stay "does not assemble").
- **13a** (`4deff3fb2`). `cvxif_cdfg_macros.h`: the `<mnemonic>_cls` macros made from the
  `--list` templates, `CDFG_FREE_IDS` and `CDFG_NB_FREE_IDS`. `cvxif_macros.h` includes it;
  `cvxif_cdfg_class_illegal.S` rejects every free id with `.irp`. New `test_packed_params`:
  a synthetic table with two more CDFGs whose parameters sit above bit 0 (id 4, two operands,
  parameters at lsb 0 and 2; id 5, three operands, two 1-bit parameters in funct2): 33 macro
  instructions assembled and field-checked, 5,302 reference vectors in Verilator. 14 generator
  tests. Gate: text bytes 57/57 identical (this covers the `.irp` rewrite); the one command
  green (3 min 40 s), counts and CSVs unchanged, unit, contract, equivalence and timing output
  identical; `--list` output identical. One-off break, the template packing a parameter at
  `lsb + 1`: `test_packed_params` fails (the assembler rejects id 5's funct2; 12 of id 4's 16
  words fail the field check, the 4 with the parameter 0 cannot differ), while the older
  assembler tests and `--check` pass, so the new test adds coverage.
- **13b** (`a83789921`, decision 22). `c_expr()` and `cvxif_cdfg_ref.h`; the full-core test
  `autoisa_direct_ci_table.c`: 408 jobs (96 `delay`, 288 `cdfg_demo`, 24 `varmul`), `SUCCESS`
  in 120,651 cycles on cv32a65x, no issue-checker violation. `test_c_ref_matches_eval`
  compiles the header with the host `cc` (`-Wall -Wextra -Werror`) at XLEN 32 and 64 and
  compares it with `eval_expr` on the 34,464 vectors of `test_ref_pkg_matches_eval` (whose
  note did not change); it also assembles the 13 `cdfg_exec()` encodings and compiles the
  header with the RISC-V gcc for rv32 and rv64. 15 generator tests. Gate: the one command
  green (3 min 46 s), 12/12, the other 11 tests' cycles and `ACCEPT` counts unchanged, CSVs
  unchanged, the other stages identical; text bytes identical plus the new test's line.
  One-off breaks:
  - `c_expr` emitting a plain `<<`: caught, but by `-Werror` and the stale-file check rather
    than by the value comparison. A second variant compiles cleanly, `cdfg_shl()` giving 0
    only above `CDFG_XLEN` instead of from it: `test_c_ref_matches_eval` fails on values
    (`C MISMATCH xlen 32 ... got 1 want 0`);
  - `cdfg_prov_demo` wrong at `lat_sel` 3: `autoisa_direct_ci_table` FAILED through the core
    with tohost 172 = 100 + 72, every `cdfg_demo` job at `lat_sel` 3. Restored by sha256.
- **13c** (`d1874a891`, decision 23). `cdfg_prov_binds.svh`; marked provider blocks in the
  three file lists; `--providers`; the contract and equivalence scripts' file lists and the
  `ack_bcast` mutations made from it; one `SHORT` rule. Gate: the file lists' diff shows only
  the marker lines (and `Flist.cdfg`'s include path); the generated binds equal each
  testbench's old bind block byte for byte; contract and equivalence output identical to the
  baseline (the generated mutation list is byte-identical to the old one); unit output and
  event trace identical (5,646 lines); timing figures identical, `demo.` now reads
  `cdfg_demo.`; the one command green (4 min 40 s, core rebuilt), 12/12, CSVs unchanged; text
  bytes unchanged. One-off break, the generated `ack_bcast` lines expecting C4: all three
  FAILED and the script exits 1 (the mutation loop reads a here-string, so its `rc` reaches
  the end; a pipe would have lost it). Differential, alone, on `d1874a891`: PASS, 31/31; its
  summary differs from step 10c's only by the new test (`autoisa_direct_ci_table`, Phase 2
  only: 144,467 cycles on cv32a60x, 120,651 on cv32a65x). Deviations from §4.7:
  - the `ack_bcast` mutation is named after the provider without `cdfg_prov_` (plus
    `_<index>` if two entries share one), not after the CDFG: `cdfg_demo`'s stays
    `ack_bcast_demo`, which keeps the output byte-identical;
  - Verilator 5.008 does not find an include next to the including file: `Flist.cdfg` gets
    `+incdir+verif/tb/cvxif_cdfg` (in place of a `-I` in `run.sh`), the two scripts `-I`;
  - the contract and equivalence scripts now need PyYAML (the venv), as stages 4 and 6 did;
  - beyond §4.7, the generator tests cover a doubled and a swapped marker, a write run that
    restores stale blocks, a file list without markers left unchanged (exit 1), a provider
    shared by two entries (one bind, one file-list line, two bank instances) and the
    `--providers` output. The generator never creates a file list.
- **13d** (documents): §0, this evidence, the RTL state, notes 1-2 below, §4 row 13, the
  hand-edit list, §4.7; CLAUDE.md; SETUP (stage table, requirements, three troubleshooting
  rows); the design doc §8; the contract doc §6 and §7 (the binds are described in §6); the
  timing README (short names).
- **Found while writing 13d, open for step 14.** `test_latency_matches_measured_csv` handles
  one parameter: it asserts `len(params) <= 1` for every CSV row of a CDFG, reads the CSV's
  `lat` column as that parameter, and requires a measured row for every value of the first
  parameter. Step 14's throw-away entry `addsh` has two parameters, so as the test stands it
  would fail. To be settled when step 14 starts. *Resolved in step 14.0.*

**Evidence for step 14.0** (the latency tests for several parameters; test-only, added
2026-12-11 after 13d). The `[cdfg] ACCEPT` line prints the whole parameter field (`lat=`, the
`cdfg_param` the engine passes to the provider), and `cdfg_events_to_csv.py` writes it to the
`lat` column, so no trace, converter or CSV change was needed. Nothing else in `util/`,
`verif/regress/`, the `cv_xif` Python helpers or `pd/cdfg_timing/` assumed one parameter.
- `util/test_gen_cdfg_cfg.py`: `_param_env()` reads each parameter from its bits of the field
  and rejects bits outside the parameters and values outside a parameter's list.
  `test_latency_matches_measured_csv` (now `_check_latency_csvs()`) uses it and requires a
  measurement of every combination of the values of the parameters the latency expression
  names (before: every value of the first parameter, and at most one parameter).
  `test_data_dependent_latency_matches_measured_csv` (now `_check_data_dependent()`) adds the
  parameters, from the ACCEPT row's `lat`, to the operands of the VEC lines (before: operands
  only, so a data-dependent CDFG with parameters could not be checked).
- Their notes are unchanged (70 measured rows, 12 points; varmul 84 jobs, latencies 1..32).
  `test_packed_params` runs both on synthetic measurements: a latency CSV with every
  combination of `extra` (`sh`, `md`, both named by its latency: 16 points) and `extra3`
  (`u`, `v`, latency names `v`: 2 points), 20 rows, plus rejections of a missing combination,
  a wrong latency, an illegal `md` and a stray bit; and 24 jobs of a data-dependent CDFG with
  two parameters (`1 + bitlen(b) + k`, `k` at lsb 1) from a VEC file and an events CSV, plus
  the rejection of a job recorded with the wrong `k`. 15 generator tests.
- One-off breaks, file restored by sha256: the reader ignoring a parameter's `lsb` fails
  `test_packed_params` on the stray-bit check ("parameter field 0x4 has bits outside extra's
  parameters") while both real-CSV tests pass; with that check and the legal-value check also
  removed, it fails on the latency comparison (field 4, `md` = 1, measured 2, read as `md` = 4:
  5).

**State of the RTL.** Changed: `core/cvxif_example/cdfg_engine.sv` (lifecycle only since
step 3; since step 6 the queue holds the table index and parameter field instead of the
Phase-1 opcode and `lat_sel`, and it imports `cdfg_cfg_pkg` only; since step 7a it also holds
the CDFG id; since step 10a the event trace numbers each job and prints its `cdfg_id`,
with trace-only fields that a build without `CDFG_EVENT_TRACE` does not have),
`core/cvxif_example/cvxif_example_coprocessor.sv` (since step 7b it answers every
`cdfg_decode()` hit from the table and builds the engine's job from the request, decision 7;
since 7c a simulation-only check stops the run if `instr_decoder` also claims such an
instruction, decision 9; step R: it waits for rs3 whenever `NrRgprPorts >= 3`),
`include/cvxif_instr_pkg.sv` (7c: the `DELAY` / `CDFG_DEMO` entries are gone, their `opcode_t`
values stay), `instr_decoder.sv` (7c: back to the upstream file; step R: its rs3 guard),
`copro_alu.sv` (step R: its seven rs3 guards; R.4: `ADD_RS3_R` writes its rd field),
new `cdfg_prov_delay.sv`, `cdfg_prov_demo.sv`, `cdfg_prov_varmul.sv` (step 9),
`cdfg_dispatch.sv` and the generated `cdfg_prov_bank.sv`, the file lists (which now also
carry `include/cdfg_cfg_pkg.sv`, and since step 13c their provider lines between generated
`BEGIN` / `END CDFG providers` markers), and, simulation only, `cvxif_issue_checker.sv` (step 12b:
empty unless `CVXIF_ISSUE_CHECK` is defined; listed in `core/Flist.cva6` only).
`cdfg_prov_legacy.sv` is deleted. Unchanged: all core files.

**Deviation from the step-3 row (and from the letter of decision 6).** `cdfg_id` and `job_seq`
are *not* in the job record. Since step 6 the engine receives `cdfg_id` as a port, but only the
`ACCEPT` trace reads it, in the cycle the job arrives; storing it in the queue would be dead
state until step 10 prints it in `DISPAT` / `DONE` / `RESULT`, and nothing prints `job_seq`
before then either. The queue entry carries the table index `cdfg_idx` and the parameter field
`cdfg_param`, which the engine passes to the dispatcher untouched. **Decided 2026-12-09:** the
id goes into the queue entry after all, as decision 6 says (step 7a), so this deviation ends
there for `cdfg_id`. `job_seq` stays deferred to step 10. *Done in step 7a:* the queue entry
holds `cdfg_id`; no logic reads it yet.

Side changes so far:
- Local tool environment (venv, Verilator 5.008, Spike, local Boost): [`AUTOISA_DIRECT_CI_SETUP.md`](./AUTOISA_DIRECT_CI_SETUP.md).
- `verif/tb/cvxif_cdfg/obj_dir/` (committed Verilator output with another machine's paths) removed from git and git-ignored; `run.sh` builds in `tools/cdfg_tb_obj`.
- `verif/regress/run_autoisa_direct_ci_all.sh` now has six stages: engine unit testbench, full-core tests + CSV reports, provider contract self-test, CDFG configuration checks, engine equivalence, CDFG timing check.
- Open-source timing flow, `pd/cdfg_timing/` (2026-12-09): Yosys + the Nangate45 library compare every provider in the table, and the engine with all of them, against the core's one-cycle multiplier. Results, method and limits are in `pd/cdfg_timing/README.md`; tools in `AUTOISA_DIRECT_CI_SETUP.md` §4.7. Stage `[6/6]` (`verif/regress/autoisa_direct_ci_timing.sh`) fails if any of them has a worst register path above 0.9 of the multiplier's, in any of the three synthesis variants. Today's worst is 0.78 (`cdfg_prov_demo`, its multiply; the engine with three providers is at 0.76). The verdict assumes the chip's synthesis does not retime; see the README's Limits.
- `cva6_UROP/` (a Python venv committed in `34ccd8293`, with another machine's paths, unused) removed from git; `/.venv/` added to `.gitignore`.
- `verif/regress/autoisa_direct_ci_phase1_diff.sh` (step 8, 2026-12-10): Phase-1 RTL against the working tree on three targets, every buildable CV-X-IF test; not part of the one command (six core builds, about 12-14 minutes). Rerun it before a change that is meant to keep behaviour, wherever the one command's seven tests on cv32a65x are not enough (another target, the bench tests). Its precondition refuses to run once anything outside `core/cvxif_example/` and the file lists differs from `2d1b07e68`; from then on it needs a `--ref` that differs from the tree only there, or it is retired.
- Follow-ups to step 8 (2026-12-10):
  - **`autoisa_direct_ci.sh` (stage 2 of the one command).** It now matches the testbench's
    `*** FAILED ***` marker; the old pattern never did, so a failure showed "(no marker)". It
    also reads only a log written by the current run: a test that failed to build left the
    same day's earlier log in place, and its SUCCESS would have counted.
    *Known weakness, fixed in the cleanup after step 8 (below):* the script took the most recently modified
    `verif/sim/out_*/veri-testharness_sim` as its output directory. A directory's mtime
    changes only when files are added or removed, so rewritten logs leave the dated
    directory looking old. Any manual `cva6.py -o out_<name>` run made later the same day
    becomes "newest", and the one command then reads the wrong place. Since this fix that
    shows as "(no log from this run)" for every test; before it, as "(no marker)". It
    happened once (2026-12-10) with two probe directories of the rs3 investigation, which
    were then moved to `tools/step8/probes/`. The step-8 script's
    `out_phase1_diff/<target>.<version>/` is one level deeper and does not match. The fix
    passes a fixed `-o out_autoisa_direct_ci` to `cva6.py`.
  - **Tests and testlist.** `cvxif_add_nop` / `cvxif_full` are ported to the lower-case
    macros and `cus_add_rs3_rtype` is fixed (§4.2). `cvxif_s_mode` / `cvxif_u_mode` are
    disabled. The rs3 reproducer `cvxif_cdfg_rs3_raw.S` is added, disabled (§6 risk 3).
- The regression command's banner no longer says Phase 1 (2026-12-09): it ends with `ALL AUTOISA DIRECT-CI VERIFICATION PASSED`, since it runs the Phase-2 stages too.
- **CSV baseline changed once (decision 5).** `cvxif_delay.S` gained cases 7-9 (`lat_sel` 5/6/7), so `delay_events.csv` and `delay_latency.csv` were regenerated. The other five CSVs are unchanged. For the seven earlier jobs, the per-job intervals are unchanged (queue wait, `engine_lat`, end-to-end), and so are ids and `rd`. Their absolute cycle numbers did change, because the binary layout changed: everything after `main` moved by 52 bytes, and so did the branch targets inside `main`. The first job starts 17 cycles later; `_start` jumps to `_init`, which is linked after `main` and runs before it. Two gaps between cases grew, by 9 and 2 cycles, which is scalar fetch/issue timing, not engine timing. The per-job rows of `delay_latency.csv` changed as well: that section is keyed by transaction id, which the core reuses, so new jobs replace older rows (plan step 10). The committed CSVs are the baseline from here on; a second run reproduced all seven byte for byte.

Steps 0-1 landed in commits `2d1b07e68` and `9dc08eacb`.

Gates and notes for the next steps:
1. **Equivalence stays on while the Phase-1 operations keep their timing** (it was planned "through step 8", then "until step 9 retires the reference"; steps 8 and 9 left it as it was). Step 7 had to keep `autoisa_direct_ci_equiv.sh` green; it compares against `verif/tb/cvxif_cdfg/cdfg_engine_phase1_ref.sv`, a frozen copy of the Phase-1 engine that must not be edited. Its fifteen mutations (eleven until step 9c added `ack_bcast_varmul`, twelve until step 10a added three trace mutations) name source lines of the engine, `cdfg_dispatch.sv`, `cdfg_prov_delay.sv` and `cdfg_prov_demo.sv`; when those lines move, move the mutations with them rather than dropping them. A mutation must also stay valid as the table grows: `start_route` was `idx_i != i`, which from three entries on starts two providers at once and is stopped by `cdfg_dispatch`'s own check; since 9c it rotates the routing. An expected contract violation may name the checker that must catch it (`... C3 [cdfg_prov_demo]`). The script builds the RTL from its `RTL=(...)` list (*since step 13c made from `gen_cdfg_cfg.py --providers`, which also gives one `ack_bcast_<provider>` mutation per table entry; nothing to add by hand*). The equivalence and unit testbenches convert their Phase-1 stimulus (opcode, `lat_sel`) into `{idx, id, param}` themselves; `param` is `lat_sel` zero-extended and must not be masked, because the equivalence testbench drives `CDFG_DEMO` with `lat_sel` 4-7 and its coverage floors require those jobs. Retire the reference when behaviour is changed on purpose (step 9 added an instruction and kept it: the equivalence testbench only issues the two Phase-1 operations, so it can stay as long as their timing is meant to hold; step 10 changes the trace format, see §4 row 10).
2. **Every new provider** (done this way for `delay` and `demo` in steps 4/5) needs a table entry in `config/cdfg/cdfg_table.yaml` (the generator then instantiates it in `cdfg_prov_bank.sv` and checks that `core/cvxif_example/<provider>.sv` declares it), its file in `core/Flist.cva6`, `core/Flist.cva6_gate`, `Flist.cdfg` and the equivalence and contract scripts (*since step 13c generated, or read from `--providers`*), and, until step 12a, an entry in `cdfg_provider_contract_tb.sv` (instance, output mux, reference model, `min_latency()`, `legal_run` in the script; since 12a the dispatch run and its `+IDX` runs cover every table index from `cdfg_ref_pkg`, and a standalone `+DUT=` run is optional). It gets a `cdfg_provider_checker` bound to it in `cdfg_tb.sv`, `cdfg_engine_equiv_tb.sv` and `cdfg_provider_contract_tb.sv` (Verilator 5.008 supports `bind`; *since step 13c the binds are generated, `cdfg_prov_binds.svh`*). Both current providers keep a 3-bit `lat_sel` and the 6-bit counter: the equivalence testbench drives `lat_sel` 0-7 for both operations, and the frozen Phase-1 engine handles all eight (decision 5).
3. **Step 7 (§4.1):** the coprocessor's simulation-only cross-check (`cdfg_decode()` against the Phase-1 decoder, `cvxif_example_coprocessor.sv`) was widened in 7b, while both decoders still ran, and removed in 7c together with `latency_sel` and the `DELAY` / `CDFG_DEMO` decode entries. The permanent check of decision 9 replaced it (`CDFG DECODE CLAIMED TWICE`). Write any new run-time check as `if`/`$fatal`: the core is built without `--assert`, and Verilator reads a comment line that starts with the word "verilator" as a directive (one did, and broke the core build).
4. **Step 7:** `ACCEPT` already prints `cdfg_cfg_pkg::cdfg_name(id)` (step 6), so moving to class-encoded instructions does not change the trace format; the names are generated to equal the Phase-1 opcode names (`DELAY`, `CDFG_DEMO`). Confirmed in 7d: `class_events.csv` uses the same names; the trace does not show which encoding an instruction used.
5. **Steps 11/12:** a delayed `ack` cannot be produced through the engine by any stimulus (the result buffer is always free when a job finishes). Keep testing it at provider level; do not plan an engine-level test for it. Since 11c the unit testbench checks it: `n_done_held`, the cycles with a done job held in the engine slot, stays 0 over all 3,069 checks.

## 1. Goal

Phase 1 proved the Direct-CI *substrate* (queue, async execution, commit/kill, backpressure,
tracing) but with one hard-coded datapath. Phase 2 makes CDFG integration **configuration-driven**:
adding a new custom instruction should take a configuration entry plus a provider module that
follows a common contract, and **no edits** to the shared queue / lifecycle / result / trace logic.

**Done when:** `cus_delay` and `cus_cdfg_demo` run unchanged as providers behind the new
interface, a structurally different third CDFG runs through the same path, and the whole
Phase-1 regression still passes.

## 2. Where Phase 1 is coupled (what has to move)

| Coupling in current code | Location | Phase-2 fix |
|---|---|---|
| Datapath is a case on `eng_q.opcode` (`DELAY`/`CDFG_DEMO`) inside the engine FSM; `E_RUN1/2/3` stages, `mul_q/addb_q/adda_q` registers are demo-specific | `cdfg_engine.sv` (`eng_result`, `E_RUN*`, `deposit_now`, trace `$display`) | Engine only does queue → dispatch → wait-for-provider-done → result buffer. Datapath state moves into providers |
| Opcode list is a fixed 4-bit enum, one decode entry per op; `is_cdfg_op` is hand-written | `cvxif_instr_pkg.sv`, `cvxif_example_coprocessor.sv:86` | `cdfg_decode()`, generated from the config table, decides and `is_cdfg_op` is its hit; no CDFG uses an `opcode_t` value or a `CoproInstr` entry (decision 7, step 7) |
| Latency-select bit position is per-opcode in a `case` | `instr_decoder.sv:77-84` | Per-CDFG `lat_field` / parameter-extraction rule in config (done: `cdfg_decode()` extracts `param`; the `case` is gone since step 7c) |
| rs-port usage hard-coded per decode entry (`register_read`) | `cvxif_instr_pkg.sv` | Derived from `operand_bindings` |
| Trace/CSV keyed only by `id`; reused ids are ambiguous | `cdfg_engine.sv` trace, `cdfg_events_to_csv.py` | Add `cdfg_id` + per-accept `job_seq` |
| Software macros, reference models, testbench vectors are per-op by hand | `cvxif_macros.h`, `cdfg_tb.sv`, `.c/.S` tests | Generated from the same config entry |

## 3. Target architecture

```
 CV-X-IF  ->  decoder (from cfg table) -> request queue -> dispatcher ->  provider[cdfg_id]
                                              (common)        (common)     (per-CDFG RTL)
                                                  ^                              |
          commit/kill job state  <--- common --->  |                              v
                                         result buffer  <---  cdfg_rsp (data, status, done)
```

Common (shared, unchanged semantics): issue acceptance on `queue_has_free`, id-keyed
commit/kill, `result_valid = done && commit_seen && !killed`, kill-wins race, result
backpressure, event tracing.
Per-CDFG (behind the boundary): the computation and its internal timing only.

### 3.1 Provider interface (defined: see [`AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`](./AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md))

Plain parameterized ports (`XLEN`, `PARAM_W`, `STATUS_W`); no package structs (they cannot depend on module parameters).
Engine → provider: `start_i`, `abort_i`, `ack_i`, `operands_i[2:0]`, `params_i`.
Provider → engine: `idle_o`, `done_o` (level, held until `ack_i`/`abort_i`), `result_o`, `status_o`.

Key rules (checker ids C1-C6 in the contract doc):
- `start_i` only when `idle_o`; `start`/`ack`/`abort` mutually exclusive; `ack_i` only while `done_o`.
- `idle_o` is exactly "no job inside"; `abort_i` in any state (even while `done_o` is held) is idle next cycle with no result.
- `done_o` is a function of registers only and rises in the *last compute cycle*, so `engine_lat` is identical to Phase 1.
- `operands_i`/`params_i` are valid only in the start cycle; no `hartid`/`id`/`job_seq`/`cdfg_id`/latency crosses the boundary (the engine owns identity and never counts cycles).

### 3.2 Configuration (implemented in step 2)

Source of truth: `config/cdfg/cdfg_table.yaml` (schema documented in its header comment).
`util/gen_cdfg_cfg.py` validates it and writes `core/cvxif_example/include/cdfg_cfg_pkg.sv`, which
is committed so that building the RTL never needs Python. Never edit the package by hand;
`python3 util/gen_cdfg_cfg.py --check` (part of the regression) fails if it is stale, and
`--list` prints the table with the assembler `.insn` line of every CDFG.

| YAML field | Meaning | In the generated package |
|---|---|---|
| `class` | Opcode, id field, parameter field, reserved ids of the one CDFG instruction class (§7.1) | `CdfgClassOpcode`, `CdfgIdWidth`, `CdfgParamWidth` |
| `id` | Stable identity; the value of the instruction's id field | `CDFG_ID_<NAME>`, `CdfgCfg[i].id` |
| `name`, `mnemonic` | Trace name (`NAME`) and assembler macro name | `cdfg_name()`, comments |
| `operands` | Which of rs1/rs2/rs3 are read, in order, with their meaning | `register_read` |
| `params` | Named fields packed LSB-first into the parameter field, with legal values | `param_mask`, `param_width` |
| `provider` | Module implementing the provider contract | its instance in the generated `cdfg_prov_bank.sv`; the generator checks that `core/cvxif_example/<provider>.sv` declares it |
| `result` | `writeback`, `status_width` | `writeback`, `status_width` |
| `reference`, `latency` | rd value and dispatch→done cycles as expressions | comments; used by the generator tests (and by step 13 for reference models and vectors) |
| `legacy_alias` | Phase-1 encoding that still decodes to this CDFG | `has_alias`, `alias_instr`, `alias_mask` |

The package also provides `cdfg_decode(instr)` → `{hit, is_alias, idx, id, param}`: one function
for both the class encoding and the legacy aliases, with one parameter-extraction rule
(`instr[31:25] & param_mask`). `idx` is the dense position in `CdfgCfg` (what the dispatcher
indexes providers with); `id` is the sparse, stable identity (what the trace prints).

The provider instances are generated too (step 6): a package cannot select a module by name,
so the generator also writes `core/cvxif_example/cdfg_prov_bank.sv`, a plain module with one
instance per CDFG at its index, wired to per-index contract signals. `--check` covers both
files. Step 7 adds hand-written class-encoded assembler macros, checked against the table by a
generator test; generating them, C reference models and testbench vectors follow in step 13.

### 3.3 Dispatcher / registry

Implemented in step 6 as `core/cvxif_example/cdfg_dispatch.sv` (hand-written) around the
generated `cdfg_prov_bank.sv` (one instance per table entry; instances are not shared between
entries that name the same provider). The dispatcher presents all providers to the engine as
one provider behind the contract, plus the input `idx_i`: `start` goes to provider `idx_i` and
is taken only while every provider is idle; `ack` and `abort` go only to the provider that is
not idle; `done`, `result` and `status` come from it. It has no state of its own (rule C4 makes
`idle_o` exact). Phase 2 keeps **a single in-flight job** (one engine); the dispatcher is the
seam where multi-engine concurrency would later attach.

## 4. Work breakdown

Each step must leave `bash verif/regress/run_autoisa_direct_ci_all.sh` green before the next starts
(run it from the activated venv). The command now has six stages: engine unit testbench, full-core
tests + CSV reports, provider contract self-test, CDFG configuration checks, engine equivalence,
CDFG timing check. Until step 9 adds a new instruction, "green" also
means `git status --short results/` prints nothing (CSVs byte-identical to the baseline).

| # | Task | Output | Notes |
|---|---|---|---|
| 0 | **Baseline**: run the Phase-1 command; record 332 unit checks + directed/random/overlap pass. **DONE** (2026-11-12) | The committed `results/autoisa_direct_ci/*.csv` are the baseline (reproduced byte-identically) | Regression oracle for every later step. Required building the local tool environment first (`AUTOISA_DIRECT_CI_SETUP.md`) |
| 1 | **Define the contract**: provider ports, lifecycle rules, abort semantics; spec + checker. **DONE**: `AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`, `cdfg_provider_checker.sv`, `cdfg_prov_ref.sv`, `cdfg_provider_contract_tb.sv`, `autoisa_direct_ci_provider_contract.sh` | contract doc + checker | `done` is level-held until `ack` (decision 2); design the contract against the variable-latency provider |
| 2 | **YAML schema + generator v0**: `cdfg_table.yaml` with the two existing entries, `cdfg_id`, params, operand bindings, encoding bits (§7.1); generator emits `cdfg_cfg_pkg.sv`. **DONE** (2026-11-13) | `config/cdfg/cdfg_table.yaml`, `util/gen_cdfg_cfg.py`, `util/test_gen_cdfg_cfg.py`, `core/cvxif_example/include/cdfg_cfg_pkg.sv`, `verif/tb/cvxif_cdfg/cdfg_cfg_check_tb.sv`, `verif/regress/autoisa_direct_ci_cfg.sh` | Generated output committed so builds do not require Python. The package is not imported by any RTL yet |
| 3 | **Refactor engine**: strip datapath/`E_RUN*` out of `cdfg_engine.sv`; engine = queue + dispatch + wait-done + result buffer + kill/commit. **DONE** (2026-11-13) | `cdfg_engine.sv` (refactored), `cdfg_prov_legacy.sv` (transitional provider), `cdfg_engine_phase1_ref.sv` (frozen reference), `cdfg_engine_equiv_tb.sv`, `autoisa_direct_ci_equiv.sh` | Was the highest-risk step; evidence in §0. `cdfg_id` / `job_seq` deferred to steps 7 / 10 (§0) |
| 4 | **Provider: `delay`** wrapping existing behaviour (`1<<lat_sel` cycles, rd=rs1). **DONE** (2026-12-04) | `cdfg_prov_delay.sv` | Must reproduce `engine_lat` 1/2/4/8/16, and 32/1/1 for `lat_sel` 5/6/7 (decision 5). Carve it out of `cdfg_prov_legacy.sv`; add it to the contract testbench; equivalence must stay green |
| 5 | **Provider: `cdfg_demo`** (3-stage graph, internal mul/add regs move here). **DONE** (2026-12-04) | `cdfg_prov_demo.sv` | Must reproduce 3/6/12/24, and per stage 16/32/1/1 for `lat_sel` 4-7 (only the equivalence check drives those; decision 5). Same gates as step 4 |
| 6 | **Dispatcher/registry** driven by config table; kill → `abort` routing. **DONE** (2026-12-09) | `cdfg_dispatch.sv`, generated `cdfg_prov_bank.sv` | Three gated sub-steps (6a package in the builds, 6b decision 6 with the old wrapper, 6c dispatcher); evidence in §0. `cdfg_prov_legacy.sv` deleted |
| 7 | **Decoder/coprocessor generalization** (**DONE** 2026-12-09, sub-steps 7a-7d): `cdfg_decode()` decides which instructions are CDFGs and the coprocessor answers them (accept, writeback, `register_read`, operands, job identity) from the table; a class instruction whose id is not configured is rejected; the engine's queue entry stores the CDFG id (decision 6); class-encoded instructions run through the real core | edits to `cdfg_engine.sv`, `cvxif_example_coprocessor.sv`, `cvxif_instr_pkg.sv`, `instr_decoder.sv`, `cdfg_cfg_check_tb.sv`, `cvxif_macros.h`; new `cdfg_phase1_decode_ref_pkg.sv` (frozen), `cvxif_cdfg_class.S`, `cvxif_cdfg_class_illegal.S`, two CSVs | Planned in §4.1 (decisions 7-11). The first draft of this row generated `CoproInstr` decode entries and widened `opcode_t` if it ran out; decision 7 replaced that: no CDFG uses an `opcode_t` value, and `instr_decoder` returns to its upstream form. The first run of a class-encoded instruction through the real core happened in 7d (until then only the Phase-1 aliases had run through it) |
| 8 | **Regression gate** after 3–7 (**DONE** 2026-12-10): full Phase-1 suite, results bit-identical latencies | Green run; `verif/regress/autoisa_direct_ci_phase1_diff.sh` | No behavior change allowed yet. Already enforced continuously since step 3 by the equivalence stage, but only for the seven tests of the one command on cv32a65x. Planned in §4.2: every CV-X-IF test that builds, Phase-1 against Phase-2 RTL, on three targets. The 64-bit target became `cv64a6_imafdc_sv39_copro`, because the default builds no coprocessor (§4.2 correction) |
| 9 | **Variable-latency provider** (§7.2) end-to-end: config entry, provider, macro, reference model, directed test, randomized test (**DONE** 2026-12-10, sub-steps 9a-9e) | `cdfg_prov_varmul.sv`, the table entry, `bitlen()` in the generator, `cvxif_cdfg_varmul.S`, `autoisa_direct_ci_varmul.c`, unit-TB sections 12-17 | Proves the goal. Planned in §4.3: `varmul`, a shift-and-add multiply with latency `bitlen(rs2)` (decision 13). No change to the engine, the dispatcher or the coprocessor (9e goal check) |
| 10 | **Trace/CSV extension**: `cdfg_id` and `job_seq` in `[cdfg]` events and the `*_events.csv` / `*_latency.csv` reports; update `cdfg_events_to_csv.py` (**DONE** 2026-12-10, sub-steps 10a-10c) | `cdfg_engine.sv` (trace only), `cdfg_events_to_csv.py` (`check`, `lines`, one row per job), the equivalence and differential scripts, the new CSV baseline | Needed to tell CDFGs and reused ids apart. Planned in §4.5 (decisions 16-17). `overlap.csv` comes from the commit trace, not the events, and does not change (this row named it until 2026-12-10) |
| 11 | **Unit TB generalization**: parameterize `cdfg_tb.sv` by config table; run the commit/kill/backpressure/queue-full matrix for **every** provider; add mixed-CDFG back-to-back queue tests (e.g. delay then demo then new) (**DONE** 2026-12-11, sub-steps 11a-11e) | `cdfg_tb.sv` sections 18-20; the generated `verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv` and `test_ref_pkg_matches_eval` | Protocol checks must be provider-independent. Step 9e's monitor array `meas_lat` is written both from the `initial` block (reset to -1 at issue) and from an `always_ff`; Verilator accepts it, IEEE 1800 §9.2.2.4 does not. Move the reset into the monitor (clear on issue) in the rewrite. Planned in §4.6 (`seen`, `seen_data` and `transfer_count` have the same two writers). *Done in 11a:* each monitor variable has one writer. Sections 1-17 are unchanged (decision 20) |
| 12 | **Provider-contract checks**: assertions/TB that a provider honors `start`/`abort`/`done`, plus a deliberately slow/variable-latency provider to prove the engine does not assume fixed latency (**DONE** 2026-12-11, sub-steps 12a-12c) | Tests; since 12a the table-driven dispatch run and `+IDX` runs of `cdfg_provider_contract_tb.sv`; since 12b `core/cvxif_example/cvxif_issue_checker.sv` | Done so far: checker, data-dependent-latency reference provider, mutation self-test (step 1); `cdfg_prov_legacy` under the same testbench and the checker on the engine-provider boundary in the unit and equivalence testbenches (step 3); `cdfg_prov_delay` / `cdfg_prov_demo` under it with checkers bound to every provider module (steps 4/5); `cdfg_dispatch` in place of `cdfg_prov_legacy`, with bound checkers in the contract testbench too (step 6); `cdfg_prov_varmul` under it with a draw over its bit lengths, the dispatch run issuing all three CDFGs, and variable latency *through the engine* in the unit testbench (step 9); every table index through the engine in the unit testbench, kills in every state included (step 11). Step 12a: every table index through the dispatcher in the contract testbench, models from the generated reference package; 12b: the CV-X-IF issue checker in the core simulation, which closes the step-R gap |
| 13 | **Generator v1**: extend v0 to macros, C reference stubs and TB vectors (**DONE** 2026-12-11, sub-steps 13a-13d) | Script + docs | The per-CDFG hand edits of step 9 are listed below the table. Schema is revised once the third provider exists. The `.insn` templates (`--list`) and the `reference` / `latency` expressions these need are already in the table and tested. Step 7 adds the class-encoded macros by hand (`<mnemonic>_cls`), checked against the templates by a generator test; v1 generates them instead. Planned in §4.7 (decisions 22-23): the macros and the free ids, a C reference header and one table-driven full-core C test, the file-list blocks, the provider list for the scripts, the checker binds, `SHORT`; the schema needs no revision |
| 14 | **Docs**: "How to add a CDFG" checklist (config entry, operand mapping, provider binding, software macro, reference model, tests); update Phase-1 docs and CLAUDE.md pointers | `AUTOISA_DIRECT_CI_ADDING_A_CDFG.md` | Walk it once with a fresh dummy CDFG to validate the doc. Start from the step-9 list below the table. Planned in §4.7 (decision 24): the throw-away entry `addsh` on a local scratch branch, the document followed literally. *Done (2026-12-12): two walks by fresh agents, the second green at its first run (§4.7, 14b-14d); the Phase-1 documents, SETUP and CLAUDE.md point to the document* |
| 15 | **Results doc**: `AUTOISA_DIRECT_CI_PHASE2_RESULTS.md` mirroring the Phase-1 results format (**DONE** 2026-12-12) | Report | Planned in §4.7: every figure from fresh runs at the final commit |

**What adding a CDFG takes** (found in step 9, cut down by step 13; input to step 14). The
table entry and the provider are the design work. `python3 util/gen_cdfg_cfg.py` then writes
everything that follows from the table: `cdfg_cfg_pkg.sv`, `cdfg_prov_bank.sv`, the testbench
reference `cdfg_ref_pkg.sv`, the checker binds `cdfg_prov_binds.svh`, the test macros and free
ids `cvxif_cdfg_macros.h`, the C reference `cvxif_cdfg_ref.h`, and the provider lines of
`core/Flist.cva6`, `core/Flist.cva6_gate` and `Flist.cdfg`. The RTL change in
`core/cvxif_example/` stays limited to the provider and the generated files (the 9e goal check).
With no further edit the new entry is covered by: the unit testbench's sections 18-20 and the
contract self-test's dispatch and `+IDX` runs (both from `cdfg_ref_pkg`), with the bound
checker; the equivalence script's `ack_bcast_<provider>` mutation (its file list from
`--providers`); the timing stage (every provider of the table); `cvxif_cdfg_class_illegal.S`
(the free ids that remain); and the full-core `autoisa_direct_ci_table.c` (every legal
parameter value against the C reference). Still by hand:
- `util/test_gen_cdfg_cfg.py`: the expected values in `test_table_values` (a deliberate golden
  record), and for a latency that depends on operand data a `DATA_DEPENDENT_TESTS` entry naming
  the directed test and its events CSV;
- a directed `.S` test that measures the latency through the core, for a CDFG whose latency
  names a parameter (`test_latency_matches_measured_csv` requires a measured row for every
  combination of the values of the parameters the latency names, since step 14.0) or with a
  data-dependent latency (VEC lines, `test_data_dependent_latency_matches_measured_csv`); a CDFG
  with neither needs none. Its `testlist_cvxif.yaml` entry, `TESTS` and the CSV step in
  `autoisa_direct_ci.sh`, `P2ONLY32` in `autoisa_direct_ci_phase1_diff.sh`, the header comment
  of `run_autoisa_direct_ci_all.sh`, and its CSVs committed as baseline files;
- optional: a standalone `+DUT=` run in `cdfg_provider_contract_tb.sv` with a `legal_run` in its
  script. `late_done_*` equivalence mutations exist only for the Phase-1 providers, the only
  ones the equivalence testbench issues.

Since step 14.0 both latency tests read every parameter from its bits of the trace's
parameter field, so a CDFG may have several. Step 14's document lists what is left; its
throw-away entry shows whether anything is missing.

### 4.1 Step 7 in detail (planned 2026-12-09)

Decisions 7-11 (§7) and the amended decision 6 settle the design. Four sub-steps, one commit
each on the branch `phase2-step7`, each with a green `run_autoisa_direct_ci_all.sh` (all six
stages). As in step 6, baselines are captured before the first edit: unit-testbench output,
equivalence logs and trace-line counts, contract statistics, the core build's warning list and
the timing summary.

Unaffected by every sub-step: the dispatcher, the providers and the generated bank, and the
engine apart from 7a's stored field. The Phase-1 aliases keep decoding through `cdfg_decode()`,
so the five existing tests issue the same instructions and the seven CSVs must stay
byte-identical throughout.

**7a. The engine stores the CDFG id (decision 6).**
- `job_t` gains `cdfg_id_t cdfg_id`, written from `cdfg_id_i` at push. Nothing reads it until
  step 10 prints it in the later trace events (`RESULT` will also need it in the result buffer;
  that is step 10's work).
- Not observable: the trace format does not change. The equivalence stage compares traces with
  the frozen engine, and the CSVs are parsed from them.
- Gate: unit-testbench output byte-identical (except the line number of its `$finish`);
  equivalence identical, with the same trace-line counts and 11/11 mutations; timing summary
  unchanged (synthesis removes a field nothing reads); full regression green with identical
  CSVs and core warnings.

**7b. The CDFG issue path drives the core; the Phase-1 decoder still runs beside it.**
- Build the path of decision 7 in `cvxif_example_coprocessor.sv`; `is_cdfg_op` becomes
  `cdfg_dec.hit`.
- `CoproInstr` still holds `DELAY` / `CDFG_DEMO`, so `instr_decoder` still decodes the
  aliases. The cross-check widens. It runs on every `issue_valid` cycle with an alias hit, not
  only on push, because `issue_ready` matters while rs is not yet valid. It compares accept,
  writeback, `register_read`, the register-valid gating (the new path's `issue_ready` before it
  is ANDed with `cdfg_queue_free`, against `instr_decoder`'s `issue_ready`, which never sees the
  queue), the operands, hartid, transaction id, rd, and `latency_sel == param`. It also fires if `instr_decoder` selects `DELAY` / `CDFG_DEMO` while
  `cdfg_decode()` misses or hits the class encoding.
- From here on class-encoded instructions are accepted; nothing issues one until 7d.
- Gate: full regression green, CSVs and core warnings identical, cross-check silent in all
  five tests. One-off break: the new path reports a wrong `register_read` for delay; the
  widened check must stop `cvxif_delay`.

**7c. The Phase-1 decode goes.**
- `cvxif_instr_pkg.sv`: the `DELAY` / `CDFG_DEMO` entries leave `CoproInstr` (`NbInstr`
  13 → 11). Their `opcode_t` values stay (frozen engine, testbenches); fix their stale comments.
- `instr_decoder.sv`: `latency_sel_o` and its `case` go, which restores the upstream form.
  Coprocessor: `latency_sel` and the cross-check go; the permanent check of decision 9 comes in.
- New `verif/tb/cvxif_cdfg/cdfg_phase1_decode_ref_pkg.sv` (decision 8) in the
  configuration-check build; `cdfg_cfg_check_tb.sv` re-pointed and its header rewritten.
- Gate: full regression green, CSVs identical, core warning list compared (removing
  `latency_sel` may remove warnings, not add them); configuration checks pass and
  `autoisa_direct_ci_cfg.sh --mutations` catches 7/7 by the same rules; generator tests 10/10.
  One-off break: an extra `CoproInstr` entry that overlaps the delay alias; the permanent check
  must stop `cvxif_delay`.

**7d. Class-encoded instructions in the real core (decision 10).**
- Macros in `cvxif_macros.h`, named after the table's mnemonic plus `_cls`:
  `cus_delay_cls rd, rs1, lat` (`.insn r NMADD, 0x1, \lat, \rd, \rs1, x0`) and
  `cus_cdfg_demo_cls rd, rs1, rs2, rs3, lat` (`.insn r NMADD, 0x2, \lat, \rd, \rs1, \rs2, \rs3`).
  A new generator test compares each with the template `gen_cdfg_cfg.py --list` prints.
- `verif/tests/custom/cv_xif/cvxif_cdfg_class.S`, every result checked:
  1. `cus_delay_cls` for `lat_sel` 0-7 (rd = rs1);
  2. `cus_cdfg_demo_cls` for `lat_sel` 0-3 (rd = ((a * b) + c) ^ (a + c)), with no pending
     producer on rs3 (the core's known rs3 forwarding fault, Phase-1 results §2);
  3. read-after-write on rs1: a load writes rs1 just before `cus_delay_cls`;
  4. unused rs3: `cus_delay_cls` with `lat_sel` 5 has x1 in its rs3 field. It is timed with
     `mcycle` twice: right after a long divide into `ra`, and right after the same divide into
     another register. The two must agree within a few cycles. If the core waited on x1, the
     first would be longer by about the delay's 32 cycles, because the delay would no longer
     overlap the divide. The known rs3 fault corrupts only rs3's value, which delay does not
     read.
- `verif/tests/custom/cv_xif/cvxif_cdfg_class_illegal.S`: per case, rd holds a marker, rs1 a
  different value, and `mcause` is cleared; the instruction must trap (the BSP handler skips
  it), leaving rd equal to the marker. That is the primary check. `mcause == 2` is a second
  one, to be confirmed on the first run: the BSP handler prints a message before `mret`, and
  anything that traps on the way would overwrite `mcause`. Cases: ids 3-7 (not configured), and
  `cus_delay_cls` with parameter bit 28 set (not declared). Positive control: id 0 is still the
  ALU's `cus_add_rs3_nmadd` and returns ~(rs1 + rs2 + rs3). The cases follow the table if it
  changes.
- Both tests go into `testlist_cvxif.yaml` and the `TESTS` list of `autoisa_direct_ci.sh` (five
  → seven). `class_events.csv` / `class_latency.csv` are generated from `cvxif_cdfg_class`;
  `test_latency_matches_measured_csv` reads every `*latency.csv`, so it checks them too.
- One-off breaks (decision 11); each must make a test fail: accept every class id (the illegal
  test); ignore rs_valid on the CDFG path (the read-after-write case); `register_read[2] = 1`
  for delay (the rs3 timing). If the core's rs3 fault hides the last one, record that rather
  than weaken the check.
- Gate: 7/7 tests `SUCCESS`, the seven existing CSVs identical, the two new ones committed as
  baseline, generator tests 11/11, all six stages green.
- Docs: this plan (§0 evidence and state of the RTL; §7.1's "first exercised at run time in
  step 7"), `AUTOISA_DIRECT_CI_DESIGN.md` (§5 coprocessor integration, file list),
  `AUTOISA_DIRECT_CI_SETUP.md` (stage-2 row, run time), `CLAUDE.md` (test count), and the
  YAML header if it mentions the decoder.

### 4.2 Step 8 in detail (planned 2026-12-09)

**Why more than the one command.** Since step 3 the one command has been green with identical
CSVs after every step, but it runs seven tests on one target. Not run since Phase 2 began: eight
enabled tests of `testlist_cvxif.yaml` (upstream `cvxif_add_nop`, `cvxif_full`, `cvxif_s_mode`,
`cvxif_u_mode`; the bench tests `cvxif_cycle_count`, `cvxif_cpi_diff`, `cvxif_add_curve`,
`cvxif_frontend_probe`, which store `mcycle` values), and every other target that builds the
coprocessor. Two of those matter most: cv32a60x is single-issue, so the coprocessor gets
`NrRgprPorts = 3` and its rs3 checks (7b's CDFG path, `instr_decoder`, `copro_alu`) are live for
the first time; a 64-bit target builds the engine at XLEN 64, which no testbench or timing run
has compiled (the plan named CVA6's default, cv64a6_imafdc_sv39, which builds no coprocessor:
see the 2026-12-10 correction below).

**Method: a differential run against the Phase-1 RTL.** Against `2d1b07e68`, Phase 2 changed
only `core/cvxif_example/` and `core/Flist.cva6{,_gate}`; the core, `corev_apu`, the Makefiles,
`verif/sim` and the submodules are unchanged. Swapping those three paths back reproduces the
Phase-1 hardware exactly, and the same current test sources run on both. Decided 2026-12-09:
three targets; a script outside the one command (each RTL or target swap is a full Verilator
rebuild, six in all), kept like `autoisa_direct_ci_cfg.sh --mutations`; the rs3 gating found in
7d is left for later (step 8 records what cv32a60x shows, and changes no hardware).

**The script, `verif/regress/autoisa_direct_ci_phase1_diff.sh`** (`--targets`, `--tests`,
`--ref`, default `2d1b07e68`):
- Refuses to run if, between the ref and HEAD, any hardware or simulation input outside the
  three paths differs (then the swap would not reproduce the ref), or if untracked files sit in
  `core/cvxif_example/` (the swap would leave them in the ref's tree). *Corrected 2026-12-10:*
  this said the Makefile globs `*.sv` there; its `copro_src` glob is unused, and the Verilator
  build reads `core/Flist.cva6`.
- Swap: `git restore --source=<ref> --worktree` on the three paths (no-overlay, so the Phase-2
  files are removed too). Restore on any exit, including Ctrl-C: from a tar taken before the
  swap (`tar -xm`), checked against a sha256 manifest. Tests run in the background under
  `timeout` and are `wait`ed for, so a signal reaches the trap at once; the trap kills the
  test's process group first.
- Order: the 64-bit target, cv32a60x, cv32a65x; per target Phase 1, then Phase 2, so the last
  model is the one command's.
- Per test: old logs and `trace_rvfi_hart_00.dasm` deleted first (a failed run leaves a stale
  `.log`, as in 7d's break 3); recorded: verdict, cycle count, the raw commit trace and the
  `[cdfg]` event lines. A missing trace is NO-RUN, never equal; a failed build is BUILD-FAIL.
- Each model is fingerprinted after its build: the engine's event-trace string `[cdfg] ACCEPT`
  must be in both binaries (else NO-ENGINE), and `CDFG DECODE CLAIMED TWICE` (7c's check) must be
  in the Phase-2 binary and absent from the Phase-1 one. On the 32-bit targets
  `cvxif_cdfg_class` also runs on Phase 1 and must fail (Phase 1 cannot decode it).
- A pair is identical only if both models built and were fingerprinted, both runs wrote a
  trace, and verdict, cycles, trace and events are equal. A pair that fails identically on both
  is reported as pre-existing ("both FAILED"). A DIFFERENT pair has its Phase-2 side rerun once;
  if that rerun differs from itself the row is NONDETERMINISTIC. A Phase-2 build failure fails
  the gate; a target with no pair passing on both versions is inconclusive.
- Exit 0 only if all is identical and gated; 3 if a target is only inconclusive, not gated or
  not applicable (no example coprocessor); 1 otherwise; 2 if the restore failed.

| Target | Pairs (Phase 1 vs Phase 2) | Phase 2 only |
|---|---|---|
| cv32a65x | 11: `cvxif_add_nop`, `cvxif_full`, `cvxif_mac`, `cvxif_delay`, `cvxif_cdfg_demo`, `autoisa_direct_ci_correctness`, `autoisa_direct_ci_overlap`, the four bench tests | `cvxif_cdfg_class`, `cvxif_cdfg_class_illegal` |
| cv32a60x | the same 11 | the same 2 |
| cv64a6_imafdc_sv39_copro (derived, see below) | 4: `cvxif_add_nop`, `cvxif_delay`, `autoisa_direct_ci_correctness`, `autoisa_direct_ci_overlap` | none |

(Step 8 ran with 9, 9 and 3 pairs; `cvxif_add_nop` and `cvxif_full` were ported and added right
after it, see below.)

On the 64-bit target `crt.S` sets `mstatus.FS`, so R4 opcodes (MADD/MSUB/NMADD/NMSUB) run on the
FPU rather than being offloaded: no `cus_mac`, `cus_cdfg_demo` or class tests there. The six
`iterations: 0` tests of the testlist are skipped by `cva6.py` and stay out of scope.

*Corrected while implementing (2026-12-09):* the first version of this table had 13 and 8
pairs. Assembling every candidate for each target's ISA showed that eight of them do not build,
for reasons that have nothing to do with the RTL, so they are left out:
- `cvxif_add_nop`, `cvxif_full`, `cvxif_s_mode`, `cvxif_u_mode` (upstream) fail on every target,
  for two upstream reasons. (The first version of this note blamed CVXIF 1.0.0 for all four,
  which was wrong for two of them.)
  - `cvxif_s_mode` and `cvxif_u_mode` use `CUS_S_ADD` / `CUS_U_ADD`. Upstream CVXIF 1.0.0
    (`8fa590b5c`, July 2024) removed those instructions from the coprocessor and their macros
    from `cvxif_macros.h`.
  - `cvxif_add_nop` and `cvxif_full` use `CUS_ADD(01010, ...)` / `LOAD_RS(...)` macros. Those
    survived 1.0.0; upstream PR #2756 (`2ef1c1b1f`, February 2025) replaced them with
    lower-case `.macro cus_add rd, rs1, rs2` forms and did not update these tests.
- The four bench tests do not link at 64-bit (`relocation truncated to fit: R_RISCV_HI20`; they
  address their result area absolutely, as 32-bit code).

Repairing those tests is not part of step 8.

*Resolved after step 8 (2026-12-10):*
- **`cvxif_add_nop` and `cvxif_full` are ported to the lower-case macros.** The arguments
  change order, from `(rs1, rs2, rd)` to `rd, rs1, rs2`, and binary register numbers become
  ABI names. Proof: the ported sources, assembled with the current header, give `.text` and
  `.data` byte-identical to the originals assembled with the pre-#2756 header (cv32a65x
  flags).
- **That comparison found a macro bug, now fixed.** `cus_add_rs3_rtype` emitted the MADD
  opcode, but the coprocessor's `ADD_RS3_R` entry is CUSTOM-3 (funct3 001, funct7 0000100).
  The bug came in with #2756. In this tree MADD with funct3 1 is `cus_mac`, so the macro
  silently ran a MAC with x1 as rs3. No other test uses it.
- **The ported tests are back in the gate.** Both pass, identically on Phase 1 and Phase 2,
  on cv32a60x and cv32a65x. `cvxif_add_nop` also runs on the 64-bit target; `cvxif_full`
  stays 32-bit only, because of its R4 instructions and its compressed custom instructions
  (which decode as `c.sd` on RV64).
- **`cvxif_s_mode` and `cvxif_u_mode` are disabled** (`iterations: 0`). They cannot be
  ported: their instructions no longer exist.
- **The bench tests stay 32-bit only (item kept as is).** Each loads its result table with
  `lui t4, %hi(results)` / `addi t4, t4, %lo(results)`. On RV64 `lui` sign-extends, so
  `0x8000xxxx` becomes `0xFFFFFFFF8000xxxx`, and the linker refuses the relocation.
  - **The fix, if ever wanted:** `la t4, results` (`auipc` + `addi`). It links at 64-bit
    and is checked to leave the 32-bit binaries unchanged: same `main`, same `results`
    address, same `.text` size for `cvxif_add_curve` and `cvxif_cycle_count`.
  - **A caveat even then:** on a 64-bit core with an FPU, the R4 rows of
    `cvxif_cycle_count` and `cvxif_cpi_diff` (the four `cus_add_rs3_*` and `cus_mac`) run
    as floating-point instructions on the FPU (§6 risk 2). Neither test checks results, so
    those rows would report FPU timing under a `SUCCESS`.
  - `cvxif_add_curve` and `cvxif_frontend_probe` use no custom instructions.

*Corrected while implementing (2026-12-10):* the plan's 64-bit target, cv64a6_imafdc_sv39, builds
no coprocessor at all. Its package sets `CoproType: config_pkg::COPRO_NONE`, so `ariane.sv` takes
the `gen_COPRO_NONE` branch. CV-X-IF is enabled, but every custom instruction traps as illegal
(`tohost = 1337` on both versions in the first full run). Only cv32a60x, cv32a65x and cv64a60ax
select `COPRO_EXAMPLE`, and `cva6.py` has no entry for cv64a60ax. The gate therefore uses a
derived target, **cv64a6_imafdc_sv39_copro**: the default 64-bit package with one line changed
(`CoproType: config_pkg::COPRO_EXAMPLE`). It is written by `util/user_config.py`, the upstream
`hwconfig` mechanism, to the git-ignored `core/include/hwconfig_config_pkg.sv`. The Makefiles
select it through `TARGET_CFG`, so they still see `target=cv64a6_imafdc_sv39` (XLEN 64, its ISA
and linker). `cva6.py --target hwconfig` itself cannot be used. Its `get_config()` fails on this
package's `1'b0` literals, and the Makefile would set XLEN 32 for any target name other than
cv64a6_imafdc_sv39. The script checks each target's package for `COPRO_EXAMPLE` before
building. Without it, the target is reported "not applicable" (exit 3), as the plain
cv64a6_imafdc_sv39 now is.

**Self-tests (one-off, decision 11):** the equivalence mutation `late_done_delay` applied to
`cdfg_prov_delay.sv` must make `--targets cv32a65x --tests cvxif_delay` report DIFFERENT and
exit 1; an interrupt while the Phase-1 RTL is in place must restore it within seconds and leave
no simulator running.

**Gate:** the script exits 0 on all three targets; the one command is green afterwards with
`git status --short results/` empty. A difference is reported, not fixed in step 8. Docs: §0
evidence, the setup doc (next to `--mutations`), `CLAUDE.md` (the command).

### 4.3 Step 9 in detail (planned 2026-12-10)

Decisions 12-14 (§7) settle the open questions. Step 9 is the Phase-2 goal: a structurally
different, variable-latency CDFG that needs only a table entry, a provider, the tests and one
generator feature, and **no edit to `cdfg_engine.sv`, `cdfg_dispatch.sv` or
`cvxif_example_coprocessor.sv`**. Five sub-steps, one commit each, each with a green one command.

**The CDFG** (appended to `config/cdfg/cdfg_table.yaml`, so indices 0 and 1 stay):

| Field | Value |
|---|---|
| `id`, `name`, `mnemonic`, `provider` | 3, `varmul` (trace `VARMUL`), `cus_varmul`, `cdfg_prov_varmul` |
| `operands`, `params` | rs1 `a`, rs2 `b`; none (all 7 parameter bits must be zero) |
| `result`, `reference` | writeback, no status; `a * b` (modulo 2^XLEN) |
| `latency` | `bitlen(b) if b != 0 else 1`: 1 to XLEN cycles, decided by the data |

**The provider** `core/cvxif_example/cdfg_prov_varmul.sv`, an early-terminating shift-and-add
multiply, structurally unlike the fixed demo pipeline. Registers `a_q` (shifts left), `b_q`
(shifts right), `acc_q` and busy; `start_i` latches a, b and `acc_q = 0`; every running cycle
adds `b_q[0] ? a_q : 0` to `acc_q` and shifts. `done_o = busy && (b_q >> 1) == 0`, from registers
only and high in the last compute cycle (contract §3), so the latency is `max(1, bitlen(b))`.
`result_o = acc_q + (b_q[0] ? a_q : 0)`, from registers that do not change while `done_o` is
held (C6). No counter, so XLEN 64 needs no change. Each cycle is one adder and two shifts, well
inside the timing bound.

**Baselines before 9a** (as in steps 6 and 7), in `tools/step9_baseline/`: unit-testbench output,
equivalence logs and trace-line counts, contract statistics lines, the core build's warning
list, the timing summary, per-test cycle and `ACCEPT` counts, and the commit they were taken
at (the goal check below diffs against it).

**9a. Generator support, no table change.**
- `util/gen_cdfg_cfg.py`: expressions may call `bitlen(x)` (one positional argument, Python's
  `int.bit_length`); every other call is rejected. A CDFG may have no parameters in
  `_param_cases`, `--list` and the class-macro test.
- `util/test_gen_cdfg_cfg.py`: expression and negative cases (unknown function, wrong arity,
  keyword arguments). `test_latency_matches_measured_csv` skips CDFGs whose latency names an
  operand (it evaluates operands as 0) and requires per-`lat_sel` coverage only of CDFGs that
  have parameters.
- A package and bank generated from a synthetic zero-parameter table into a temporary directory
  are linted with Verilator, to catch a `[-1:0]` declaration.
- Gate: generated files unchanged (`--check`); one command green.

**9b. The provider and its contract test, not yet in the table.**
- `cdfg_prov_varmul.sv`; `Flist.cdfg` and the contract script's RTL list.
- `cdfg_provider_contract_tb.sv`: `+DUT=varmul` (instance, output mux, models `max(1, bitlen(b))`
  / `a*b` / 0, `min_latency()` 1); for varmul only, b's bit length is drawn uniformly over
  0..XLEN so that both coverage floors (`latmin`, `lat16`) are reached; a bound checker.
  `legal_run varmul 200000`.
- Not a core change: the Verilator build reads `core/Flist.cva6`, which gets the provider only
  in 9c (*corrected 2026-12-10:* this said the Makefile globs `core/cvxif_example/*.sv`; that
  `copro_src` glob is defined and never used). The core-warning comparison moves to 9c.
  Gate: one command green; the ref / delay / demo / dispatch statistics identical to the
  baseline; the varmul line shows aborts running and held and late acks.

**9c. Into the table and the core.**
- Table entry; regenerated package and bank (`NbCdfg` 3, `CdfgIdxWidth` 2,
  `CDFG_IDX_VARMUL` 2). `cus_varmul_cls rd, rs1, rs2` (`.insn r NMADD, 0x3, 0x0, \rd, \rs1,
  \rs2`) in `cvxif_macros.h` in the same commit: `test_class_macros_assemble` needs a macro
  for every entry.
- `core/Flist.cva6`, `core/Flist.cva6_gate`; the equivalence script's `RTL=(...)` and a twelfth
  mutation `ack_bcast_varmul` (`CONTRACT VIOLATION C3 [cdfg_prov_varmul]`); checkers bound in
  `cdfg_tb.sv` and `cdfg_engine_equiv_tb.sv`, whose stimulus keeps using `CDFG_IDX_DELAY` /
  `CDFG_IDX_CDFG_DEMO`.
- The contract testbench's dispatch run takes its `idx` from the Phase-1 opcode, so it would
  never start index 2. It gets a job-kind draw (delay / demo / varmul), made only in the
  dispatch run so that the other runs keep their random streams; the dispatch statistics change
  on purpose.
- `cvxif_cdfg_class_illegal.S`: rejected ids 4-7, plus varmul's id with an undeclared parameter
  bit.
- Timing picks the provider up from the table (12 checked pairs); the issue-path measurement is
  repeated with three entries.
- Gate: the six unchanged full-core tests keep their cycle and `ACCEPT` counts; the existing
  CSVs byte-identical; the illegal test passes (new count recorded); equivalence identical with
  the same trace-line counts, 12/12 mutations; `autoisa_direct_ci_cfg.sh --mutations` 7/7 (new
  check count recorded); timing at most 0.9; the unit testbench's output identical apart from the
  `$finish` line; the core build's warning list identical to the baseline, or new warnings only
  from `cdfg_prov_varmul.sv`, reviewed; then the step-8 differential, alone: all pairs identical, and the 64-bit
  target compiles the provider at XLEN 64. (Its precondition covers `core`, `corev_apu`,
  `common`, `vendor`, the Makefile and `verif/sim`; step 9 touches none of them outside
  `core/cvxif_example/` and the file lists. The provider must be committed first.)

**9d. Full-core tests and the data-dependent latency check.**
- `verif/tests/custom/cv_xif/cvxif_cdfg_varmul.S`, every result checked. Every `cus_varmul_cls`
  comes from a `VEC a, b` line, in program order: b = 0, 1, 2, 3, 2^k-1 and 2^k for several k,
  0x80000000, 0xFFFFFFFF, with a = 0, 1, -1 and mixed values; read-after-write on rs1 and on
  rs2; a mixed queue `cus_delay_cls` lat 4, `cus_varmul_cls`, `cus_cdfg_demo_cls` back to back.
- `verif/tests/custom/cv_xif/autoisa_direct_ci_varmul.c`, randomized after
  `autoisa_direct_ci_correctness.c`: at least 150 vectors, b's bit length uniform over 0..32,
  values checked against the C reference. Its cycle counts are not checked; the directed test,
  the contract testbench and the unit testbench check latency.
- Testlist entries; `TESTS` in `autoisa_direct_ci.sh` 7 -> 9; `varmul_events.csv` /
  `varmul_latency.csv` from the directed test (new baseline); both tests in the differential's
  `P2ONLY32` (32-bit only: on the 64-bit target NMADD goes to the FPU).
- New generator test `test_data_dependent_latency_matches_measured_csv`: the i-th `VARMUL`
  `ACCEPT` of `varmul_events.csv` belongs to the i-th `VEC` line (equal counts asserted); jobs
  are matched to their `DONE` through a per-id FIFO; the table's `latency` must equal
  `engine_lat`. Generator tests 11 -> 12.
- Gate: 9/9 `SUCCESS`; `ACCEPT` count equals the CDFG instructions retired; the existing CSVs
  identical and the new ones reproduced by a second run; the differential again (the only run
  of the new tests on cv32a60x). One-off breaks: `done_o` a cycle late must fail the latency
  test, dropping the last partial product the directed test.

**9e. Variable latency through the engine, and docs.**
- `cdfg_tb.sv`: an issue task by table index; new cases after the existing 332 checks, which stay
  untouched: varmul at latency 1, mid and XLEN with result and `engine_lat`; kill while running
  and in the done cycle; backpressure 1/2/4/8; a delay, varmul, demo queue; at least 100
  randomized vectors.
- Gate: more than 332 checks, 0 failed, the old output unchanged up to its summary point. Goal
  check over all of step 9: `git diff <baseline commit> HEAD` of the engine, the dispatcher and
  the coprocessor is empty.
- Docs: §0 and §4 row 9, §9 (three providers by configuration, a variable-latency provider), the
  design and contract documents, the setup document's stage table, the timing README, CLAUDE.md.

### 4.4 Step R in detail: the rs3 fault (planned 2026-12-10)

Decision 14 gives the fix a step of its own. Checked before planning:
- **Where rs3 is.** With CV-X-IF, `build_config_pkg.sv:99` gives every configuration 3 ports
  (single issue) or 6 (superscalar, cv32a65x). Both have `X_NUM_RS = NrRgprPorts / NrIssuePorts =
  3`. The core sends `rs = {imm, operand_b, operand_a}` and `rs_valid = {~stall_rs3, ~stall_rs2,
  ~stall_rs1}` (`issue_read_operands.sv:262-264`), so rs3 and its valid bit are in slot 2 in
  both cases. The decoder takes rs3 from `instr[31:27]` for the four R4 opcodes and from the rd
  field otherwise (`decoder.sv:1729-1733`). `ariane.sv` passes `CVA6Cfg.NrRgprPorts`, 6 on
  cv32a65x, to the coprocessor. `NrRgprPorts >= 3` is therefore true exactly when an
  instruction carries three registers, in every CV-X-IF configuration. It is the test that
  `cdfg_engine.sv:104` already uses.
- **The fix.** `NrRgprPorts == 3` becomes `NrRgprPorts >= 3` at nine places, all in
  `core/cvxif_example/`:
  - `cvxif_example_coprocessor.sv:106`: a CDFG waits for rs3;
  - `instr_decoder.sv:68`: an ALU instruction waits for rs3;
  - `copro_alu.sv`, seven places: rs3 in the four R4 adds, `ADD_RS3_R` and `MAC`.

  `instr_decoder.sv` stops being the upstream file, which it had been again since 7c. Not
  taken: passing `X_NUM_RS` from `ariane.sv`. It is outside `core/cvxif_example/`, so the
  differential's precondition would refuse to run.
- **What the fix changes.** *(Corrected 2026-12-10: the step-R outline expected every existing
  pair of the differential to stay identical, since no existing test issues with rs3 pending.
  That only considered when instructions issue, not the values they compute.)* The commit
  traces of the 9d differential were replayed, with the register file rebuilt from the trace
  writes. On cv32a65x, four paired tests run ALU instructions with a nonzero rs3, and both RTL
  versions drop it:
  - `cvxif_cpi_diff`: 240 instructions;
  - `cvxif_cycle_count`: 1,280;
  - `cvxif_full`: 7 (4 R4 and 3 `ADD_RS3_R`; this said 6 until the step-R evidence);
  - `cvxif_mac`: 1.

  None of these tests checks those results, so all pass today. On cv32a60x every one of these
  results includes rs3. After the fix, these four cv32a65x traces differ from Phase 1.
- **The differential's reference gets the same fix.** After the swap, the script replaces
  `NrRgprPorts == 3` with `NrRgprPorts >= 3` in the reference's `instr_decoder.sv` (1 place) and
  `copro_alu.sv` (7 places), and stops if either count differs. The reference has 8 places and
  the working tree 9 because Phase 1 decoded CDFGs in `instr_decoder.sv`, one guard for both
  paths, and its engine already tested `>= 3`. The patch is on by default (`--ref-patch rs3`);
  `--ref-patch none` compares against the plain reference. The summary names the reference
  (`2d1b07e68 + rs3 guard fix`). The comparison keeps checking what step 8 introduced it for,
  that Phase 2 changed no behaviour, on cv32a65x too. `cvxif_cdfg_rs3_raw` becomes a pair
  (`PAIRS32`): Phase 1 with the fix must pass it as well.
- **Footprint check**, which the patched comparison cannot give. Compare the Phase-2 traces of
  the step-R run with those of the 9d run, saved before this step in
  `tools/stepR_baseline/phase1_diff_9d` (git-ignored):
  - cv32a60x and the 64-bit target, which have 3 ports so the fix changes nothing there, must be
    byte-identical;
  - on cv32a65x only the four tests above may differ, and in them every rs3-reading ALU result
    must equal the value with rs3 (same replay);
  - one of the three `ADD_RS3_R` in `cvxif_full` matches neither model on either target; it is
    reported, not counted.

**R.0** This section (commit).

**R.1** The fix, the reference patch and the reproducer, in one commit:
- the nine substitutions, and the comments that name the guard;
- `cvxif_cdfg_rs3_raw` enabled in `testlist_cvxif.yaml`, added to `TESTS` of
  `autoisa_direct_ci.sh` (ten tests), its header changed from "reproducer" to "regression test";
- the differential: `--ref-patch`, the reproducer in `PAIRS32`, header and test-set comment.
- Gate:
  - the one command green, `results/` unchanged;
  - the nine tests keep their cycle and `ACCEPT` counts; `cvxif_cdfg_rs3_raw` passes;
  - the core warning list identical (`tools/step9_baseline/core_warnings.txt`);
  - the 12 gated timing pairs unchanged. The issue-path report may move, since
    `cvxif_copro_synth_top.sv` uses the cv32a65x configuration (6 ports): record it.
- One-off breaks (decision 11), each a single run of `cvxif_cdfg_rs3_raw` on cv32a65x, the
  file restored from git and its checksum checked:
  - the coprocessor guard back to `== 3`: cases 5-8 must fail (a CDFG accepted before rs3);
  - the seven `copro_alu.sv` guards back to `== 3`: case 3 must fail (`cus_mac` drops rs3);
  - the `instr_decoder.sv` guard back to `== 3`: case 3 reads rs3 behind a divide, so the ALU
    path should accept it too early. Record the outcome, whatever it is.

**R.2** Evidence and documents:
- the differential, alone, on the committed tree: PASS, every pair identical including
  `cvxif_cdfg_rs3_raw` on both 32-bit targets;
- the footprint check;
- documents: Phase-1 results §2 and §5, design doc §5 and §6, this plan's §0 and §6 risk 3,
  CLAUDE.md ("Known fault"), the timing README if the issue path moved.

**R.3** (added after R.2) The step-R claims scoped to the guard fault; `ADD_RS3_R`'s fixed
x10 destination classified and recorded as §6 risk 6.

**R.4** (done 2026-12-10, `e5f2e1eaa`, decision 15; evidence in §0) `ADD_RS3_R` writes its
rd field:
- `copro_alu.sv`: `rd_n = 5'b01010;` becomes `rd_n = rd_i;` in the `ADD_RS3_R` case. The
  encoding and the decode entry stay as they are. `cus_add_rs3_rtype rs1, rs2, rs3` then means
  rs3 = rs1 + rs2 + rs3. With rd = x0, rs3 reads 0 and the result is dropped. The core already
  takes rs3 and the destination from the rd field for every non-R4 offloaded instruction, so
  its hazard tracking now matches the register written.
- A new regression test, `cvxif_add_rs3_rtype.S`, in the one command (eleven tests) and in
  the differential's `PAIRS32`. Each check sets a bit of the exit code, and the whole sequence
  runs twice (cold and warm cache):
  - spaced, with x10 holding a sentinel that must survive;
  - three back to back, rd = rs3 (0x666666, 0x999999, 0xcccccc);
  - a plain instruction reading the result right after it;
  - rs3 behind a long divide;
  - rd = x0.
- The differential's reference patch also gets this change: the one `rd_n = 5'b01010;` in
  the reference's `copro_alu.sv`. The option value is renamed from `rs3` to `step-r`, since it
  now carries both step-R changes.
- Gate:
  - one command green, `results/` unchanged, the ten other tests keep their cycle and
    `ACCEPT` counts, core warning list identical, the 12 timing pairs unchanged;
  - one-off break: the destination back to x10 must fail the new test;
  - differential, alone: PASS, every pair identical, including the new test on both 32-bit
    targets;
  - footprint against the step-R run (saved first to `tools/stepR_baseline/phase1_diff_R`):
    only `cvxif_full` may change, on the two 32-bit targets, on both sides. Its three
    results must become 0x666666, 0x999999, 0xcccccc in a2.
- Documents: §6 risk 6 resolved, design doc §5 and §8, Phase-1 results §2, CLAUDE.md, SETUP
  stage table, the comments of the macro, `cvxif_full.S` and the testlist.

### 4.5 Step 10 in detail: `cdfg_id` and `job_seq` in the trace and the reports (planned 2026-12-10)

Decisions 16 and 17. Checked before planning:
- **What is wrong today.** `cdfg_events_to_csv.py` keys the per-job rows of `*_latency.csv` by
  the transaction `id`, which the core reuses (8 values), so each later job with the same id
  overwrites the earlier one. The per-job rows hold 6 of 10 delay jobs, 5 of 6 demo, 8 of 21
  class and 8 of 90 varmul. `cus_delay` lat 1 and 2 have no per-job row, and the queue wait
  and end-to-end latency of the lost jobs are reported nowhere. The `#` aggregate lines pair
  events in order and are right. 9d's varmul latency check rebuilds the pairing itself with a
  per-id FIFO.
- **What the new rows will be.** Rebuilt from today's `*_events.csv` with in-order pairing,
  all 127 jobs are complete (no kills in the full-core tests), and every existing per-job row
  reappears unchanged. `overlap.csv` comes from the commit trace, not the events, and does not
  change.
- **Where the fields come from.** The queue entry has held `cdfg_id` since 7a; no logic reads
  it. The engine slot (`run_t`) and the result buffer (`result_t`) hold neither field, so DONE
  and RESULT can print them only if they travel with the job. The queue shift copies whole
  entries; `eng_d` and `rbuf_d` are filled field by field.
- **Who reads the event lines:**
  - the equivalence stage: a byte comparison with the frozen engine
    (`autoisa_direct_ci_equiv.sh:76`);
  - the differential: `grep -F '[cdfg]'` into `.events`, then a byte comparison of Phase 1 and
    Phase 2 (`autoisa_direct_ci_phase1_diff.sh:276, 329`);
  - the converter: `EV_RE` (a `search`, which ignores a trailing suffix) and `EV_FULL_RE` (the
    rejoin of a split line, a full match);
  - the generator tests: `test_latency_matches_measured_csv` reads the first three columns by
    position; `test_data_dependent_latency_matches_measured_csv` reads `varmul_events.csv` by
    header and pairs with the per-id FIFO.

  The unit testbench measures latencies itself and runs without the trace in the one command.
  The timing flow synthesizes without `CDFG_EVENT_TRACE`.
- **Split event lines.** The core testbench prints its end-of-run message on stderr. It lands
  inside a stdout event line wherever the last buffer flush stopped. In the R.4 differential
  this happened in `autoisa_direct_ci_correctness` on all three targets and both sides, and in
  `cvxif_cdfg_varmul` and `autoisa_direct_ci_varmul`. Longer lines move the cut, so after step
  10 Phase 1 and Phase 2 split different lines, and the cut can fall inside the new suffix.
  The differential must rejoin from the full `.log.iss` before comparing: the continuation line
  has no `[cdfg]` tag.
- **Stage 2 ignores the converter's exit status** (`autoisa_direct_ci.sh:66-77`). The converter
  parses before it writes, so a failure leaves the previous run's CSVs in place, and a
  "`results/` byte-identical" gate passes without anything having been rewritten. Fixed in 10a.

**The trace format.** Every `[cdfg]` line ends with ` cdfg_id=<n> job_seq=<n>`, in this
order, after the existing fields:

```
[cdfg] ACCEPT  cyc=938 id=1 rd=13 op=DELAY lat=4 cdfg_id=1 job_seq=57
[cdfg] DISPAT  cyc=939 id=1 cdfg_id=1 job_seq=57
[cdfg] DONE    cyc=955 id=1 engine_lat=16 cdfg_id=1 job_seq=57
[cdfg] RESULT  cyc=956 id=1 cdfg_id=1 job_seq=57
```

`job_seq` numbers the ACCEPT lines from 0 (32 bits): the counter increments exactly when
`issue_valid_i` is high, and the job takes the value before the increment. An offer the engine
drops (issue into a full queue, which only the equivalence testbench's chaos phase does) keeps
its number and has only an ACCEPT line. `cdfg_id` repeats what `op` names; it is there for the
exit criterion and so a row needs no name lookup.

**10.0** This section and decisions 16-17 (commit).

**10a** The trace fields and the tooling that must accept them; no report changes.
- `cdfg_engine.sv`, everything under `CDFG_EVENT_TRACE`:
  - the counter; `job_seq` in `job_t`; `cdfg_id` and `job_seq` in `run_t` and `result_t`,
    copied in the `eng_d` and `rbuf_d` assignments;
  - the suffix on the four `$display` lines: ACCEPT from the inputs, DISPAT from `q0_cu`, DONE
    from `eng_q`, RESULT from `rbuf_q`.

  Neither field crosses the provider interface (§3.1). A build without the define is unchanged.
- `cdfg_events_to_csv.py`: `EV_FULL_RE` accepts the suffix as optional, so both formats
  rejoin; a `check` command (rules below). The `events` output does not change.
- `autoisa_direct_ci.sh`: each converter call sets `rc=1` when it fails.
- `autoisa_direct_ci_equiv.sh`:
  - the DUT lines lose the suffix before the byte comparison, anchored at the line end in the
    exact field order (`s/ cdfg_id=[0-9]+ job_seq=[0-9]+$//`);
  - `check` runs on each seed's DUT lines before the log is deleted, with its own verdict,
    `TRACE CHECK`;
  - three new mutations, each must give `TRACE CHECK`: the counter stuck; the `eng_d` copy of
    `job_seq` dropped; RESULT's `cdfg_id` read from `eng_q` instead of `rbuf_q` (*done
    differently: that one cannot fail and was replaced by dropping the result buffer's copy
    of `cdfg_id`; §0, evidence for 10a*). 12 → 15
    mutations.
- `autoisa_direct_ci_phase1_diff.sh`: `.events` built from the rejoined log lines (the
  converter's reader) with the suffix stripped on both sides (a no-op for Phase 1); `check` on
  every Phase-2 log.
- The rules of `check`, on any trace:
  1. every line ends with the suffix;
  2. ACCEPT `job_seq`s are 0, 1, 2, ... in line order;
  3. each DISPAT, DONE and RESULT names an accepted `job_seq`, with at most one of each kind
     per job, in the order ACCEPT, DISPAT, DONE, RESULT (a killed or dropped job stops early);
  4. `id` and `cdfg_id` equal those of the job's ACCEPT;
  5. DONE's `engine_lat` is its cycle minus the cycle of the same job's DISPAT;
  6. DISPAT `job_seq`s strictly increase, and so do RESULT `job_seq`s (one engine slot,
     in order).

  On a full-core log also: every job is complete, and pairing by `job_seq` gives the same jobs
  as in-order pairing per `id`. That holds only there: the equivalence stimulus has kills in
  every state, duplicate live ids and issue into a full queue.
- Gate:
  - the one command green; `results/` byte-identical, with all 8 event and latency files
    rewritten in this run (mtime);
  - the 11 full-core tests keep their cycle and `ACCEPT` counts; the core warning list is
    identical;
  - equivalence: 3 seeds identical with the same line counts (87,046 / 80,653 / 85,463),
    `check` clean on each, 15/15 mutations;
  - timing: the 12 gated lines, and the engine's flops and area (630 / 8,939 in `booth_ks`),
    identical: no hardware change;
  - unit testbench (664), contract and configuration stages unchanged;
  - one-off: the unit testbench built with the trace (`DEFINES=+define+CDFG_EVENT_TRACE`),
    `check` clean on its log (kills, the done-cycle race, backpressure);
  - one-off break: `check`'s rule 1 inverted must fail stage 2 (the `rc` wiring).

**10b** The report format: the one intended `results/` change (decision 16). No RTL change.
- `cdfg_events_to_csv.py events`:
  - runs `check` first, and writes nothing if it fails;
  - `*_events.csv`: columns `cdfg_id,job_seq` appended;
  - `*_latency.csv`: one row per `job_seq`, in `job_seq` order, columns `cdfg_id,job_seq`
    appended; the fields of an event a job never reached stay empty; the `#` aggregate lines
    computed from `job_seq` pairing.
- `test_data_dependent_latency_matches_measured_csv` pairs by `job_seq` instead of the per-id
  FIFO. `test_latency_matches_measured_csv` is unchanged (first three columns) and now sees
  every job.
- Gate:
  - the one command green; exactly the 8 event and latency files change, `overlap.csv` stays
    byte-identical; cycle counts unchanged;
  - the new `*_events.csv` without their last two columns are byte-identical to 10a's;
  - per-job rows equal the `ACCEPT` counts (10, 6, 21, 90); every per-job row of 10a appears
    unchanged; the `#` lines are byte-identical;
  - the generator tests pass (12); a second run reproduces all 9 CSVs byte for byte.

**10c** Evidence and documents.
- The differential, alone: PASS, 31/31. Footprint against the R.4 run
  (`tools/stepR_baseline/phase1_diff_R4`), with no extra run: commit traces byte-identical on
  every target and side; events identical after stripping, except each R.4 split line, which
  must be a prefix of the rejoined line.
- Documents: this plan's §0 row 10 with evidence, §4 row 10, §9 ("Events/CSV carry `cdfg_id`
  and `job_seq`"); the Phase-1 results document's CSV description; the design doc's trace
  section; CLAUDE.md (the baseline changed once, in 10b; the equivalence stage strips the two
  fields); the SETUP stage table (15 mutations); the converter's docstring; the contract doc
  where it shows the trace. Not the Phase-1 tutorial, which is the spec.

### 4.6 Steps 11-12 in detail: the protocol matrix for every CDFG (planned 2026-12-11)

Decisions 18-21. Checked before planning, at `7cfa88c6c`:
- **What the unit testbench covers today** (`cdfg_tb.sv`, 664 checks, 443 jobs). Every case is
  written for one CDFG, with its own reference (`cdfg_ref`, `vm_lat`):

  | | delay | demo | varmul |
  |---|---|---|---|
  | functional, randomized | yes | yes | yes |
  | latency checked against the table | no | no | yes |
  | kill queued / running / buffered | yes | no | running only |
  | kill in the done cycle (race) | yes | no | yes |
  | backpressure 1/2/4/8 | yes | no | yes |
  | queue-full | yes | no | no |
  | commit gate | yes | no | no |

  Mixed queues: one delay → varmul → demo sequence (section 16).
- **The contract testbench** has a hand-written model per provider (`model_latency()`,
  `model_result()`, `min_latency()`), and its dispatch run picks the job kind from the Phase-1
  opcode plus a varmul case (lines 73-104). A new CDFG needs an instance, a mux entry, a
  model and a job kind there.
- **Two writers.** `meas_lat` (§4 row 11) is not the only monitor variable written from both
  the `initial` block and an `always_ff`: `seen`, `seen_data` and `transfer_count` are too (the
  init loop, `clear_seen()`, `transfer_count = 0`). Several `clear_seen(j)` calls clear a stale
  `j` before `do_issue` assigns it; the cases still work because `seen` of a new id is 0.
- **Ids.** `id_t` is 10 bits and the monitor arrays have 1,024 entries; the run uses 443 ids.
  The new sections add about 1,000 jobs, so the ids would wrap.
- **The engine's states for a kill.** A job is queued (`q0_q`, `q1_q`), running (`eng_q`),
  in its first done cycle, or buffered (`rbuf_q`). "Done but held in the engine slot" cannot
  happen: a job starts only when the result buffer is free (`eng_take_run`,
  `cdfg_engine.sv:243`), and only the engine slot fills it, so the slot is acked in its first
  done cycle. With `result_ready` low the engine holds three jobs (rbuf, q0, q1), so
  queue-full is reachable at any latency; section 4 needs 16-cycle jobs.
- **Latency arithmetic.** The validator and `test_latency_matches_measured_csv` evaluate
  `latency` unwrapped; `test_data_dependent_latency_matches_measured_csv` at `xlen=32`. Equal
  for today's table (every latency is below 64), but an SV or C model needs one definition
  (decision 19). `eval_expr` raises on a shift above 64 even when it wraps.
- **The step-R gap** (§0, R.4 evidence): the `instr_decoder.sv` rs3 guard set back to `== 3`
  still passes every test, because the core keeps only the last of the repeated accepts.

**Outcome.** The unit testbench runs the full protocol matrix for every table index and for
mixed back-to-back CDFGs, against a reference generated from the table; the contract
testbench covers every table index through the dispatcher. A new CDFG then needs no
testbench edit except the checker `bind` (generated in step 13).

Rules for every sub-step: one commit, on `phase2-step-a-cleanup`; the one command green;
`git status --short results/` empty (no step-11/12 change touches a report); the 11 full-core
tests keep their cycle and `ACCEPT` counts; sections 1-17 of the unit testbench behave as in
the baseline (decision 20). Sections 1-17 print no line of their own (the testbench printed
only its summary when this was planned; since 11c it also prints a subtotal and the matrix,
pairs and stream lines), so that is checked on the build with `CDFG_EVENT_TRACE`: its first
1,757 event lines (443 jobs) byte-identical to the baseline's, and, from 11c on, a subtotal
line after section 17 reporting 664 checks.

**11.0** This section and decisions 18-21 (commit). Before the first code edit, baselines into
`tools/step11_baseline/` (taken at `7cfa88c6c`, the one command green in 4 min 31 s): the
unit-testbench output and its event trace (1,757 lines, 443 jobs, `check` clean), the contract
statistics lines, the equivalence lines, the timing summary, the per-test cycle and `ACCEPT`
counts with a script that compares a run against them, and the core warning list (136 lines,
unchanged since step 9).

**11a** Monitors own their variables; wider ids. No behaviour change.
- `cdfg_tb.sv`: `seen`, `seen_data`, `transfer_count`, `meas_lat`, `xfer_seq` and the monitor
  counters are written only in their `always_ff`: cleared in the reset branch (reset is held
  for 5 cycles, `cdfg_tb_main.cpp:18`) and, per id, when a job is captured
  (`issue_valid && queue_free`). `clear_seen()` and its calls, the init-loop writes and
  `do_issue_idx`'s `meas_lat[jid] = -1` go.
- `result_ready` from one continuous assignment, `rdy_rand_en ? rnd_rdy_q : rdy_man`; `set_rdy`
  writes `rdy_man`. The random source is for 11d.
- `id_t` 10 → 12 bits, the arrays sized from it; `next_id` wrapping is a `$fatal`, not a
  `check()`, so the check count keeps its meaning.
- Gate: 664 checks; the event trace of the build with `CDFG_EVENT_TRACE` byte-identical to
  the baseline (all 1,757 lines); a scratch script confirms each monitor variable is assigned
  only inside its `always_ff`.

**11b** The generated reference package (decisions 18, 19). No testbench uses it yet.
- `util/gen_cdfg_cfg.py`:
  - an expression → SystemVerilog translator over the existing grammar: every node wrapped to
    `xlen` in `logic [63:0]`; `bitlen()` as a loop function (`$clog2(x + 1)` overflows at
    all-ones); the conditional as `?:`;
  - `eval_expr` with `xlen` returns 0 for a shift by `xlen` or more instead of raising (what SV
    does); `eval_latency(c, env)`, modulo 2^64, replaces the three latency call sites
    (`gen_cdfg_cfg.py:342`, `test_gen_cdfg_cfg.py:504` and `:593`) (*amended in 11b: modulo
    2^XLEN, `eval_latency(c, env, xlen)`, and the validator requires 1..65535 cycles at XLEN
    32 and 64; see decision 19*);
  - a new output, `verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv` (`--ref-out`), written by default and
    covered by `--check`. Per table index: `cdfg_ref_result(idx, a, b, c, param, xlen)` (the
    params extracted from the field by offset and width), `cdfg_ref_latency(idx, a, b, c,
    param)` (*as built: also `xlen`, decision 19*), and the legal parameter-field values (the
    product of each param's `values`).
- `util/test_gen_cdfg_cfg.py`:
  - `test_generated_file_is_current` covers the new file, with a stale-file corruption;
  - new `test_ref_pkg_matches_eval`: a temporary Verilator testbench (the 9a lint pattern)
    compares SV with Python at xlen 32 and 64, on every table CDFG × every legal param × the
    corner operands {0, 1, all-ones, 2^(xlen-1)}, 500 draws with bit length uniform over
    0..xlen, and synthetic expressions: every operator, wrap-around, unary `-` and `~`, shifts
    by 0/31/32/33/63/64, `bitlen(0)`, `bitlen(all-ones)`, each comparison. 12 → 13 tests.
- `Flist.cdfg`: the package after `cdfg_cfg_pkg.sv`.
- Gate: `--check` clean; the unit output unchanged; `cfg.sh --mutations` 7/7.
- One-off break: the translator drops the wrap of a `>>` operand, or `bitlen`'s all-ones case;
  `test_ref_pkg_matches_eval` must fail.

**11c** The per-CDFG protocol matrix, appended as sections 18+.
- A kill-state monitor classifies each kill at the posedge that samples it (`QUEUED`,
  `RUNNING`, `DONE` = first done cycle, `BUFFERED`) into `kill_state[id]`; "done but held in
  the engine slot" is reported as an invariant violation.
- Per index, the reference package is evaluated over the legal params × the corner operands
  on the registers the CDFG reads (`CdfgCfg[idx].register_read`), which gives its minimum- and
  maximum-latency jobs.
- For every `idx` in `0..NbCdfg-1`, one `[cdfg_tb] matrix <NAME>: ...` line:
  1. functional: every legal param × the corner operands; result and `meas_lat` against the
     package (latency is new for delay and demo);
  2. kill queued, with `result_ready` low (a blocker in the result buffer, the job in q0, so
     the latency does not matter): state `QUEUED`, no result, the blocker completes;
  3. kill running: the maximum-latency job, killed at half its latency; state `RUNNING`. Needs
     a latency of at least 3, otherwise an explicit `N/A`, counted in the summary;
  4. kill in the done cycle, for the minimum- and maximum-latency job: state `DONE`, and
     `n_kill_on_done` up by one;
  5. kill buffered: state `BUFFERED`;
  6. after each kill, a functional job on the same CDFG (the provider is usable again);
  7. backpressure 1/2/4/8: the result held stable, exactly one transfer, data and latency
     right;
  8. queue-full with `result_ready` low: three jobs held, a fourth offer not captured; on
     release three results in issue order and `queue_free` back;
  9. commit gate: no result for the maximum latency + 10 cycles; then commit, then the result;
  10. randomized: at least 100 jobs, params from the legal values, operands with bit length
      uniform over 0..32.
- A summary line: kills per state, `N/A` count, CDFGs covered. The header comment is updated.
- Gate: 0 failed, every state reached for all three CDFGs, the new check count recorded; the
  subtotal after section 17 reports 664 checks and the first 1,757 trace lines are unchanged;
  `check` clean on the whole trace.
- One-off breaks (restored from git, sha256 checked); each must fail 11c and pass the baseline
  testbench, which shows sections 1-17 miss it:
  - `cdfg_prov_demo` ignores `abort_i` (no demo job is killed today);
  - `cdfg_prov_delay` one cycle late at `lat_sel` 0 (no delay latency is checked today).

**11d** Mixed back-to-back CDFGs.
- Every ordered pair `(i, j)` of indices, `i == j` included (9 pairs today), issued back to
  back: both results, both `meas_lat`, transfer order (`xfer_seq`).
- A randomized mixed stream: 300 jobs, index, param and operands drawn as in 11c, issue gaps
  of 0-3 cycles, `result_ready` from the random source (low about a quarter of the cycles);
  every result, latency and the transfer order checked at the end from the monitor arrays.
- Gate: as 11c. The §9 matrix criterion becomes true.
- One-off break: `cdfg_dispatch` routes `p_ack` by `idx_i` (the next queued job) instead of
  `!p_idle`. Every pair with `i != j` and the stream must fail; the `i == j` pairs pass.
- *As built (§0 evidence):* the stream also has, one gap in eight, 32-95 idle cycles followed
  by two jobs in consecutive cycles (with 0-3 cycles a job never arrived as the head left);
  the break above fails single jobs too, so the engine push testing `q0_q` instead of
  `q0_d` was used.

**11e** Documents: §0 row 11 with evidence, §4 rows 11-12, §9, the hand-edit list below the
§4 table (the unit testbench needs only the checker `bind`); CLAUDE.md (check count,
`cdfg_ref_pkg.sv` among the generated files never edited by hand, 13 generator tests); the
SETUP stage table; the contract doc where it names the unit testbench's cases.

**12a** The contract testbench through the dispatcher, for every index.
- `cdfg_provider_contract_tb.sv`, `+DUT=dispatch`: `idx` drawn uniformly over `NbCdfg`, the
  params from the legal values, the operands from a bit-length-uniform scrambler, the model
  from `cdfg_ref_pkg` (status 0 while every `status_width` is 0); `+IDX=n` restricts the run
  to one index. The draw happens only in dispatch mode, so the ref, delay, demo and varmul
  runs keep their random streams and their statistics lines. The dispatch line changes
  (expected, as in 9c) and reports the minimum, maximum and number of distinct latencies per
  index. The header's "a new provider needs" paragraph becomes: nothing; a standalone `+DUT=`
  run is optional.
- `autoisa_direct_ci_provider_contract.sh`: the package in the file list; a `legal_run
  dispatch` with `+IDX=i` for every index, the count taken from the table.
- Gate: 5 + 3 = 8 PASS lines, 8/8 mutations; the four other statistics lines identical; each
  per-index line shows aborts while running and while held, and late acks.
- One-off break: `cdfg_prov_demo` wrong at `lat_sel` 3; demo's `+IDX` run must fail.
- *As built (§0 evidence):* the table size comes from the built testbench (`+NB_CDFG`); the
  dispatch run's `latmin` / `lat16+` floors became per-index floors, with latencies reported,
  not gated; the draws come from a hash of a cycle counter and the old job-kind draw
  (`dx_coin`), not from a new `$urandom`.

**12b** A CV-X-IF issue checker in the core simulation (decision 21; optional).
- First: Verilator 5.008 must accept, in the core build (`--lint-only` on the core file list),
  a compilation-unit `bind cvxif_example_coprocessor` whose ports take single struct fields
  (`cvxif_req_i.register.rs_valid`, `cvxif_resp_o.issue_resp.register_read`) and whose only
  parameters are widths. Otherwise the checker is instantiated inside
  `cvxif_example_coprocessor.sv` under the same `ifdef`.
- `core/cvxif_example/cvxif_issue_checker.sv`, the whole file inside
  `` `ifdef CVXIF_ISSUE_CHECK `` (Yosys, the timing flow and other builds see nothing). The
  Makefile's `copro_src` glob (`Makefile:234-235`) picks it up; the file lists do not change.
  Rule: on `issue_valid && issue_ready && issue_resp.accept`, each `register_read[i]` needs
  `rs_valid[i]`, else `$fatal` with `CVXIF ISSUE VIOLATION`.
- `+define+CVXIF_ISSUE_CHECK` in the `--isscomp_opts` of `autoisa_direct_ci.sh` and
  `autoisa_direct_ci_phase1_diff.sh` (the Phase-1 side has no checker file).
- Gate: 11/11 `SUCCESS` with cycles and `ACCEPT` unchanged; the CSVs identical (the checker
  prints nothing); the core warning list compared; the timing summary unchanged. Then, committed
  and alone, the differential: 31/31, summary identical to `tools/step10_baseline/phase1_diff_10c`.
- One-off breaks, the reason for this sub-step: the `instr_decoder.sv:68` guard back to
  `== 3` must now fail `cvxif_full` on cv32a65x with `CVXIF ISSUE VIOLATION` (R.4 found it
  passing); the coprocessor's CDFG guard (`cvxif_example_coprocessor.sv:108`) back to `== 3`
  must fail `cvxif_cdfg_rs3_raw` at the checker instead of the cycle limit.
- *As built (§0 evidence):* the Makefile's `copro_src` glob is unused, so the file is listed
  in `core/Flist.cva6`; the width comes from `$bits` of the bound port (Verilator 5.008 does
  not resolve the type parameter in a bind); the guard break fails `cvxif_cdfg_rs3_raw` and
  `cvxif_add_rs3_rtype` (both in the one command) but not `cvxif_full`, whose rs3
  instructions never issue with rs3 pending.

**12c** Documents: §0 row 12 with evidence, §4 row 12, a note under the R.4 evidence that the
gap is closed, the hand-edit list (the contract testbench needs nothing); the contract doc
(`+IDX`, what a new provider needs); the design doc §5 (the issue checker); SETUP (PASS lines,
the define) and CLAUDE.md.

**Steps 13-15**: planned in detail in §4.7.

### 4.7 Steps 13-15 in detail: generator v1, the "Adding a CDFG" document, the results (planned 2026-12-11)

Decisions 22-24. Checked before planning, at `55c0d0b46`:
- **The hand-edit list below the §4 table is complete.** Every file outside the table, the
  provider and the generated files that names `varmul` (the last CDFG added) is on it; the
  only others are the header comment of `run_autoisa_direct_ci_all.sh` and the contract
  script's optional standalone `legal_run varmul`. What each entry becomes:

  | Hand edit today | After step 13 |
  |---|---|
  | `<mnemonic>_cls` macro in `cvxif_macros.h` | generated |
  | ids 4-7 written into `cvxif_cdfg_class_illegal.S` | generated (the free ids) |
  | provider lines in `core/Flist.cva6`, `core/Flist.cva6_gate`, `Flist.cdfg` | generated (marked blocks) |
  | `RTL=(...)` in the contract and equivalence scripts | read from the generator at run time |
  | `ack_bcast_<name>` mutation in the equivalence script | generated at run time |
  | checker `bind` in three testbenches (identical text in all three) | generated include |
  | `SHORT` entry in `cdfg_timing.py` | one prefix rule |
  | a randomized C test per CDFG | one table-driven C test (decision 22) |
  | `test_table_values` expected values | stays: a deliberate golden record |
  | directed `.S` with VEC lines, its CSV step, `TESTS`, testlist, `P2ONLY32`, `DATA_DEPENDENT_TESTS` | stays; documented in step 14 |
- **The schema needs no revision** (§4 row 13: "revised once the third provider exists"):
  `varmul` needed only `bitlen()`, added in 9a. No entry packs two parameters yet, so the
  `.insn` template's `(name << lsb)` form and the references' extraction of a parameter at
  `lsb != 0` have never been exercised; step 13 adds a test for them, and step 14's
  throw-away entry runs them through the core.
- **The differential** swaps `core/Flist.cva6` and `core/Flist.cva6_gate` as whole files
  (`SWAP_PATHS`, the `OUTSIDE` check), so generated blocks in them do not affect its Phase-1
  side. The tests under `verif/tests/` are shared by both sides.
- **The full-core tests are built** with `-nostdlib ... -lgcc` and no optimization flag
  (`common_test_config_lgcc`); `.S` tests go through cpp (`cvxif_macros.h` is
  `#include`d). A generated header must therefore not start comment lines with `#` followed
  by table text (`# if ...` would be a directive).
- **Verilator 5.008** (steps 11-12): a bound module's type parameter is not resolved inside a
  `bind` (widths only), and an unread `$urandom` draw is removed, which changes every other
  random stream of the contract testbench. Neither changes here: the binds keep their text.

**Outcome.** A new CDFG needs its table entry, its provider, the generator run, its golden
values in `test_table_values`, and a directed test with its CSV. Step 14 shows it by adding a
throw-away entry with only the new document; step 15 reports Phase 2 against §9.

Rules for every sub-step: one commit, on `phase2-step-a-cleanup`; the one command green;
`git status --short results/` empty; the existing full-core tests keep their cycle and
`ACCEPT` counts; sections 1-17 of the unit testbench unchanged (decision 20); frozen
references never edited; the differential never alongside the one command.

**13.0** This section and decisions 22-24 (commit); the CLAUDE.md sentence on the two rs3
guard breaks corrected (the coprocessor's CDFG guard was tried on `cvxif_cdfg_rs3_raw` only).
Before the first code edit, baselines into `tools/step13_baseline/`: the one command's log,
the unit output and its event trace, the contract and equivalence lines, the timing summary,
the per-test cycle and `ACCEPT` counts with a script that compares a run against them, the
generator-test notes, and the `.text` bytes of the linked full-core tests and of every
`cv_xif/*.S` assembled on its own.

**13a** Generated assembler macros and free ids.
- `util/gen_cdfg_cfg.py`: `insn_template()` takes an argument prefix, so the macro body is the
  `--list` template with `\`-prefixed arguments (one source). New output `--macros-out`,
  default `verif/tests/custom/cv_xif/cvxif_cdfg_macros.h`: per CDFG `.macro <mnemonic>_cls rd,
  <operand registers in table order>, <parameter names>` (the argument convention
  `test_class_macros_assemble` already uses) with its `.insn` line; `CDFG_FREE_IDS` (the
  configurable ids the table does not use, today `0x4, 0x5, 0x6, 0x7`) and
  `CDFG_NB_FREE_IDS`. Comments are `//` only.
- `cvxif_macros.h`: the hand-written class macros are replaced by `#include
  "cvxif_cdfg_macros.h"`; the legacy macros stay. `cvxif_cdfg_class_illegal.S`: cases 1-4
  become `.irp id, CDFG_FREE_IDS` with a `.set` case counter, under `#if CDFG_NB_FREE_IDS >
  0`; cases 5-7 unchanged. The table's header comment (`mnemonic`) is updated.
- Generator tests: `test_generated_file_is_current` covers the header (stale, missing);
  `test_class_macros_assemble` now checks the generated macros; new `test_packed_params`: a
  synthetic table (the committed one plus a CDFG at id 4 with two parameters, one at
  `lsb != 0`) whose macros, rendered into a temporary directory, assemble to the right
  encoding for every parameter combination, and whose SV reference extracts the parameters as
  `eval_expr` does (Verilator, as in 11b). 14 generator tests.
- Gate: the `.text` bytes of every `cv_xif/*.S` and of the linked tests identical to the
  baseline (this covers the `.irp` rewrite); `--check` clean; the one command green.
- One-off break: the template packs the second parameter one bit too high; `test_packed_params`
  must fail and `test_class_macros_assemble` pass (the new test adds coverage).

**13b** C reference header and the table-driven C test (decision 22).
- `c_expr(text, names)`, the C counterpart of `sv_expr`: native `cdfg_reg_t` arithmetic
  (`uint32_t` or `uint64_t` by `CDFG_XLEN`, default `__riscv_xlen`), a cast after every
  operation, `cdfg_shl()` / `cdfg_shr()` giving 0 for a shift of `CDFG_XLEN` or more (C leaves
  it undefined), `cdfg_bitlen()` as a loop, constants as `(cdfg_reg_t)0x...ULL` of the value
  modulo 2^64, unsigned comparisons, `?:`. Modulo 2^XLEN, as decision 19 requires.
- New output `--c-out`, default `verif/tests/custom/cv_xif/cvxif_cdfg_ref.h`: the API of
  `cdfg_ref_pkg` without its `xlen` argument (`CDFG_NB`, `CDFG_IDX_<NAME>`,
  `cdfg_ref_result()`, `cdfg_ref_latency()`, `cdfg_nb_param_vals()`, `cdfg_param_val()`,
  `cdfg_name()`), and under `#ifdef __riscv` `cdfg_exec(idx, k, rs1, rs2, rs3)`: one `asm
  volatile(".insn r NMADD, ...")` per legal parameter value (the parameter must be a literal).
- New test `verif/tests/custom/cv_xif/autoisa_direct_ci_table.c`: for every index and legal
  parameter value, the corner operands {0, 1, all-ones, top bit} on the registers it reads (all
  combinations) and 8 draws with a bit length uniform over 0..32; `cdfg_exec()` against
  `cdfg_ref_result()`; exit 0 or 100 + failures. About 400 jobs today. Listed in
  `testlist_cvxif.yaml`, `TESTS` (12 full-core tests), `P2ONLY32`, and the header of
  `run_autoisa_direct_ci_all.sh`. It writes no CSV.
- Generator tests: `test_generated_file_is_current` covers the header; new
  `test_c_ref_matches_eval` compiles it with the host `cc` at XLEN 32 and 64 and compares it
  with `eval_expr` on the vectors of `test_ref_pkg_matches_eval` (the builder moves into a
  helper with its draw order kept, so that test's note does not change) plus `SYNTHETIC`
  through `c_expr`; `test_packed_params` gains the C side. 15 generator tests; the host `cc`
  becomes a stage-4 requirement.
- Gate: 12/12 `SUCCESS`; the 11 other tests keep their cycles and `ACCEPT` counts; the CSVs
  identical; the new test's cycle count recorded; `--check` clean.
- One-off breaks: `c_expr` emitting a plain `<<` must fail `test_c_ref_matches_eval`;
  `cdfg_prov_demo` wrong at `lat_sel` 3 must fail `autoisa_direct_ci_table` through the core.

**13c** File-list blocks, the provider list, the bind include, `SHORT` (decision 23).
- The provider lines of `core/Flist.cva6`, `core/Flist.cva6_gate` and
  `verif/tb/cvxif_cdfg/Flist.cdfg` sit between a begin and an end marker, in each file's own
  comment style and path prefix (`${CVA6_REPO_DIR}/core/...`, `core/...`). The generator
  rewrites only the lines between them; a missing or repeated marker is an error; `--check`
  covers the blocks.
- `--providers` prints `idx name provider path` per table entry. The contract and equivalence
  scripts build their RTL lists from it (each provider once). The equivalence mutation list
  becomes the static mutations up to `start_route`, one generated `ack_bcast_<name>` per entry,
  and the static mutations from `trace_done` on, so its 31 lines stay byte-identical.
  `late_done_*` stay written by hand (they break one provider's internals).
- New output `--binds-out`, default `verif/tb/cvxif_cdfg/cdfg_prov_binds.svh`: one `bind` per
  provider module (not per entry), today's text exactly (`i_contract_chk`,
  `NAME("<provider>")`, which the mutations match). The three testbenches include it. First
  check that Verilator 5.008 finds an include next to the including file; otherwise the three
  builds get `-I`.
- `cdfg_timing.py`: the three provider entries of `SHORT` become one rule,
  `i_cdfg_engine.i_provider.i_bank.i_` to nothing, before the `i_cdfg_engine.` rule. Expected
  and recorded: `demo.` reads `cdfg_demo.` in the stage-6 output and
  `pd/cdfg_timing/README.md`.
- Generator tests: `test_generated_file_is_current` covers the bind include, a corrupted block
  and a missing marker. Still 15.
- Gate: the file lists' `git diff` shows only the marker lines; the unit output (3,069 checks,
  subtotal 664, event trace), the contract lines (8 PASS, 8 mutations) and the equivalence
  lines identical; timing figures identical (names aside); the one command green. Then,
  committed and alone, the differential: 31/31, identical to
  `tools/step10_baseline/phase1_diff_10c` apart from the new Phase-2-only test.

**13d** Documents: §0 row 13 with evidence, §4 row 13, the hand-edit list cut to what remains
(the input to step 14); CLAUDE.md (the generated files, 12 tests, 15 generator tests,
`--providers`); SETUP (stage 2, the host `cc` in stage 4); design doc §8; contract doc §7 (the
bind include); the timing README (the short names).

*13a-13d done (2026-12-11); evidence, figures and the deviations from this plan in §0.*

**14** `AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`, validated (decision 24).
- **14.0** (added 2026-12-11, after 13d found the gap; done). The two latency tests of
  `util/test_gen_cdfg_cfg.py` read each parameter from its bits of the parameter field, as
  the trace prints it, and require every combination of the values of the parameters the
  latency names; tested on synthetic two-parameter measurements. Test-only: no trace, CSV or
  `results/` change. Without it the walk's `addsh` would fail a known check.
- **14a** The document, for an engineer who knows SystemVerilog and RISC-V but not this
  project: prerequisites; numbered steps (table entry; provider, with contract C1-C6 and how
  latency is counted; generator; golden values; directed test with VEC lines and its CSV step,
  `TESTS`, testlist, `P2ONLY32`, `DATA_DEPENDENT_TESTS`; the one command; committing the new
  CSV baseline); what each stage checks for the new entry and which counts change and which
  must not; the limits (7 ids, 2 parameter bits with rs3, `status_width` 0, FPU targets, latency
  1..65535, timing at most 0.9 of the multiplier); troubleshooting. It leads with the rule that
  a CDFG with parameters or a data-dependent latency needs a directed test and its CSV
  (`test_latency_matches_measured_csv`, `test_data_dependent_latency_matches_measured_csv`).
  CLAUDE.md points to it. Commit.
  *Done (2026-12-11).* Its worked examples are the committed entries (`delay`, `cdfg_demo`,
  `varmul`) and placeholders, not `addsh`, so that the walk applies it rather than copies it.
  Beyond the list above it gives the golden-value formulas (checked against the three
  committed entries), a command that records the full-core cycle counts before and after,
  the expected `git status`, and the testbench bounds that limit a long latency in practice
  (the unit testbench's mixed stream, the contract self-test's per-index floors, the
  full-core 2,000,000-cycle limit). What it expects of stages it has not seen run with a
  fourth CDFG (the standalone contract lines, the equivalence seed lines) is marked
  "expected", for the walk to confirm. The table's header comment now lists every generated
  output and points to the document.
- **14b** The walk, on a local branch `scratch/step14-walk` from the 14a commit, in the main
  checkout: a throw-away entry `addsh` (id 4, `cdfg_prov_addsh`, rs1 and rs2, parameters `sh`
  and `dly` of 2 bits each, `reference: "(a + b) << sh"`, `latency: "1 + (dly << 1)"`,
  `status_width: 0`), chosen for what no entry reaches today: id 4 (the illegal-id test), two
  packed parameters, a latency set by a parameter. The document's steps are followed
  literally; every action it did not prescribe is logged as a document defect. Expected: the
  one command green with the new index in every stage (unit matrix, `+IDX=3`,
  `ack_bcast_addsh`, a timing pair, free ids 5-7, the table C test with packed parameters
  through the core). Diff, log and defects into `tools/step14_walk/`; then back to
  `phase2-step-a-cleanup`, the branch deleted, and the next one command checked to have
  rebuilt (3 CDFGs, 12 tests).
  *Done (2026-12-11), by a fresh agent (the user's choice; it had only the document, the
  `addsh` specification and the rules), in about 43 minutes. Not green as the document stood:
  four step-6 runs, the first three stopped at stage 2, 4 and 6 by three fixes the document
  did not prescribe; the fourth run and the step-7 rerun were green and identical. In every
  stage the new index appeared as the document said (unit 3,069 -> 3,899 checks with sections
  1-17 still 664; `idx 3 ADDSH`; `ack_bcast_addsh`; 15 timing pairs; free ids 5-7;
  `autoisa_direct_ci_table` 408 -> 792 jobs); the other ten tests kept their cycles and no
  existing CSV changed. 14 defects (4 major, 10 minor), in `tools/step14_walk/defects.md`;
  three are bugs outside the document:*
  - *`cvxif_cdfg_class_illegal.S` still expected 6 traps (`li t2, 6`): 13a generated its list
    of free ids but not the count, so any new CDFG failed it (tohost 8).*
  - *`util/test_gen_cdfg_cfg.py` put its synthetic CDFGs on ids 4 and 5, and 14.0's checks
    assumed no committed CDFG has two parameters; the runner died on the first exception.*
  - *The timing check's sanity rule (slowest register group at least 0.85 of the
    whole-design delay) rejected a provider within budget whose deepest logic went only to
    `result_o` (778 / 937 ps = 0.83), with a message blaming an ABC run that had reported a
    delay. The agent registered the result to pass.*

  *Back on `phase2-step-a-cleanup` the branch was deleted (its commit kept as a patch in
  `tools/step14_walk/`) and the one command rebuilt to 3 CDFGs and 12 tests, green, every
  cycle count as before the walk (`cvxif_cdfg_class_illegal` 2,316, which a core still
  holding `addsh` would fail). The output folder is never cleaned, so the walk's
  `cvxif_cdfg_addsh` log was still listed by the document's cycles loop (defect 15).*
- **14c** The defects fixed on `phase2-step-a-cleanup` (document, generator, scripts), each
  gated by the one command; the changed steps walked again if the fixes are substantial.
  *Fixes committed (2026-12-11):*
  - *`cvxif_cdfg_class_illegal.S`: case 8 expects `CDFG_NB_FREE_IDS + 2` traps; its header
    no longer names today's ids, so a new CDFG needs no edit there (code bytes unchanged).*
  - *`util/test_gen_cdfg_cfg.py`: the synthetic CDFGs take the lowest free ids
    (`_make_room`, which drops entries from the table's end, never `delay`, `cdfg_demo` or
    `varmul`, when fewer are free) and are selected by name; the negative cases also run on a
    full table (`_full_raw`, 7 CDFGs) and `test_packed_params` also builds its table from
    one; the synthetic CSV rows use the CDFGs' own ids; an exception fails only its test.
    Checked with the committed table plus `addsh` and with a full 7-entry table.*
  - *`pd/cdfg_timing/cdfg_timing.py`: decision 25. Same numbers, outputs and 12 pairs as
    before; a group whose ABC run reports nothing (a script without `stime -p` for `varmul`'s
    `b_q`, not its slowest group) is now "cannot be judged" where the 0.85 rule passed it,
    and the walk's register-to-output `addsh` passes at 0.114.*
  - *The document: the `find -newer` cycles loop and `tools/cdfg_add/` (defects 15-16); the
    test frame with parameter arguments; `TESTS` appended; the stage table corrected
    (`(N CDFGs)` lines, `idx` is the table index, `ack_bcast_<short>`, the `[cdfg_report]`
    lines, the engine and issue-path lines of stage 6); step 7 reordered (descriptions, then
    the rerun with the new CSVs copied and compared, then the file list, without
    `cvxif_cdfg_class_illegal.S`); the actual counts of CLAUDE.md and how to count the table
    test's jobs; an optional 10-second timing run after the generator; three troubleshooting
    rows. The provider contract's checklist names the same template, `cdfg_prov_delay.sv`;
    the timing README states the new rule and that a provider's output paths are judged in
    `cdfg_engine`.*
  - *Re-walk: a fresh agent, from the 14c commit, the same `addsh`; it must be green at its
    first step-6 run.* *Done (2026-12-12), branch `scratch/step14c-walk`, about 25 minutes.
    The criteria were written down before it started (`tools/step14c/rewalk_criteria.md`):
    validated if the first step-6 run is green and nothing changes beyond the document's file
    list; "only minor wording defects: fix them in 14d, no third walk"; an unprescribed code,
    test or script edit or a failed first run: back to 14c. The first two held. First step-6
    run green (6 min 07 s); the rerun reproduced
    every cycle count and both new CSVs (`cmp`). Its diff was exactly the 21 files of step
    7.3, in `util/test_gen_cdfg_cfg.py` only the `want` entry, and
    `cvxif_cdfg_class_illegal.S` untouched. Its provider computes `result_o` from registers in
    the same cycle, the design the 0.85 rule rejected: 0.114 / 0.076 / 0.074 of the
    multiplier, the path into `engine.rbuf_q` 0.84 ns, 15 pairs. Every stage showed the entry
    as the document says (unit 3,069 -> 3,899 checks with sections 1-17 still 664, `idx 3
    ADDSH`, `ack_bcast_addsh`, free ids 5-7, `autoisa_direct_ci_table` 408 -> 792 jobs and
    120,651 -> 249,508 cycles, `cvxif_cdfg_class_illegal` 2,316 -> 2,112); the other ten tests
    and every existing CSV unchanged. 11 defects, all document text. The walker rated one
    major (D7: the document's own current numbers, "12 today" and "408", go stale after an
    addition), so the rule as written did not cover the result; D7 concerns the document after
    an addition, not whether its steps work, and was judged a text fix for 14d without a third
    walk (one remains an option). Afterwards the branch
    was deleted (its commit kept as a patch in `tools/step14c_walk/`) and the one command
    rebuilt to 3 CDFGs and 12 tests, output identical to the 14c run.*
- **14d** Documents: §0 row 14 with evidence, the §9 box, pointers from the Phase-1 documents
  and CLAUDE.md.
  *Done (2026-12-12).* The re-walk's 11 defects: the pass check is a `grep -c` of the marker
  (a CSV list follows it); `<path_var>` stays literal; the testlist entry is appended; the
  stage table names the unit testbench's rebuild lines and the `+IDX` run's two statistics
  lines; what to do after a failed run; step 7.1's two script headers only with a directed
  test, and the constant-latency file list; a commit subject. The numbers that go stale when a
  CDFG is added were removed rather than added to step 7.1: the document, SETUP §1, the
  contract §6 and the design doc now give counts per table entry, with the values of the
  three Phase-2 CDFGs labeled as such, so a new CDFG needs no SETUP edit (it left the step-7.3
  list) and step 7.1 names the three counts of CLAUDE.md by their text. The tutorial, the
  design and results documents and SETUP point to the document (CLAUDE.md did since 14a).
  These fixes were not walked: among them the step-7.3 list (now 20 files, without SETUP),
  the place of the testlist entry, the conditional script headers and the CLAUDE.md patterns.

**15** `AUTOISA_DIRECT_CI_PHASE2_RESULTS.md`, in the form of the Phase-1 results: status and
the one command per stage; latencies through the core; the differential; each §9 criterion
with its evidence (command, figures, file); the files Phase 2 added or changed; known limits
and follow-on work (the NMADD class and FPU targets, 7 ids, `status_width` unexercised, the
equivalence stage drives only the Phase-1 CDFGs, decision 15 departs from upstream, the limits
of the timing method). All figures from fresh runs at the final commit (the one command, then
the differential alone), none copied from §0. The last §9 box; §0 row 15; CLAUDE.md.
*Done (2026-12-12).* Both runs at `a27e7132c`, logs in `tools/step15/`. The one command was
green with every cycle count unchanged; the differential passed with a summary identical to
step 13c's. Two CSVs mix CDFGs: `varmul_latency.csv` holds 90 job rows, 84 of them `varmul`,
and `cdfg_latency.csv` 6, 5 of them `cdfg_demo` (the rest are `delay` jobs of the same test).
Stage 2's trace check covers the four traces that give CSVs. On the 64-bit target only
`cus_delay` reaches the coprocessor. Also corrected: the timing README named the engine as today's worst (0.763);
it is `cdfg_prov_demo` (0.776). The Phase-1 results now point to this document, and their two
rs3 notes say what `autoisa_direct_ci_table` covers and what it does not.

**After 15: the third walk** of the document (2026-12-12, at the user's request). The guide as
fixed in 14d, at `f5fbcec5c`, walked by a fresh agent with the rules and the `addsh` entry of
the 14c re-walk. The criteria, written before the walk: the first step-6 run green; `git status`
before the commit exactly the step-7.3 list, with only the edits the document prescribes; no
defect rated blocker or major. All three held. The first step-6 run passed (4 min 39 s) and the
rerun reproduced its cycles and both new CSVs. The commit held exactly the 20 listed files: in
`util/test_gen_cdfg_cfg.py` only the `want` entry, in CLAUDE.md only the three counts, the
testlist entry appended with `<path_var>` literal, the subject as the document gives it. Every
stage showed what the 14c re-walk showed: unit 3,069 -> 3,899 checks (664 unchanged), `idx 3
ADDSH` and its `+IDX` run, `ack_bcast_addsh`, 15 timing pairs (`addsh` 0.114 of the
multiplier), free ids 5-7, `autoisa_direct_ci_table` 408 -> 792 jobs, `cvxif_cdfg_class_illegal`
2,316 -> 2,112 cycles, nothing else changed. The walker once ran a command whose glob matched a
folder it was told not to read; the permission system refused it and nothing was read.
The 10 defects, all minor, were fixed in the commit that records the walk:
- the stage-1 build lines are not a reliable difference (D1), and step 6 now gives a log
  comparison that leaves them out, and says what the cycle diff must show (D6);
- the directed test needs only the combinations of the parameters the latency names (D2);
- which latency test's note changes, and what its "(cdfg, lat_sel) points" count (D3);
- CLAUDE.md writes the unit check count with a thousands comma (D4);
- three descriptions still named the three-CDFG table outside step 7.1's list: the header
  comment of `autoisa_direct_ci_table.c` (now the per-combination formula, with the Phase-2
  count labeled), the timing README's worst-ratio sentence (now points to `out/summary.md`,
  with the Phase-2 figures labeled) and SETUP's stage-2 row (D5);
- every line of the contract stage's dispatch run changes, and the existing `+IDX` runs do not
  (D7);
- the run times are given once, in step 0, from the measured runs, and in CLAUDE.md (D8);
- step 0 records the table test's job count, and step 7.1 checks the new count against the
  formula (D9);
- the cycle files are sorted by name, so the new test's line is not last there (D10).
These fixes were not walked. Records: `tools/walk3/` (log, defects, patch),
`tools/step15/walk3_criteria.md` (criteria and verdict).

## 5. Second ("structurally different") CDFG candidates

The existing demo is a fixed 3-stage mul/add/xor graph. The new CDFG should differ in *shape*, not just constants:

- **Variable-latency / data-dependent loop** (e.g. popcount-accumulate or iterative bit-reverse): exercises non-fixed latency and abort mid-run.
- **Different operand arity** (e.g. 2-operand, 1-result with a `status` flag such as overflow): exercises `operand_bindings` and `result_meta` beyond 3-operand/no-status.
- **Wider parallel fan-out/reduce** (e.g. 4-lane SAD / dot-product reduction tree).

**Chosen: the variable-latency provider first (§7.2).** A 2-operand provider with `status` is optional afterwards.

## 6. Risks and how to handle them

1. **Protocol regression during the engine refactor.** *Outcome (step 3): none found; the
   refactored engine is cycle-identical to Phase 1 under random stimulus (§0).* Original risk: kill-wins-same-cycle, DONE-state kill,
   HOLD-under-backpressure and commit-at-issue are subtle in the current FSM. Mitigation: step 8
   gate; keep the Phase-1 unit TB unchanged until the refactor passes it as-is.
   Known hazards found while writing the contract (stale `killed` flag vs. `abort_i`, unreachable
   `E_HOLD`, `DONE` trace on a level signal) are listed in §0 and in the contract doc §5.
2. **Opcode / bit budget.** Settled in step 2 (§7.1): NMADD opcode, 7 usable ids, 7 parameter bits for <=2-operand CDFGs and 2 for 3-operand ones. Remaining exposure: the class sits in the FP R4 opcode space, so it only works on targets without the F extension (true for `cv32a65x`, and already true of Phase-1 `cus_mac` / `cus_cdfg_demo`). Class-encoded instructions run through the real core since step 7d.
   *Made precise after step 8 (2026-12-10); left as it is and documented.* This depends on the
   FPU, not on XLEN. On any core with floating point, `core/decoder.sv` decodes the four R4
   opcodes as floating-point instructions while `mstatus.FS` is not Off, and only illegal
   instructions are offloaded. Every class-encoded CDFG is affected, two-operand ones too,
   and so are `cus_cdfg_demo` and `cus_mac`; only `cus_delay` (CUSTOM-3) reaches the
   coprocessor there. The instructions silently execute as `fmadd`-family operations. With
   `FS` = Off they are illegal and do reach the coprocessor, but then the program cannot use
   the FPU; the BSP's `crt.S` turns `FS` on. The way out is the one in §7.1: add one custom
   opcode (e.g. CUSTOM-2, which the decoder does not decode today) to the R4 rs3 list in
   `decoder.sv` and move the class there. That is a core change that reverses this step-2
   decision. **Revisit before step 9** if CDFGs must run on a core with an FPU (e.g. a
   Linux-capable cv64a6) or if 7 ids will not be enough. Step 9 is the cheapest point, since
   every CDFG and test written in the current encoding adds to the move. Otherwise revisit it
   after Phase 2.
   *Decided 2026-12-10 (decision 12): keep NMADD for the rest of Phase 2.*
3. **rs3 forwarding bug** (known limitation in Phase-1 results §2): randomized full-core tests
   of any rs3-using CDFG remain flaky. Out of scope for Phase 2: the new provider uses <=2 operands and rs3-using CDFGs (`cdfg_demo`) stay verified engine-direct for randomized tests.
   *Found in step 7d, not fixed:* a likely cause sits in the coprocessor, not the core. On
   `cv32a65x` the coprocessor gets `NrRgprPorts = 6`, so its `NrRgprPorts == 3` guards are
   false and it never waits for `rs_valid[2]`; the core stalls on the pending rs3 and presents
   the instruction again, and the coprocessor accepts it again (design doc §5, "rs3 gating").
   A fix would be a decision of its own: it changes when `cus_cdfg_demo` and `cus_mac` issue.
   *Confirmed 2026-12-10* by the reproducer `cvxif_cdfg_rs3_raw.S` (disabled in the testlist;
   design doc §5).
   - On cv32a65x, on the Phase-1 and the Phase-2 RTL alike, `cus_cdfg_demo` with its rs3
     behind a long divide is accepted nine times and computes with rs3's old value. In the
     second run the core hangs.
   - `cus_mac` drops rs3 altogether there.
   - On cv32a60x every case passes.

   The likely fix mirrors Phase 1's core fix (design doc §6): test `NrRgprPorts /
   NrIssuePorts == 3` in the coprocessor, or pass that number from `ariane.sv`. Once fixed,
   the reproducer is the regression test: enable it and add it to the one command.
   *Decided 2026-12-10 (decision 14): fixed in a step of its own after step 9.* The coprocessor
   receives only `NrRgprPorts`, not `NrIssuePorts`, so the fix inside `core/cvxif_example/`
   is likely `>= 3` guards, as `cdfg_engine.sv` already has; that is planned with the step.
   *Fixed in step R (2026-12-10, §4.4):* the nine guards test `>= 3`. `cvxif_cdfg_rs3_raw` is a
   regression test in the one command and a pair of the differential, whose Phase-1 reference
   gets the same fix. Randomized full-core tests of `cus_cdfg_demo` are now possible; none is
   written yet.
4. **Timing/area of the dispatch mux** is irrelevant for simulation but should be noted for
   later synthesis; keep provider outputs registered.
5. **Scope creep.** Runtime interpretation of arbitrary graphs and multi-engine concurrency are
   explicitly out of scope (per the configuration plan).
6. **`ADD_RS3_R` destination** (found 2026-12-10 after step R, fixed in step R.4, not an rs3
   fault).
   The upstream example's `cus_add_rs3_rtype` (CUSTOM-3, funct7 4) reads rs3 from its rd field,
   and `copro_alu.sv` writes the result to a fixed x10. The core's decoder takes the rd field
   as the destination, and its scoreboard keeps that until the result arrives with x10
   (`scoreboard.sv:215`). A dependent instruction issued in between reads stale or wrong
   values, and the outcome depends on timing (step-R evidence). Present on both 32-bit
   targets, on Phase 1 and Phase 2 alike, and upstream. Only `cvxif_full.S` runs it, without
   checking values. Options, for a decision:
   - change nothing, and record the instruction as one to use only without dependent
     neighbours;
   - write the result to the rd field, which changes the upstream instruction's meaning;
   - make the core's decoder name x10 for this encoding, a core change outside
     `core/cvxif_example/` that the differential's precondition refuses.

   None blocks the CDFG work: no CDFG uses this instruction.
   *Decided 2026-12-10 (decision 15): the coprocessor writes the rd field. Done in step R.4
   (§4.4, evidence in §0): regression test `cvxif_add_rs3_rtype.S`, in the one command.*

## 7. Decisions (resolved)

| # | Decision | Choice | Consequences for the plan |
|---|---|---|---|
| 1 | Instruction encoding | **One CDFG opcode class + `cdfg_id` field** | *The decode mechanism below is amended by decision 7: no `opcode_t` value and no `CoproInstr` entry; `cdfg_decode()` matches the class.* One `opcode_t` value (`CDFG`) and one decode entry; `is_cdfg_op` is a class match; decoder looks up `register_read` and param-extraction by `cdfg_id`. Unknown `cdfg_id` inside the class must be rejected (not accepted) so it cannot stall the engine. Existing `cus_delay` / `cus_cdfg_demo` are ids **1 / 2** (id 0 is reserved, §7.1); their Phase-1 encodings stay as decode aliases until the Phase-1 tests/macros are migrated, so the regression oracle stays valid. Bit budget: settled, see below. |
| 2 | `done` handshake | **Level held until engine acknowledges** | Provider raises `done` + `result` and holds both until `ack` from the engine; engine asserts `ack` once the result is deposited in the result buffer (or the job is aborted). `abort` clears `done` without an `ack`. Assertions: `done` stable until `ack`/`abort`; no new `start` until `done` is cleared. |
| 3 | Config source | **YAML + generator** | `config/cdfg/cdfg_table.yaml` is the source of truth from the start; `util/gen_cdfg_cfg.py` emits `cdfg_cfg_pkg.sv`, decode table, assembler macros, C reference-model stubs and TB vector table. The generator is split: v0 (SV package) in step 2, v1 (macros, C stubs, TB vectors) in step 13. |
| 4 | First new provider | **Variable-latency provider first** | It drives the contract design: the provider interface, abort semantics and `ack` handshake are defined against it, not retrofitted. Keep it to <=2 operands (rs1, rs2) so it does not depend on the known core rs3-forwarding bug; the rs3 fix stays out of Phase 2 scope. |
| 5 | `cus_delay` `lat_sel` 5-7 (decided 2026-12-04) | **Keep the hardware; make the table describe it** | The decoder accepts all eight values. The stage counter is 6 bits wide, so `1 << 6` and `1 << 7` truncate to 0 and those jobs finish in one cycle; 5 takes 32. The table said `1 << lat_sel` and listed only 0-4, so nothing compared it with the hardware there. Now `values: [0..7]`, `latency: "1 << lat_sel if lat_sel <= 5 else 1"` (the generator accepts `x if a <cmp> b else y`), and `cvxif_delay.S` measures 5/6/7 on the real core (32/1/1). Rejected: decoding only 0-4 (changes Phase-1 behaviour and needs range checks in the decoder) and widening the counter (changes timing that the equivalence check compares, and requires retiring the frozen Phase-1 engine). Providers `cdfg_prov_delay` / `cdfg_prov_demo` (steps 4/5) keep the 6-bit counter. |
| 6 | How the dispatcher picks a provider (decided 2026-12-04, implemented 2026-12-09 as step 6b) | **The coprocessor decodes with `cdfg_decode()`; the engine carries `{idx, id, param}`** | Done at the start of step 6, as its own gated sub-step. As built in step 6, `id` was an engine port read only by the `ACCEPT` trace and not stored in the queue entry (§0, deviation); decided 2026-12-09 to store it as written here, and done in step 7a. The coprocessor calls `cdfg_cfg_pkg::cdfg_decode(instr)`, and the engine's queue entry holds `idx` (selects the provider), `id` (trace) and `param` instead of the Phase-1 `opcode` and `lat_sel`. The Phase-1 decoder still decides accept, writeback and `register_read` until step 7. That is safe because the consistency check already proves the two agree for every instruction the engine can receive: K4 (CDFG opcode ⇔ alias hit) and K5 (same name, `latency_sel == param`). From then on the `ACCEPT` trace prints `cdfg_name(id)`. The frozen Phase-1 engine still takes `opcode_i`, so the equivalence testbench converts each stimulus into both port forms. Rejected: a temporary opcode-to-index table in the engine, which step 7 would delete again. |
| 7 | Where CDFG instructions are decoded (decided 2026-12-09, step 7) | **`cdfg_decode()` decides; a CDFG issue path in the coprocessor answers from `CdfgCfg`; `instr_decoder` knows no CDFG** | On a hit, the coprocessor's own path produces the whole issue response (accept = 1; `writeback` and `register_read` from the table; `x_issue_resp_t` has only these three fields), `issue_ready` (rs_valid of every register read, rs3 only with `NrRgprPorts == 3`, and a free queue entry), the operands masked by `register_read`, and the job identity (hartid and transaction id from `issue_req`, `rd = instr[11:7]`). Otherwise `instr_decoder` answers as before; the ALU's wiring is unchanged. `CoproInstr` loses its `DELAY` / `CDFG_DEMO` entries and `instr_decoder` its `latency_sel` output; `opcode_t` keeps both values for the frozen engine and the testbenches. An id the table does not configure, or a nonzero bit outside a CDFG's `param_mask`, misses both decoders, and the core raises an illegal-instruction exception. Cost: the path repeats about 20 lines of `instr_decoder` logic. Supersedes the first draft of step 7 and decision 1's single `opcode_t` value and decode entry. Rejected: generated `CoproInstr` entries (one `opcode_t` value per CDFG with 2 of 16 values free against 7 ids, so the enum would widen, which touches the ALU and the frozen engine's port; and every CDFG described twice); an external-hit input on `instr_decoder` (the same logic inside the upstream module). |
| 8 | Keeping the proof that the Phase-1 aliases decode as before once their `CoproInstr` entries are gone (decided 2026-12-09) | **A frozen reference file, never edited: `verif/tb/cvxif_cdfg/cdfg_phase1_decode_ref_pkg.sv`** | It holds the 13 Phase-1 `CoproInstr` entries and the Phase-1 `latency_sel` rule as a function, frozen like `cdfg_engine_phase1_ref.sv`. `cdfg_cfg_check_tb.sv` checks K1, K2, K4 and K5 against it (the real `instr_decoder` instantiated with the frozen entries), K3 and K6 against the live `CoproInstr` (no class or alias encoding overlaps a live entry; the live decoder accepts nothing `cdfg_decode()` matches), and K7 and K8 as before. The seven package mutations must still be caught by the same rules. Rejected: a copy inside the testbench; dropping the rules. |
| 9 | Run-time check in the real core after step 7 (decided 2026-12-09) | **A permanent, simulation-only `if`/`$fatal`: the two decoders never claim the same instruction** | Replaces the step-6 cross-check, which compares against a decoder that no longer decodes CDFGs. It fires if `cdfg_decode()` hits and `instr_decoder` accepts in the same cycle. Its static counterpart is K6. |
| 10 | Full-core tests of the class encoding (decided 2026-12-09) | **Two tests, hand-written macros, new CSVs, a timing check for the unused rs3** | `cvxif_cdfg_class.S` (positive cases) and `cvxif_cdfg_class_illegal.S` (rejections), both in the regression's full-core stage. Macros `cus_delay_cls` / `cus_cdfg_demo_cls` in `cvxif_macros.h`, checked against the table's `.insn` templates by a generator test until step 13 generates them. `class_events.csv` / `class_latency.csv` are new baseline files; the seven existing CSVs stay byte-identical. The unused rs3 is checked by timing, not only for liveness. Rejection cases: ids 3-7, an undeclared parameter bit, and id 0 still the ALU's example; adjusted if the table changes. Details in §4.1. |
| 11 | Evidence that the step-7 checks catch faults (decided 2026-12-09) | **One-off deliberate breaks, recorded in §0** | As in step 6b: each break is applied, run and recorded, then undone. Not a script, because every one needs a full core build. The list is in §4.1. |
| 12 | The class encoding for the rest of Phase 2 (decided 2026-12-10, §6 risk 2) | **Keep NMADD** | No core change, and the step-8 differential stays usable. Class-encoded CDFGs, the third one included, run through the full core only on targets without an FPU (cv32a65x, cv32a60x); on `cv64a6_imafdc_sv39_copro` they execute on the FPU, so their 64-bit evidence is compilation and the testbenches. Revisit after Phase 2, or earlier if a CDFG must run on a core with an FPU or 7 ids run out. Rejected for now: CUSTOM-2 with a `core/decoder.sv` change. |
| 13 | The third CDFG (decided 2026-12-10, §7.2) | **`varmul`: an early-terminating shift-and-add multiply, latency `bitlen(b)` (at least 1)** | Two operands, no parameters. The latency depends on the data and ends early, as §7.2 asks; its reference `a * b` needs nothing new, and its latency needs one function, `bitlen()`, in the table's expression language. Rejected: a latency read from a masked field of rs2 (no generator change, but weaker evidence of data-dependent termination). Planned in §4.3. |
| 14 | When to fix the rs3 fault (decided 2026-12-10, §6 risk 3) | **Its own step after step 9** | A behaviour change on cv32a65x (when `cus_cdfg_demo` and `cus_mac` issue), gated on its own with `cvxif_cdfg_rs3_raw` as the regression test. Step 9 does not depend on it. |
| 15 | `ADD_RS3_R`'s destination (decided 2026-12-10, §6 risk 6) | **The coprocessor writes the instruction's rd field** (option 2) | Upstream wrote a fixed x10 while the core tracks the rd field, so dependent instructions read wrong values. One line in `copro_alu.sv`, inside `core/cvxif_example/`; the encoding does not change. The instruction becomes rs3 = rs1 + rs2 + rs3, which departs from upstream. Rejected: teaching the core's decoder that this encoding writes x10 (coprocessor knowledge in the core, outside the differential's swapped paths); leaving it as is. |
| 16 | The CSV baseline in step 10 (decided 2026-12-10) | **Change it once, in 10b** | The four `*_events.csv` gain `cdfg_id` and `job_seq` (appended); the four `*_latency.csv` get one row per job, keyed by `job_seq`, so reused transaction ids no longer overwrite jobs. `overlap.csv` does not change. After 10b the new files are the baseline and stay byte-identical again (CLAUDE.md rule). Rejected: keeping the files and writing complete per-job reports next to them (two reports, one of them incomplete). |
| 17 | The equivalence comparison once the trace carries the two fields (decided 2026-12-10) | **Strip them from the current engine's lines before the byte comparison, and check them separately** | The frozen reference `cdfg_engine_phase1_ref.sv` stays untouched; every other field is still compared byte for byte, and the output comparison is unchanged. The two fields are checked by `check`'s rules (§4.5) on every seed, with three mutations. The differential strips them the same way. Rejected: retiring the comparison with the frozen engine, the strongest evidence that the engine still behaves as in Phase 1. |
| 18 | The reference model of the table-driven testbenches (decided 2026-12-11) | **Generated from the table: `verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv`, written by `gen_cdfg_cfg.py`** | The generator translates each CDFG's `reference` and `latency` expressions into SystemVerilog functions; the unit testbench (step 11) and the contract testbench (step 12) use them, so a new CDFG needs no model in either. Testbench only, never in the core; covered by `--check`; a generator test compares it with `eval_expr` in Verilator. Pulls part of step 13's "TB vectors" forward. Rejected: a hand-written model per CDFG in each testbench (the hand edit steps 13 and 14 remove). |
| 19 | Latency arithmetic (decided 2026-12-11, *amended in 11b the same day*) | **Modulo 2^XLEN, the register arithmetic of `reference`** (*first decided as modulo 2^64*) | `eval_latency(c, env, xlen)` replaces the three call sites that evaluated `latency` unwrapped or at `xlen=32`; the SV package (and the C header of step 13) compute the same. With `xlen` set, `eval_expr` returns 0 for a shift by `xlen` or more instead of raising, as SV does. No current value changes: every latency in the table is below 64 and no expression negates or overflows. *Amended in 11b:* a data-dependent latency is computed by the provider from XLEN-bit registers, so `bitlen(~b)` or `bitlen(a + b)` evaluated at 64 bits would describe other hardware; the existing data-dependent check already used `xlen=32`. Because a wrapped negative latency is a large number, the validator now requires 1..65535 cycles (`MAX_LATENCY`) for every legal parameter value with the operands at 0, 1 and all-ones, at XLEN 32 and 64 (new negative case: `lat_sel - 1`). |
| 20 | The existing unit-testbench sections (decided 2026-12-11) | **Sections 1-17 stay as they are; the table-driven matrix is appended** | They are the Phase-1 evidence (§9, at least 332 unit checks). Through steps 11-12 their 664 checks and their event trace (the build with `CDFG_EVENT_TRACE`, 1,757 lines) stay identical, which is the regression check for every sub-step. Their per-CDFG cases overlap the new matrix; that is accepted. Rejected: rewriting them on the matrix. |
| 21 | The step-R coverage gap (decided 2026-12-11, optional sub-step 12b) | **A simulation-only CV-X-IF issue checker in the core build, behind `CVXIF_ISSUE_CHECK`** | A new file in `core/cvxif_example/`, entirely inside the `ifdef`, bound to the coprocessor; enabled by the one command and the differential. It fails on an accepted instruction that reads a register whose `rs_valid` is low, which the `instr_decoder.sv` guard break of R.4 does on cv32a65x. The only step-11/12 change under `core/`; dropping it leaves the rest unchanged. *As built (12b): listed in `core/Flist.cva6` (the Makefile glob the plan relied on is unused); the guard break fails `cvxif_cdfg_rs3_raw` and `cvxif_add_rs3_rtype`, not `cvxif_full`.* |
| 22 | Randomized full-core coverage of a new CDFG (decided 2026-12-11, step 13b) | **One table-driven C test, `autoisa_direct_ci_table.c`, against a C reference generated from the table** | Every table index and every legal parameter value through the core, results against `cvxif_cdfg_ref.h` (the `reference` expressions in C, modulo 2^XLEN as decision 19 requires, cross-checked with `eval_expr` at XLEN 32 and 64 with the host compiler). The one command goes from 11 to 12 full-core tests; the test writes no CSV; it is Phase-2-only in the differential and runs on 32-bit targets only (decision 12). The existing C tests are not touched, so their binaries and cycle counts stay. Rejected: a randomized C test per CDFG (the hand edit of step 9); a C header that no test runs. |
| 23 | How generated text reaches hand-written files (decided 2026-12-11, step 13) | **Whole generated files where possible; marked blocks only in the three file lists; the scripts ask the generator** | Generated files: `cvxif_cdfg_macros.h` (included by `cvxif_macros.h`), `cvxif_cdfg_ref.h`, `cdfg_prov_binds.svh` (included by the three testbenches). In `core/Flist.cva6`, `core/Flist.cva6_gate` and `Flist.cdfg` the generator rewrites only the lines between two markers, and `--check` compares them. The contract and equivalence scripts read the providers from `gen_cdfg_cfg.py --providers` at run time and generate the `ack_bcast_<name>` mutations from it. `SHORT` becomes one prefix rule. Rejected: a generated file list nested with `-f` in `Flist.cva6` (not every consumer of an upstream file list handles nesting); generated script text. |
| 24 | How the "Adding a CDFG" document is validated (decided 2026-12-11, step 14) | **The document is committed first, then followed literally on a local scratch branch to add a throw-away CDFG; every action it does not prescribe is a document defect** | The branch lives in the main checkout (a worktree lacks the untracked `tools/` and `.venv`), is never merged, and is deleted afterwards; the defects are fixed on `phase2-step-a-cleanup`, each gated by the one command. The throw-away entry (`addsh`, id 4, two packed parameters, a latency set by a parameter) reaches paths no committed entry reaches. A walk by a fresh agent is an option the user may choose. |
| 25 | When the timing check cannot judge a design (decided 2026-12-11, step 14c) | **A register group cannot be judged when its ABC run was given logic (`Extracted <n> gates`, n > 0) and reported no delay, or its log is missing; a group with no logic counts as 0 ps** | It tests the failure directly: read as 0 ps, a failed group would hide its path. Rejected: the previous proxy, the slowest group at least 0.85 of the whole-design delay, which failed a provider within budget whose deepest logic ended at an output port (0.83; that path is judged inside `cdfg_engine`) and missed a failed run of any group but the slowest. |

### 7.1 Class encoding and bit budget (settled in step 2)

```
 31     27 26 25 24  20 19  15 14  12 11   7 6      0
+---------+-----+------+------+------+------+--------+
|   rs3   | f2  | rs2  | rs1  |  id  |  rd  | NMADD  |   3 operands   (R4-type)
+---------+-----+------+------+------+------+--------+
|     funct7    | rs2  | rs1  |  id  |  rd  | NMADD  |   <= 2 operands (R-type)
+---------------+------+------+------+------+--------+
```

| Item | Choice | Reason |
|---|---|---|
| Opcode | `NMADD`, `7'b1001111` | **Constraint found in the core:** `core/decoder.sv` takes the CV-X-IF rs3 register from `instr[31:27]` only for MADD/MSUB/NMSUB/NMADD; for every other opcode (including CUSTOM-0..3) it uses the `rd` field. A 3-operand CDFG that also writes `rd` therefore needs one of these four opcodes unless the core decoder is changed. The fallback in the first draft of this section (R-type CUSTOM-3, <=2 operands) could not have carried `cus_cdfg_demo`. |
| `cdfg_id` | `funct3`, `instr[14:12]` | The only field that is free in both formats. 8 values; **id 0 is reserved** because `funct3=000` is the existing `NMADD_RS3_R4` example instruction, leaving 7 usable ids. |
| Parameters | `instr[31:25]` | 7 bits when rs3 is not an operand (plain `funct7`), 2 bits (`instr[26:25]`, `funct2`) when it is. Bits a CDFG does not declare must be zero or the instruction is not accepted. |
| Legacy aliases | Phase-1 encodings of `cus_delay` (CUSTOM-3, funct3=010) and `cus_cdfg_demo` (MADD, funct3=010) | Their `lat_sel` already sits in `instr[27:25]` / `instr[26:25]`, i.e. in the same bits as the class parameter field, so one extraction rule serves both. |
| Assembler | `.insn r NMADD, <id>, <params>, rd, rs1, rs2[, rs3]` | Standard R / R4 forms; assembled and decoded back by the generator tests. |

Checked, not assumed:
- No class or alias encoding overlaps any `CoproInstr` entry, and the live decoder accepts no instruction `cdfg_decode()` matches (consistency testbench, rules K3/K6). Since step 7c the aliases are also checked against the frozen Phase-1 table (K1/K2/K4/K5).
- For a <=2-operand CDFG the core still presents `x[instr[31:27]]` as rs3, but drops the dependency when the coprocessor answers `register_read[2]=0` (`core/issue_read_operands.sv`, the `~x_issue_resp_i.register_read[2]` branch). Read in the code, and confirmed at run time in step 7d: `cus_delay_cls` with x1 in its rs3 field, issued right after a long divide into x1, takes as long as with any other register there (38 cycles both; `cvxif_cdfg_class.S`, cases 16-18). With `register_read[2]` forced to 1 it took 97.

Known limits and the way out:
- 7 CDFGs. More ids: add a second R4 opcode (MSUB or NMSUB, also with only `funct3=000` in use) as a further class opcode.
- Targets with the F extension decode these opcodes as FP instructions and never offload them (while `mstatus.FS` is not Off; details and when to revisit in §6 risk 2). Lifting both this and the opcode restriction means one added opcode in the R4 list of `core/decoder.sv` (e.g. CUSTOM-2); deliberately not done, to keep Phase 2 out of the core.
- A 3-operand CDFG gets only 2 parameter bits.

### 7.2 Variable-latency provider (`cdfg_prov_varlat`)
Candidate: iterative data-dependent operation, e.g. `rd = popcount-accumulate(rs1) ^ rs2`, or
shift-and-add loop whose cycle count depends on the operand value (early termination). Requirements:
- latency depends on operand data (so it cannot be predicted from `lat_sel`);
- reference model in C computes the value and the expected cycle count;
- `abort` mid-run, `abort` at the cycle `done` rises, and `ack` delayed by result backpressure are all tested;
- randomized vectors include latency extremes (min, max, data-dependent mid-values).

*Done in step 9 as `cdfg_prov_varmul` (decision 13, evidence in §0):*
- *latency `max(1, bitlen(rs2))`, 1..XLEN cycles, written in the table as
  `bitlen(b) if b != 0 else 1`;*
- *the cycle count is not in the C test: its reference (`a * b`) checks values only. The
  expected latency is the table's `latency` expression. `test_data_dependent_latency_matches_measured_csv`
  checks it against every job of the directed test through the core. The contract testbench's
  model and the unit testbench's `vm_lat()` compute it again;*
- *abort while running, abort while the result is held, and late `ack`: the contract
  testbench (`+DUT=varmul` and `+DUT=dispatch`). Kill while running, kill in the done cycle
  and backpressure 1/2/4/8 through the engine: unit-testbench sections 13-15;*
- *every bit length of rs2 from 0 to 32 is drawn: five vectors each in
  `autoisa_direct_ci_varmul.c`, four in unit-testbench section 17. The contract testbench draws
  the bit length uniformly.*

## 8. Model recommendation

| Work | Suggested model | Why |
|---|---|---|
| Steps 1, 3, 6, 7 — contract design, **engine refactor**, dispatcher, decoder/opcode-space changes | **A more advanced model (Opus-class or Fable)** | Concurrency-sensitive RTL with subtle corner cases (kill races, backpressure holds, commit-at-issue). A latent bug may not fail the existing tests, and the design decisions in §7 shape everything after. Worth the cost; also worth an independent review pass on the refactored `cdfg_engine.sv`. |
| Step 11/12 test-matrix design for provider-independence | More advanced model for the design, then Sonnet to fill in | Getting the checking strategy right matters more than writing the vectors. |
| Step 9 new provider, rs3 forwarding fix (if taken on) | More advanced model for the rs3 fix (core scoreboard); Sonnet is fine for a self-contained provider | The rs3 issue lives in CVA6 core forwarding, outside the isolated engine. |
| Steps 0, 2, 4, 5, 8, 10, 13, 14, 15 — baseline, config package, wrapping existing logic as providers, CSV/trace tooling, generator, docs | **Sonnet 5.5 is adequate** | Mechanical, well-specified, and each step is validated by the existing regression. |

Suggested flow: advanced model does §3 design + steps 1–3 and 6–7, then Sonnet 5.5 executes the
rest against the regression oracle, followed by one advanced-model review of the final diff.

## 9. Exit criteria

- [x] CDFG configuration checks pass (generated package current, generator tests, consistency with the decoder) — true today; must stay true.
- [x] Provider contract self-test passes (legal run + all mutations) — true today; must stay true. *(Since step 12a it includes the dispatcher for every table index, from the generated reference.)*
- [x] Phase-1 command passes with no change to measured latencies (1/2/4/8/16, 32/1/1 for `cus_delay` `lat_sel` 5/6/7, and 3/6/12/24) or unit-check count (≥ 332) — true today; must stay true.
- [x] `cdfg_engine.sv` contains no CDFG-specific datapath or opcode `case` — true since step 6 (no datapath since step 3, no Phase-1 opcode since step 6); must stay true.
- [x] ≥ 3 providers selected purely by config `cdfg_id`, incl. one structurally different. *(Step 6: the two existing providers are selected by their table index. Step 9: `cdfg_prov_varmul`, a loop whose length depends on rs2, added with a table entry and its provider: no change to the engine, the dispatcher or the coprocessor.)*
- [x] Unit TB protocol matrix (kill ×3 states + race, backpressure 1/2/4/8, queue-full, commit gate) passes for every provider and for mixed back-to-back CDFGs. *(Step 9e: for `varmul` kill while running, the race, backpressure 1/2/4/8, and one mixed delay/varmul/demo queue. Step 11: for every table index, from the reference generated from the table: kill queued, running, in the done cycle and buffered, backpressure 1/2/4/8, queue-full, commit gate and randomized jobs; every ordered pair back to back and a 300-job mixed stream. 3,069 checks; a new CDFG needs no testbench change except the checker `bind`. Step 12a: the contract testbench's dispatch run for every index too.)*
- [x] Events/CSV carry `cdfg_id` and `job_seq`; reused transaction ids are distinguishable. *(Step 10: every `[cdfg]` line and both CSV kinds; `*_latency.csv` has one row per job, keyed by `job_seq`. The fields are checked on every equivalence seed, in stage 2 and on every Phase-2 log of the differential.)*
- [x] A variable-latency provider passes, showing the engine makes no fixed-latency assumption. *(Step 9: `varmul` latencies 1..32 measured through the core and checked against the table, and through the engine in the unit testbench, with kill while running, kill in the done cycle and backpressure.)*
- [x] "Adding a CDFG" doc validated by adding a throw-away entry using only that doc. *(Step 14: [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md). A fresh agent added `addsh` (id 4, two packed parameters, latency set by one) from the document alone; the first walk needed three fixes outside the document, made in 14c; the second was green at its first regression run with exactly the files the document lists, §4.7. Validated against the document at `16c29992b`; 14d's text fixes, among them the step-7.3 list, were not walked. A third walk after step 15 validated the document at `f5fbcec5c`, 14d's fixes included: green at the first run, exactly the 20 files of step 7.3, 10 minor defects, fixed afterwards and not walked.)*
- [x] Phase-2 results document written. *(Step 15: [`AUTOISA_DIRECT_CI_PHASE2_RESULTS.md`](./AUTOISA_DIRECT_CI_PHASE2_RESULTS.md), from fresh runs of the one command and the differential at `a27e7132c`.)*
