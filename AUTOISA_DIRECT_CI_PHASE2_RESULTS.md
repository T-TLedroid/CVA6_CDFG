# AutoISA Direct-CI — Phase 2 Results: the Configuration-Driven CDFG Engine

> Plan and step-by-step evidence: [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md).
> Phase-1 results: [`AUTOISA_DIRECT_CI_RESULTS.md`](./AUTOISA_DIRECT_CI_RESULTS.md).
> Engine/provider interface: [`AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`](./AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md).
> How to add a CDFG: [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md).

**Every figure in this document comes from two runs at commit `a27e7132c` on 2026-12-12.**
First the one regression command ran. Then the Phase-1 vs Phase-2 differential ran on its own,
with nothing else running. No figure is copied from the plan.

The commit that adds this document changes documents only, so the figures also hold for it.
Phase 2 spans commits `a104e4f6a..a27e7132c` (61 commits). The test target is cv32a65x unless
a target is named.

## What Phase 2 changed

In Phase 1 the engine held the datapaths of its two CDFGs (`cus_delay`, `cus_cdfg_demo`), and
the coprocessor's decoder knew their opcodes. In Phase 2 every CDFG is an entry in one table.
The engine runs a CDFG without knowing what it computes:

- **The table.** [`config/cdfg/cdfg_table.yaml`](./config/cdfg/cdfg_table.yaml) is the only place
  a CDFG is described. Each entry gives its id, operands, parameters, provider, reference result
  and latency.
- **The generator.** `util/gen_cdfg_cfg.py` turns the table into the files below.
  `--check` fails if any of them is out of date.
  - Six whole files:
    - the RTL configuration package `cdfg_cfg_pkg.sv`;
    - the provider bank `cdfg_prov_bank.sv`;
    - the testbench reference `cdfg_ref_pkg.sv`;
    - the checker binds `cdfg_prov_binds.svh`;
    - the assembler macros and free ids `cvxif_cdfg_macros.h`;
    - the C reference `cvxif_cdfg_ref.h`.
  - The provider lines of three file lists.
- **The engine.** `cdfg_engine.sv` keeps the queue, the engine slot, the result buffer, and
  commit and kill handling. It holds no datapath.
- **Providers.** Each CDFG is computed by a provider behind a fixed interface, contract rules
  C1-C6. The generated bank instantiates the providers, and `cdfg_dispatch.sv` starts the one
  at the table index of the job.
- **Decoding.** The coprocessor decodes CDFG instructions with `cdfg_decode()` from the table
  alone.
  - There is one class encoding: the NMADD opcode, with the CDFG id in funct3 and the parameters
    in the free instruction bits.
  - The Phase-1 instructions still decode as before, as aliases.

The table holds three CDFGs:

| Id | Name | Provider | Operands | Parameter | Result | Latency (cycles) |
|---|---|---|---|---|---|---|
| 1 | `delay` | `cdfg_prov_delay` | rs1 | `lat_sel`, 3 bits | rs1 | 1/2/4/8/16/32/1/1 for `lat_sel` 0-7 (a 6-bit counter wraps at 6 and 7) |
| 2 | `cdfg_demo` | `cdfg_prov_demo` | rs1, rs2, rs3 | `lat_sel`, 2 bits | ((rs1 × rs2) + rs3) XOR (rs1 + rs3) | 3/6/12/24 for `lat_sel` 0-3 |
| 3 | `varmul` | `cdfg_prov_varmul` | rs1, rs2 | none | rs1 × rs2 | bit length of rs2, at least 1 |

`varmul` is the third, structurally different CDFG: a shift-and-add multiply whose latency
depends on its operand data. Adding it needed no change to the engine, the dispatcher or the
coprocessor.

## 1. Current verification status

