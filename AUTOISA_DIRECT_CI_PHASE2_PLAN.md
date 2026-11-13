# AutoISA Direct-CI — Phase 2 Plan: Configuration-Driven CDFG Engine

> Inputs: [`AUTOISA_DIRECT_CI_RESULTS.md`](./AUTOISA_DIRECT_CI_RESULTS.md) (Phase-1 status),
> [`AutoISA_Direct_CI_CDFG_Configuration_Plan.md`](./AutoISA_Direct_CI_CDFG_Configuration_Plan.md) (direction),
> [`AUTOISA_DIRECT_CI_DESIGN.md`](./AUTOISA_DIRECT_CI_DESIGN.md) (Phase-1 design).

## 0. Status (2026-11-12)

| Step | State | Evidence |
|---|---|---|
| 0 Baseline | **Done** | Full Phase-1 regression reproduced on this machine: 332 unit checks, 5/5 full-core tests `SUCCESS`, all 7 CSVs byte-identical to the committed ones |
| 1 Provider contract | **Done** | [`AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`](./AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md); checker + reference provider + self-test pass (legal run and 8/8 mutations); self-test is stage `[3/3]` of the regression command |
| 2 YAML schema + generator v0 | **Next** | Needs the §7.1 bit budget written into the schema |
| 3-15 | Not started | |

What exists so far is specification and verification collateral only. **No RTL under `core/`
has changed**: `cdfg_engine.sv`, the decoder and the coprocessor are exactly as in Phase 1, and
no provider is connected to the engine.