| Layer | What | Result |
|---|---|---|
| Engine, module level | `cdfg_tb`: Phase-1 sections 1-17; then, for every table index, the protocol matrix (functional, kill queued / running / done cycle / buffered, backpressure 1/2/4/8, queue-full, commit gate, randomized); every ordered pair back to back; a 300-job mixed stream | ✅ 3,069 checks, 0 failed (664 in sections 1-17, unchanged) |
| Provider contract | Checker for rules C1-C6 on the reference provider, on each provider alone, on the dispatcher with every table index, and once per index; 8 deliberate contract breaks | ✅ 8 runs clean, 8/8 breaks caught |
| Configuration | 9 generated outputs current; 15 generator tests; decode consistency against the frozen Phase-1 decoder | ✅ 358,930 checks, 0 failed |
| Engine equivalence | Lockstep against the frozen Phase-1 engine, 3 seeds × 300,000 cycles; 15 broken engines and providers | ✅ outputs and event traces identical; 15/15 rejected |
| Timing | Each provider, and the engine with all of them, against the core's multiplier, in 3 synthesis variants (Yosys, Nangate45) | ✅ 12/12 pairs at or below 0.9; worst 0.776 |
| Full core, Phase-1 tests | `cvxif_mac`, `cvxif_delay`, `cvxif_cdfg_demo`, `autoisa_direct_ci_correctness`, `autoisa_direct_ci_overlap` | ✅ `SUCCESS`; cycles, commit trace and events identical to the Phase-1 RTL (§2) |
| Full core, Phase-2 tests | Class encoding (legal and illegal), `varmul` (directed and randomized), every CDFG × every parameter value (408 jobs), rs3 under RAW, `ADD_RS3_R` | ✅ `SUCCESS` |
| Engine latency | Event tracer, `engine_lat` = DONE − DISPATCH | ✅ every job equal to the table's latency (§1.2) |
| Phase 1 vs Phase 2 | Every buildable CV-X-IF test on both RTLs, on three targets (`autoisa_direct_ci_phase1_diff.sh`) | ✅ 31/31 pairs identical; 10/10 Phase-2-only runs `SUCCESS`; both canaries fail on Phase 1 as required (§2) |

### 1.1 The one command

```bash
source .venv/bin/activate        # sets RISCV, Verilator 5.008, Spike, ... (AUTOISA_DIRECT_CI_SETUP.md)
bash verif/regress/run_autoisa_direct_ci_all.sh
```

The run exited 0 in 3 min 54 s. Afterwards `git status --short` was empty: all nine CSVs in
`results/autoisa_direct_ci/` were rewritten byte-identically.

| Stage | What it checks | Fresh result |
|---|---|---|
| `[1/6]` engine unit testbench | See §1. Per CDFG: `DELAY` 32 functional cases (latency 1..32), `CDFG_DEMO` 256 (3..24), `VARMUL` 16 (1..32); kills queued/running/done/buffered 3/3/6/3 over the three CDFGs; 9 ordered pairs. The mixed stream ran 300 jobs (101 / 114 / 85). It took a job in the cycle the head left 28 times, and held a result with `result_ready` low in 103 cycles | 3,069 checks passed, 0 failed |
| `[2/6]` full-core tests and CSV reports | 12 tests (table below); 9 CSVs from four event traces and the overlap test, each trace's `cdfg_id` / `job_seq` checked before its CSVs are written | 12/12 `SUCCESS`; 9 CSVs written |
| `[3/6]` provider contract self-test | Reference provider 20,000 cycles; `cdfg_prov_delay`, `cdfg_prov_demo`, `cdfg_dispatch` and `cdfg_prov_varmul` 200,000 cycles each; `cdfg_dispatch` restricted to each index (`+IDX=0/1/2`) 50,000 cycles each. In the dispatch run the indexes reach latencies 1..32 (6 distinct), 3..24 (4) and 1..32 (32) | 8 PASS; mutations caught by C6, C6, C4, C4, C5, C1, C3, C2 |
| `[4/6]` CDFG configuration checks | 9 generated outputs current; 15 generator tests; `cdfg_cfg_check_tb` | 15 passed; 43 invalid tables rejected; 358,930 checks on 77,396 instructions, 3 CDFGs |
| `[5/6]` engine equivalence | Seeds 1/2/3 × 300,000 cycles of random issue, commit, kill and backpressure | Traces 87,046 / 80,653 / 85,463 lines identical; `cdfg_id` and `job_seq` checked on 27,425 / 24,436 / 27,558 jobs; 15/15 mutations rejected as stated |
| `[6/6]` timing check | §1.4 | 12/12 pairs at or below 0.90 |

Full-core tests (stage 2, cv32a65x):

| Test | Checks | Cycles |
|---|---|---:|
| `cvxif_mac` | upstream CV-X-IF instructions (Phase 1) | 1,006 |
| `cvxif_delay` | `cus_delay`, all eight `lat_sel` values (Phase 1, three cases added in Phase 2) | 1,098 |
| `cvxif_cdfg_demo` | `cus_cdfg_demo`, all four `lat_sel` values (Phase 1) | 1,035 |
| `autoisa_direct_ci_correctness` | 150 randomized `cus_delay` vectors (Phase 1) | 8,115 |
| `autoisa_direct_ci_overlap` | the distance-to-consumer sweep (Phase 1) | 1,385 |
| `cvxif_cdfg_class` | the class encoding of `delay` and `cdfg_demo` (`*_cls`) | 1,356 |
| `cvxif_cdfg_class_illegal` | class instructions with an unconfigured id (every free id) or a parameter bit the CDFG does not declare: each traps as illegal, exactly once; id 0 still reaches the ALU | 2,316 |
| `cvxif_cdfg_varmul` | `varmul` latency through the core for every bit length of rs2 | 2,794 |
| `autoisa_direct_ci_varmul` | randomized `varmul` results | 18,339 |
| `autoisa_direct_ci_table` | every table index × every legal parameter value: corner and random operands on every register read, 408 jobs, results against the generated C reference | 120,651 |
| `cvxif_cdfg_rs3_raw` | `cus_cdfg_demo` whose rs3 waits on a long divide (the step-R fault) | 1,637 |
| `cvxif_add_rs3_rtype` | `ADD_RS3_R` followed by dependent instructions (decision 15) | 1,437 |

All twelve tests are built with `+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK`. The issue checker
stops a test whose coprocessor accepts an instruction before the registers it reads are valid.
It stopped none.

### 1.2 Engine latency through the core

`engine_lat` (DONE − DISPATCH) comes from the engine's event trace in the full-core runs. It is
read from the committed CSVs, which the run above regenerated byte-identically. In every
`(CDFG, lat_sel)` group, every job measured the same `engine_lat`.

| CDFG, encoding | Parameter | Table latency | Measured `engine_lat` | Jobs | Report |
|---|---|---|---|---:|---|
| `cus_delay` (Phase-1 alias) | `lat_sel` 0-7 | 1 / 2 / 4 / 8 / 16 / 32 / 1 / 1 | **1 / 2 / 4 / 8 / 16 / 32 / 1 / 1** | 10 | `delay_latency.csv` |
| `cus_cdfg_demo` (Phase-1 alias) | `lat_sel` 0-3 | 3 / 6 / 12 / 24 | **3 / 6 / 12 / 24** | 5 | `cdfg_latency.csv` (6 rows: the test also runs one `delay` job) |
| `cus_delay_cls` (class) | `lat_sel` 0-7 | as above | **as above** | 16 | `class_latency.csv` |
| `cus_cdfg_demo_cls` (class) | `lat_sel` 0-3 | as above | **as above** | 5 | `class_latency.csv` |
| `cus_varmul_cls` (class) | none | bit length of rs2, at least 1 | **1..32, all 32 values, each job equal to its table value** | 84 | `varmul_latency.csv` (90 rows: the test also runs 4 `delay` and 2 `cdfg_demo` jobs) |