Side changes made while establishing the baseline:
- Local tool environment (venv, Verilator 5.008, Spike, local Boost): [`AUTOISA_DIRECT_CI_SETUP.md`](./AUTOISA_DIRECT_CI_SETUP.md).
- `verif/tb/cvxif_cdfg/obj_dir/` (committed Verilator output with another machine's paths) removed from git and git-ignored; `run.sh` builds in `tools/cdfg_tb_obj`.
- `verif/regress/run_autoisa_direct_ci_all.sh` gained the contract self-test as a third stage.

Steps 0-1 landed in commit `2d1b07e68`.

Carry-forward items for step 3 (details in the contract doc §5-§6):
1. Instantiate `cdfg_provider_checker` on the engine-provider boundary in `cdfg_tb.sv` *before* touching the engine.
2. Drive `abort_i = eng_q.valid && eng_killed_now`. The `killed` flag stays set after a running job is killed, so the bare flag would assert `abort_i` together with the next `start_i` and hang the engine.
3. `E_HOLD` appears unreachable in Phase 1 (the engine dispatches only when the result buffer is free), so a delayed `ack_i` through the engine is untested; steps 11/12 must add that test rather than rely on the existing suite.
4. Print the `DONE` trace line only on the first cycle `done_o` is seen, or the CSVs change.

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
| Opcode list is a fixed 4-bit enum, one decode entry per op; `is_cdfg_op` is hand-written | `cvxif_instr_pkg.sv`, `cvxif_example_coprocessor.sv:86` | Decode entries and `is_cdfg_op` generated from the config table |
| Latency-select bit position is per-opcode in a `case` | `instr_decoder.sv:77-84` | Per-CDFG `lat_field` / parameter-extraction rule in config |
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

### 3.2 Configuration (compile-time package, generated)

`core/cvxif_example/include/cdfg_cfg_pkg.sv`, one table entry per CDFG:

| Field | Meaning |
|---|---|
| `cdfg_id` | Stable index; used by decode, dispatch, trace, result correlation |
| `name` | Mnemonic (`cus_delay`, `cus_cdfg_demo`, …) for macros/trace |
| `encoding` | `instr`/`mask` match (CUSTOM-3 / MADD space) |
| `operand_bindings` | Which of rs1/rs2/rs3 are read and their order/meaning → derives `register_read` |
| `params` | Legal values + extraction rule from the instruction (e.g. `lat_sel` in `instr[27:25]`) |
| `provider` | Provider module/parameterization bound to this id |
| `result_meta` | Width, `writeback` behaviour, status presence |

Source of truth: a small YAML/JSON file (`config/cdfg/cdfg_table.yaml`) plus a generator
script (`util/gen_cdfg_cfg.py`) that emits the SV package, the assembler macros, the C
reference-model stubs and the unit-TB vector table. Per decision 3 (§7) the YAML file and a
first generator (SV package only) come in step 2; macros, C stubs and TB vectors follow in step 13.

### 3.3 Dispatcher / registry

A `generate` loop over the config table instantiates one provider per `cdfg_id` (or one shared
instance per provider kind), muxes `start/abort/operands` by `cdfg_id`, and muxes
`done/result/status` back. Phase 2 keeps **a single in-flight job** (one engine); the
dispatcher is the seam where multi-engine concurrency would later attach.

## 4. Work breakdown

Each step must leave `bash verif/regress/run_autoisa_direct_ci_all.sh` green before the next starts
(run it from the activated venv). The command now has three stages: engine unit testbench, full-core
tests + CSV reports, provider contract self-test. Until step 9 adds a new instruction, "green" also
means `git status --short results/` prints nothing (CSVs byte-identical to the baseline).

| # | Task | Output | Notes |
|---|---|---|---|
| 0 | **Baseline**: run the Phase-1 command; record 332 unit checks + directed/random/overlap pass. **DONE** (2026-11-12) | The committed `results/autoisa_direct_ci/*.csv` are the baseline (reproduced byte-identically) | Regression oracle for every later step. Required building the local tool environment first (`AUTOISA_DIRECT_CI_SETUP.md`) |
| 1 | **Define the contract**: provider ports, lifecycle rules, abort semantics; spec + checker. **DONE**: `AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`, `cdfg_provider_checker.sv`, `cdfg_prov_ref.sv`, `cdfg_provider_contract_tb.sv`, `autoisa_direct_ci_provider_contract.sh` | contract doc + checker | `done` is level-held until `ack` (decision 2); design the contract against the variable-latency provider |
| 2 | **YAML schema + generator v0**: `cdfg_table.yaml` with the two existing entries, `cdfg_id`, params, operand bindings, encoding bits (§7.1); generator emits `cdfg_cfg_pkg.sv` | `cdfg_table.yaml`, `util/gen_cdfg_cfg.py` | Generated output committed so builds do not require Python |
| 3 | **Refactor engine**: strip datapath/`E_RUN*` out of `cdfg_engine.sv`; engine = queue + dispatch + wait-done + result buffer + kill/commit. Add `cdfg_id`, `job_seq` to `job_t` | New `cdfg_engine.sv` | **Highest-risk step** — see §6 |
| 4 | **Provider: `delay`** wrapping existing behaviour (`1<<lat_sel` cycles, rd=rs1) | `cdfg_prov_delay.sv` | Must reproduce `engine_lat` 1/2/4/8/16 |
| 5 | **Provider: `cdfg_demo`** (3-stage graph, internal mul/add regs move here) | `cdfg_prov_demo.sv` | Must reproduce 3/6/12/24 |
| 6 | **Dispatcher/registry** driven by config table; kill → `abort` routing | `cdfg_dispatch.sv` | |
| 7 | **Decoder/coprocessor generalization**: generate decode entries and `is_cdfg_op` from the table; replace `latency_sel` case with table-driven param extraction; widen opcode/`cdfg_id` plumbing if the 4-bit `opcode_t` runs out | edits to `cvxif_instr_pkg.sv`, `instr_decoder.sv`, `cvxif_example_coprocessor.sv` | Encoding is decided: one `CDFG` class + `cdfg_id` field (§7 decision 1); the bit budget (§7.1) is still open. The `ACCEPT` trace prints `opcode_i.name()` today and must print the per-`cdfg_id` name instead, or the CSVs change |
| 8 | **Regression gate** after 3–7: full Phase-1 suite, results bit-identical latencies | Green run | No behavior change allowed yet |
| 9 | **Variable-latency provider** (§7.2) end-to-end: config entry, provider, macro, reference model, directed test, randomized test | `cdfg_prov_<new>.sv`, tests | Proves the goal |
| 10 | **Trace/CSV extension**: `cdfg_id` and `job_seq` in `[cdfg]` events and `events/latency/overlap.csv`; update `cdfg_events_to_csv.py` | Updated tooling | Needed to tell CDFGs and reused ids apart |
| 11 | **Unit TB generalization**: parameterize `cdfg_tb.sv` by config table; run the commit/kill/backpressure/queue-full matrix for **every** provider; add mixed-CDFG back-to-back queue tests (e.g. delay then demo then new) | Extended TB | Protocol checks must be provider-independent |
| 12 | **Provider-contract checks**: assertions/TB that a provider honors `start`/`abort`/`done`, plus a deliberately slow/variable-latency provider to prove the engine does not assume fixed latency | Tests | Provider-level half exists from step 1 (`cdfg_provider_checker.sv`, `cdfg_prov_ref.sv` with data-dependent latency, mutation self-test). Remaining: run every real provider under the checker, and the engine-level tests (delayed `ack_i`, variable latency through the engine) |
| 13 | **Generator v1**: extend v0 to macros, C reference stubs and TB vectors | Script + docs | Schema is revised once the third provider exists |
| 14 | **Docs**: "How to add a CDFG" checklist (config entry, operand mapping, provider binding, software macro, reference model, tests); update Phase-1 docs and CLAUDE.md pointers | `AUTOISA_DIRECT_CI_ADDING_A_CDFG.md` | Walk it once with a fresh dummy CDFG to validate the doc |
| 15 | **Results doc**: `AUTOISA_DIRECT_CI_PHASE2_RESULTS.md` mirroring the Phase-1 results format | Report | |

## 5. Second ("structurally different") CDFG candidates

The existing demo is a fixed 3-stage mul/add/xor graph. The new CDFG should differ in *shape*, not just constants:

- **Variable-latency / data-dependent loop** (e.g. popcount-accumulate or iterative bit-reverse): exercises non-fixed latency and abort mid-run.
- **Different operand arity** (e.g. 2-operand, 1-result with a `status` flag such as overflow): exercises `operand_bindings` and `result_meta` beyond 3-operand/no-status.
- **Wider parallel fan-out/reduce** (e.g. 4-lane SAD / dot-product reduction tree).

**Chosen: the variable-latency provider first (§7.2).** A 2-operand provider with `status` is optional afterwards.

## 6. Risks and how to handle them

1. **Protocol regression during the engine refactor.** Kill-wins-same-cycle, DONE-state kill,
   HOLD-under-backpressure and commit-at-issue are subtle in the current FSM. Mitigation: step 8
   gate; keep the Phase-1 unit TB unchanged until the refactor passes it as-is.
   Known hazards found while writing the contract (stale `killed` flag vs. `abort_i`, unreachable
   `E_HOLD`, `DONE` trace on a level signal) are listed in §0 and in the contract doc §5.
2. **Opcode / bit budget.** One `CDFG` class uses one of the 3 free `opcode_t` values; the real constraint is fitting `cdfg_id` + params into the instruction (§7.1). Settle on paper before step 7.
3. **rs3 forwarding bug** (known limitation in Phase-1 results §2): randomized full-core tests
   of any rs3-using CDFG remain flaky. Out of scope for Phase 2: the new provider uses <=2 operands and rs3-using CDFGs (`cdfg_demo`) stay verified engine-direct for randomized tests.
4. **Timing/area of the dispatch mux** is irrelevant for simulation but should be noted for
   later synthesis; keep provider outputs registered.
5. **Scope creep.** Runtime interpretation of arbitrary graphs and multi-engine concurrency are
   explicitly out of scope (per the configuration plan).

## 7. Decisions (resolved)

| # | Decision | Choice | Consequences for the plan |
|---|---|---|---|
| 1 | Instruction encoding | **One CDFG opcode class + `cdfg_id` field** | One `opcode_t` value (`CDFG`) and one decode entry; `is_cdfg_op` is a class match; decoder looks up `register_read` and param-extraction by `cdfg_id`. Unknown `cdfg_id` inside the class must be rejected (not accepted) so it cannot stall the engine. Existing `cus_delay` / `cus_cdfg_demo` become ids 0/1; keep their Phase-1 encodings as decode aliases until the Phase-1 tests/macros are migrated, so the regression oracle stays valid. **Bit budget must be fixed first** (see below). |
| 2 | `done` handshake | **Level held until engine acknowledges** | Provider raises `done` + `result` and holds both until `ack` from the engine; engine asserts `ack` once the result is deposited in the result buffer (or the job is aborted). `abort` clears `done` without an `ack`. Assertions: `done` stable until `ack`/`abort`; no new `start` until `done` is cleared. |
| 3 | Config source | **YAML + generator** | `config/cdfg/cdfg_table.yaml` is the source of truth from the start; `util/gen_cdfg_cfg.py` emits `cdfg_cfg_pkg.sv`, decode table, assembler macros, C reference-model stubs and TB vector table. The generator is split: v0 (SV package) in step 2, v1 (macros, C stubs, TB vectors) in step 13. |
| 4 | First new provider | **Variable-latency provider first** | It drives the contract design: the provider interface, abort semantics and `ack` handshake are defined against it, not retrofitted. Keep it to <=2 operands (rs1, rs2) so it does not depend on the known core rs3-forwarding bug; the rs3 fix stays out of Phase 2 scope. |

### 7.1 Bit budget to settle before step 7
The class encoding must hold `cdfg_id` plus the per-CDFG param (e.g. `lat_sel`) in the free bits of one format.
Proposal to validate on paper before coding: use the R4-type MADD space, `funct3 = 010`
(already unused), with `funct2` (2 bits) + a fixed id field. The R4 `rs3` field is a real operand for 3-operand
CDFGs, so ids must live outside it; if `funct2` is too small for id + params, fall back to R-type CUSTOM-3
with `funct7` (7 bits) as `{cdfg_id, param}` and restrict the class to <=2 register operands. Pick one and record it in the YAML
schema (`encoding.id_bits`, `encoding.param_bits`) before the generator is written.

### 7.2 Variable-latency provider (`cdfg_prov_varlat`)
Candidate: iterative data-dependent operation, e.g. `rd = popcount-accumulate(rs1) ^ rs2`, or
shift-and-add loop whose cycle count depends on the operand value (early termination). Requirements:
- latency depends on operand data (so it cannot be predicted from `lat_sel`);
- reference model in C computes the value and the expected cycle count;
- `abort` mid-run, `abort` at the cycle `done` rises, and `ack` delayed by result backpressure are all tested;
- randomized vectors include latency extremes (min, max, data-dependent mid-values).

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

- [ ] Provider contract self-test passes (legal run + all mutations) — true today; must stay true.
- [ ] Phase-1 command passes with no change to measured latencies (1/2/4/8/16 and 3/6/12/24) or unit-check count (≥ 332).
- [ ] `cdfg_engine.sv` contains no CDFG-specific datapath or opcode `case`.
- [ ] ≥ 3 providers selected purely by config `cdfg_id`, incl. one structurally different.
- [ ] Unit TB protocol matrix (kill ×3 states + race, backpressure 1/2/4/8, queue-full, commit gate) passes for every provider and for mixed back-to-back CDFGs.
- [ ] Events/CSV carry `cdfg_id` and `job_seq`; reused transaction ids are distinguishable.
- [ ] A variable-latency provider passes, showing the engine makes no fixed-latency assumption.
- [ ] "Adding a CDFG" doc validated by adding a throw-away entry using only that doc.
- [ ] Phase-2 results document written.