The Phase-1 values (first two rows) are unchanged.

The generator tests compare every measured row with the table's `latency` expression:
- `test_latency_matches_measured_csv`: 70 measured rows, 12 `(cdfg, lat_sel)` points;
- `test_data_dependent_latency_matches_measured_csv`: 84 `varmul` jobs, 32 distinct latencies.

### 1.3 Overlap / distance-to-consumer sweep

The sweep is unchanged from Phase 1 (`overlap.csv`). T(K) is the cycle count for a
`cus_delay` lat=4 producer, then K independent scalar instructions, then a dependent consumer.

| K | 0 | 1 | 2 | 4 | 8 | 16 | 32 | producer-only |
|---|---|---|---|---|---|---|---|---|
| T (cyc) | 20 | 20 | 20 | 21 | 23 | 27 | 38 | 19 |

### 1.4 Timing (stage 6)

Each ratio is the design's worst register-to-register path divided by the core multiplier's,
in the same synthesis variant (Yosys with ABC, Nangate45, no wires). The check fails above 0.9
(decision 25 and [`pd/cdfg_timing/README.md`](./pd/cdfg_timing/README.md)).

| Variant | Multiplier | `cdfg_prov_delay` | `cdfg_prov_demo` | `cdfg_prov_varmul` | `cdfg_engine` (all providers) |
|---|---:|---:|---:|---:|---:|
| `booth_ks` | 1.70 ns | 0.183 | **0.776** | 0.451 | 0.763 |
| `booth` | 2.58 ns | 0.121 | 0.640 | 0.435 | 0.627 |
| `array` | 2.63 ns | 0.119 | 0.595 | 0.426 | 0.604 |

The worst path is the 32×32 multiply in `cdfg_demo` (`b_q` → `mul_q`). Inside the engine the same
path is the slowest. `varmul`'s slowest path is `b_q` → `acc_q`.

The coprocessor's issue path back to the core (`cvxif_req_i` → `issue_ready_o`, through
`cdfg_decode()`) measures 0.40 ns in all three variants. It is reported only, not checked.

## 2. Phase-1 vs Phase-2 differential

```bash
bash verif/regress/autoisa_direct_ci_phase1_diff.sh     # alone: it swaps core/cvxif_example/ temporarily
```

This script is not part of the one command. It ran on its own after the one command, from
00:38:00 to 00:53:29 (15 min 29 s, six core builds), and exited 0 with
`=== Phase-1 vs Phase-2 differential: PASS ===`. Afterwards the swapped paths were restored
(checksums match), `git status` showed no change outside this step's documents, and
`gen_cdfg_cfg.py --check` was clean.

**What it compares.** Each test is built and run twice:
- once on the Phase-1 RTL (`2d1b07e68`; Phase 2 changed only `core/cvxif_example/` and the two
  core file lists);
- once on the RTL at `a27e7132c`.

Both builds use `+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK`.

A pair is "identical" when all of these match:
- the verdict;
- the cycle count;
- the raw RVFI commit trace;
- the `[cdfg]` event lines. Lines split in the log are rejoined first, and the
  `cdfg_id`/`job_seq` suffix is dropped, because only Phase 2 prints it.

On the Phase-2 side `cdfg_events_to_csv.py check` also tests those two fields.

**The reference is patched.** The Phase-1 side gets step R's two fixes, because otherwise the
tests that exercise them would differ only by the fault:
- the rs3 guards, `NrRgprPorts >= 3`;
- `ADD_RS3_R` writes its rd field (decision 15).

**Phase-2-only tests and canaries.**
- The Phase-1 RTL cannot decode the class encoding, so the class, `varmul` and table tests run
  on Phase 2 only.
- `cvxif_cdfg_class` is also run on Phase 1 as a canary, and must fail there.

| Target | Pairs identical | Phase-2-only `SUCCESS` | Canary fails on Phase 1 |
|---|---:|---:|---|
| `cv64a6_imafdc_sv39_copro` | 5 / 5 | — | — |
| `cv32a60x` | 13 / 13 | 5 / 5 | ✅ (`FAILED` at 1,143 cycles) |
| `cv32a65x` | 13 / 13 | 5 / 5 | ✅ (`FAILED` at 1,057 cycles) |
| **Total** | **31 / 31** | **10 / 10** | **2 / 2** |

The 64-bit target is the default `cv64a6_imafdc_sv39` with `CoproType = COPRO_EXAMPLE`; the
default itself builds no coprocessor. On it only CUSTOM-3 tests are compared, because the FPU
executes the R4 opcodes, NMADD included (§5, limit 1).

The 13 pairs on each 32-bit target:
- `cvxif_add_nop`, `cvxif_full`, `cvxif_mac`;
- `cvxif_delay`, `cvxif_cdfg_demo`;
- `autoisa_direct_ci_correctness`, `autoisa_direct_ci_overlap`;
- the upstream bench tests `cvxif_cycle_count`, `cvxif_cpi_diff`, `cvxif_add_curve`,
  `cvxif_frontend_probe`;
- `cvxif_cdfg_rs3_raw`, `cvxif_add_rs3_rtype`.

Phase-2-only runs, in cycles:

| Test | cv32a60x | cv32a65x |
|---|---:|---:|
| `cvxif_cdfg_class` | 1,487 | 1,356 |
| `cvxif_cdfg_class_illegal` | 2,423 | 2,316 |
| `cvxif_cdfg_varmul` | 3,159 | 2,794 |
| `autoisa_direct_ci_varmul` | 22,505 | 18,339 |
| `autoisa_direct_ci_table` | 144,467 | 120,651 |

The cv32a65x figures equal the one command's.

The whole summary matches the step-13c run line for line. It is saved in
`tools/step15/phase1_diff_final_summary.txt` (git-ignored, like the rest of `tools/`).

## 3. Exit criteria (plan §9)

| Criterion | Evidence (fresh run at `a27e7132c`) | Where |
|---|---|---|
| CDFG configuration checks pass | Stage 4: the 9 generated outputs are current; 15/15 generator tests; 43 invalid tables rejected; 358,930 decode checks on 77,396 instructions against the frozen Phase-1 decode table (`cdfg_phase1_decode_ref_pkg.sv`), 0 failed | `verif/regress/autoisa_direct_ci_cfg.sh`, `util/test_gen_cdfg_cfg.py`, `verif/tb/cvxif_cdfg/cdfg_cfg_check_tb.sv` |
| Provider contract self-test passes (legal run and all mutations) | Stage 3: 8 PASS lines (reference provider, three providers, the dispatcher, each table index); 8/8 contract breaks caught, each by the rule it breaks | `verif/regress/autoisa_direct_ci_provider_contract.sh`, `cdfg_provider_checker.sv`, `cdfg_provider_contract_tb.sv` |
| Phase-1 command passes with unchanged latencies and at least 332 unit checks | `engine_lat` 1/2/4/8/16, 32/1/1 for `lat_sel` 5-7, and 3/6/12/24 (§1.2); 3,069 unit checks, of which the Phase-1 sections 1-17 give 664; Phase-1 tests at identical cycle counts on both RTLs (§2) | `results/autoisa_direct_ci/{delay,cdfg}_latency.csv`, stage 1 |
| `cdfg_engine.sv` holds no CDFG-specific datapath or opcode `case` | The committed engine (450 lines) has no `case` statement, no arithmetic operator on operand data and no CDFG name. Stage 5 shows it equivalent to the frozen Phase-1 engine in every output, every cycle | `core/cvxif_example/cdfg_engine.sv`, `cdfg_engine_phase1_ref.sv` |
| At least 3 providers selected purely by the configured `cdfg_id`, one of them structurally different | 3 table entries → 3 provider instances in the generated bank, started by `cdfg_dispatch.sv` at the decoded table index. `varmul` (shift-and-add, latency = bit length of rs2) was added without changing the engine, the dispatcher or the coprocessor | `config/cdfg/cdfg_table.yaml`, `core/cvxif_example/cdfg_prov_bank.sv`, `cdfg_dispatch.sv` |
| Unit-testbench protocol matrix passes for every provider and for mixed back-to-back CDFGs | Stage 1: the matrix for each of the 3 indexes (kill in 4 states, backpressure 1/2/4/8, queue-full, commit gate, randomized), 9 ordered pairs, a 300-job mixed stream; the contract testbench's dispatch run for every index | `verif/tb/cvxif_cdfg/cdfg_tb.sv` (sections 18-20), generated `cdfg_ref_pkg.sv` |
| Events and CSVs carry `cdfg_id` and `job_seq`; reused transaction ids are distinguishable | Every `[cdfg]` line ends with both fields. `*_latency.csv` has one row per job, keyed by `job_seq`. The fields are checked in stage 2 (the four traces that give CSVs), stage 5 (79,419 jobs over 3 seeds) and on every Phase-2 log of the differential | `cdfg_events_to_csv.py check`, `results/autoisa_direct_ci/*.csv` |
| A variable-latency provider passes | `varmul`: 84 jobs through the core at latencies 1..32, each equal to the table's; through the engine with kills, backpressure and the mixed stream; contract runs with 32 distinct latencies | `cdfg_prov_varmul.sv`, `varmul_latency.csv`, stages 1-3 |
| "Adding a CDFG" document validated by adding a throw-away entry using only the document | A fresh agent added `addsh` (id 4, two packed parameters, latency set by one of them) from the document alone. The first walk needed three fixes outside the document, made in step 14c. The second walk passed at its first regression run, changing exactly the files the document lists. Step 14d's text fixes were not walked. *Update 2026-12-12, after this document: a third walk validated the document at `f5fbcec5c`, 14d's fixes included (plan §4.7, "After 15").* | [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md); plan §4.7 (14b-14d) |
| Phase-2 results document written | This document | — |

## 4. Files added or changed by Phase 2

`git diff a104e4f6a a27e7132c` touches 88 files: 57 added, 29 changed, 2 removed (+15,366 /
−639 lines). That count leaves out two removals of files committed by mistake:
- a Python virtual environment, `cva6_UROP/` (8,873 files);
- Verilator output under `verif/tb/cvxif_cdfg/obj_dir/` (22 files).

This document is added after that range, by the step-15 commit.

**Table and generator**
- New: `config/cdfg/cdfg_table.yaml`, `util/gen_cdfg_cfg.py`, `util/test_gen_cdfg_cfg.py`.

**RTL** (`core/cvxif_example/`)
- New, hand-written:
  - `cdfg_dispatch.sv`;
  - `cdfg_prov_delay.sv`, `cdfg_prov_demo.sv`, `cdfg_prov_varmul.sv`;
  - `cvxif_issue_checker.sv` (simulation only, empty without `CVXIF_ISSUE_CHECK`).
- New, generated: `include/cdfg_cfg_pkg.sv`, `cdfg_prov_bank.sv`.
- Changed:
  - `cdfg_engine.sv`: the datapath moved out to the providers; the trace gained `cdfg_id` and `job_seq`.
  - `cvxif_example_coprocessor.sv`: the CDFG issue path from `cdfg_decode()`; rs3 guards.
  - `instr_decoder.sv`: back to ALU instructions only; rs3 guards.
  - `copro_alu.sv`: rs3 guards; `ADD_RS3_R` writes rd.
  - `include/cvxif_instr_pkg.sv`: the Phase-1 CDFG decode entries removed.
- The generated provider blocks of `core/Flist.cva6` and `core/Flist.cva6_gate`.

**Testbenches** (`verif/tb/cvxif_cdfg/`)
- New:
  - `cdfg_provider_checker.sv`, `cdfg_prov_ref.sv`, `cdfg_provider_contract_tb.sv`;
  - `cdfg_cfg_check_tb.sv`, `cdfg_engine_equiv_tb.sv`;
  - frozen references, never edited: `cdfg_engine_phase1_ref.sv`, `cdfg_phase1_decode_ref_pkg.sv`;
  - generated: `cdfg_ref_pkg.sv`, `cdfg_prov_binds.svh`.
- Changed: `cdfg_tb.sv` (sections 12-20), `run.sh`, `Flist.cdfg`.

**Tests** (`verif/tests/custom/cv_xif/`)
- New:
  - `cvxif_cdfg_class.S`, `cvxif_cdfg_class_illegal.S`;
  - `cvxif_cdfg_varmul.S`, `autoisa_direct_ci_varmul.c`, `autoisa_direct_ci_table.c`;
  - `cvxif_cdfg_rs3_raw.S`, `cvxif_add_rs3_rtype.S`;
  - generated: `cvxif_cdfg_macros.h`, `cvxif_cdfg_ref.h`.
- Changed:
  - `cvxif_macros.h` (includes the generated macros);
  - `cvxif_delay.S` (`lat_sel` 5-7);
  - `cdfg_events_to_csv.py` (`check`, one row per job);
  - `cvxif_add_nop.S`, `cvxif_full.S`, `cvxif_cycle_count_results.md`: upstream tests ported for the differential; `cvxif_full.S` follows decision 15;
  - `verif/tests/testlist_cvxif.yaml`.

**Regression** (`verif/regress/`)
- New:
  - `autoisa_direct_ci_provider_contract.sh`, `_cfg.sh`, `_equiv.sh`, `_timing.sh` (stages 3-6);
  - `autoisa_direct_ci_phase1_diff.sh` (the differential).
- Changed: `run_autoisa_direct_ci_all.sh`, `autoisa_direct_ci.sh`, `autoisa_direct_ci_unit.sh`.

**Timing** (`pd/cdfg_timing/`, new)
- `cdfg_timing.py`, the synthesis wrappers, `README.md`;
- `yosys_synth_guide.md` with its practice files in `lab/`.

**Reports** (`results/autoisa_direct_ci/`)
- New: `class_{events,latency}.csv`, `varmul_{events,latency}.csv`.
- Changed, on purpose: `delay_*` in decisions 5 and 16, `cdfg_*` in decision 16.
- Removed: `events.csv` and `latency.csv`, which the regression never wrote.

**Documents**
- New:
  - the Phase-2 plan;
  - the provider contract;
  - "Adding a CDFG";
  - `AUTOISA_DIRECT_CI_SETUP.md`;
  - `AutoISA_Direct_CI_CDFG_Configuration_Plan.md` (the direction document).
- Changed: the tutorial, the design document, the Phase-1 results, `CLAUDE.md`, `.gitignore`.

## 5. Known limits and follow-on work

**Limits of what Phase 2 built**

1. **CDFG instructions reach the coprocessor only on targets without an FPU.**
   - The class encoding uses the NMADD opcode (decision 12). On a target with the F extension,
     such as `cv64a6_imafdc_sv39_copro`, the FPU executes NMADD, so class-encoded CDFGs run
     through the core only on cv32a65x and cv32a60x.
   - The 64-bit evidence for them is compilation and the testbenches.
   - Of the Phase-1 aliases only `cus_delay` (CUSTOM-3) reaches the coprocessor on the 64-bit
     target (§2); `cus_cdfg_demo` uses the MADD opcode and runs on the FPU there too.
   - A custom opcode would lift this but needs a change to the core's decoder.
2. **At most 7 CDFGs.** The id is funct3, with 0 reserved; ids 4-7 are free. Parameters get
   7 instruction bits, or 2 when rs3 is an operand.
3. **`status_width` is untested.**
   - The generator accepts up to 8 status bits, but every table entry has 0.
   - The contract self-test's dispatch run stops on a CDFG with a status.
   - `writeback: false` is likewise accepted but unexercised.
4. **The equivalence stage drives only the Phase-1 CDFGs.**
   - The frozen engine knows only `delay` and `cdfg_demo`, so lockstep equivalence covers
     exactly those.
   - `varmul`, and any CDFG added later, are covered by the unit-testbench matrix, the contract
     self-test and the full-core tests instead, plus one generated `ack_bcast_<provider>`
     mutation each.
5. **`ADD_RS3_R` departs from upstream (decision 15).**
   - It now writes its rd field, so it means rs3 = rs1 + rs2 + rs3.
   - Upstream wrote a fixed x10, while the core tracked the rd field.
   - Upstream tests that rely on x10 must be adapted, as `cvxif_full.S` was.
6. **Latency.** 1..65535 cycles, computed modulo 2^XLEN (decision 19). The testbenches'
   cycle bounds limit long latencies earlier; "Adding a CDFG", Limits, gives the figures.
7. **The timing check is a ratio, not sign-off.**
   - It uses one open-source library with no wires, interconnect, skew or hold.
   - It assumes the chip's synthesis does not retime. Under retiming, the `cdfg_demo` multiply
     (0.776 of the multiplier today) would likely exceed the per-cycle budget.
   - The paths from input ports and the core around the issue path are not measured.
   - The 0.9 limit is a margin for these differences, not a guarantee
     ([`pd/cdfg_timing/README.md`](./pd/cdfg_timing/README.md), Limits).
8. **One engine slot.** Jobs queue and run one at a time. Several engines with per-engine
   dispatch were outside Phase 2's scope.
9. **The differential is not in the one command.**
   - It takes about 15 minutes and six core builds, and must run alone.
   - Run it after any change to `core/cvxif_example/` that is meant to keep Phase-1 behaviour.
10. **"Adding a CDFG" was validated before its last text fixes.** The second walk used the
    document at `16c29992b`. Step 14d's fixes, among them the list of files to commit, have not
    been walked. A third walk is optional.
    *Update 2026-12-12, after this document: the third walk ran on the document at `f5fbcec5c`,
    14d's fixes included. It was green at its first run and changed exactly the 20 listed files;
    its 10 minor defects were fixed afterwards, and those fixes were not walked (plan §4.7).*

**The Phase-1 follow-on items, now**

| Phase-1 item | Status after Phase 2 |
|---|---|
| 1. rs3 under RAW; randomized `cus_cdfg_demo` through the core | **Covered by two separate tests.** The coprocessor's rs3 guard fault is fixed (step R). `cvxif_cdfg_rs3_raw` issues `cus_cdfg_demo` with rs3 waiting on a long divide, and the issue checker would stop any early accept. `autoisa_direct_ci_table` runs `cdfg_demo` (class-encoded) with random and corner values on all three registers through the core, 288 jobs. Not shown: a randomized stream whose rs3 has a pending long-latency producer |
| 2. Full-core `commit_kill` and a misprediction rollback test | **Open.** Kills are tested in the unit, contract and equivalence testbenches only |
| 3. `copro_alu.sv` `NrRgprPorts == 3` checks | **Done** in step R: all guards test `>= 3` |
| 4. Multiple engines; real configurable CDFG datapaths | **Datapaths done** (this phase). **Multiple engines open** |

Further work:
- a non-NMADD opcode class, so the 64-bit target runs CDFGs through the core;
- a CDFG with a status output;
- the third walk of "Adding a CDFG" (*done 2026-12-12, after this document; see limit 10*);
- an advanced-model review of the whole Phase-2 diff (plan §8). This review is started by the
  user (`/code-review`).
