# AutoISA Direct-CI — CDFG Provider Contract (Phase 2, step 1)

> Part of [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md).
> Checker: `verif/tb/cvxif_cdfg/cdfg_provider_checker.sv`.
> Reference provider (template): `verif/tb/cvxif_cdfg/cdfg_prov_ref.sv`.
> Self-test: `bash verif/regress/autoisa_direct_ci_provider_contract.sh`; it also runs as stage
> `[3/6]` of `verif/regress/run_autoisa_direct_ci_all.sh`.
> Status (2026-12-09): the engine drives a provider through this contract (plan step 3, §5).
> Since plan step 6 that provider is `core/cvxif_example/cdfg_dispatch.sv`, which presents
> every CDFG's provider as one: it starts the provider of the job's table index and routes
> `ack_i` / `abort_i` to the provider holding the job. The provider instances, one per CDFG
> (`cdfg_prov_delay` for `cus_delay`, `cdfg_prov_demo` for `cus_cdfg_demo`), are generated
> from `config/cdfg/cdfg_table.yaml` into `core/cvxif_example/cdfg_prov_bank.sv`.

A **provider** is the RTL that computes one CDFG. The shared engine owns everything
else (queue, dispatch, commit/kill, result buffer, tracing, job identity). This
document is the entire boundary between the two.

## 1. Design decisions

| Decision | Rationale |
|---|---|
| **Level-held `done`, released by `ack`** (user decision) | The provider never needs a result-side buffer or to know about backpressure. |
| **No `hartid` / `id` / `job_seq` / `cdfg_id` at the boundary** | One job is in flight and the engine already holds its identity (`eng_q`). The provider is a pure function of its operands. (This replaces the "opaque tag" idea in the first draft of plan §3.1.) |
| **No latency field** | The engine never counts cycles; it only waits for `done_o`. That is all that variable latency needs. |
| **Plain parameterized ports, not package structs** | A package typedef cannot depend on a module's `XLEN` / `PARAM_W` / `STATUS_W`. |
| **`done_o` comes from registers only** | Preserves Phase-1 timing exactly (see §3). |

## 2. Ports

```
module <provider> #(XLEN, PARAM_W, STATUS_W) (
  input  logic                 clk_i, rst_ni,
  // engine -> provider
  input  logic                 start_i,        // begin a job (operands/params valid THIS cycle only)
  input  logic                 abort_i,        // discard the job, go idle
  input  logic                 ack_i,          // engine has taken the result
  input  logic [2:0][XLEN-1:0] operands_i,     // rs1, rs2, rs3 (unused ones are don't-care)
  input  logic [PARAM_W-1:0]   params_i,       // per-CDFG parameters (e.g. lat_sel)
  // provider -> engine
  output logic                 idle_o,         // no job inside; may accept start_i
  output logic                 done_o,         // result ready; level, held until ack_i/abort_i
  output logic [XLEN-1:0]      result_o,
  output logic [STATUS_W-1:0]  status_o        // optional; tie to 0 if unused
);
```

## 3. Timing

Latency `L` (>= 1) is the number of cycles from the start cycle to the first
cycle `done_o` is high. This is exactly Phase-1's `engine_lat` (DISPATCH→DONE).

```
cycle      0     1     2     3     4     5     6
start_i    1     0     0     0     0     0     0
operands   VALID x     x     x     x     x     x     <- only cycle 0 is meaningful
idle_o     1     0     0     0     0     0     1
done_o     0     0     0     1     1     1     0     <- L = 3, held 3 cycles
ack_i      0     0     0     0     0     1     0     <- engine acks late (backpressure)
```

`done_o` must be a combinational function of **registered state only**, and must
rise in the *last compute cycle* — not one cycle after it. Example: a down-counter
at `cnt <= 1` while running drives `done_o` directly. A registered "DONE" state
would add a cycle and change `engine_lat`, which Phase 2 forbids (exit criterion:
latencies 1/2/4/8/16 and 3/6/12/24 and all CSVs unchanged).

## 4. Rules (enforced by `cdfg_provider_checker`)

| Id | Rule |
|---|---|
| **C1** | `start_i` only while `idle_o` is high. |
| **C2** | `start_i`, `ack_i`, `abort_i` are never asserted together. |
| **C3** | `ack_i` only while `done_o` is high. |
| **C4** | `idle_o` is high **exactly when no job is inside** the provider. A job enters on `start_i` (busy from the next cycle) and leaves on `ack_i` or `abort_i` (idle from the next cycle). `abort_i` in *any* state, including while `done_o` is held, returns to idle in one cycle with no result. `abort_i` while idle is a no-op. |
| **C5** | `done_o` is high only while a job is inside. Because the job is inside from the cycle *after* `start_i`, `done_o` can never be high in the start cycle (min latency is 1). |
| **C6** | After a cycle with `done_o` high and no `ack_i`/`abort_i`, the next cycle still has `done_o` high with identical `result_o` and `status_o`. |

Additional provider obligations (not mechanically checkable at the port level):

- **Latch at start.** `operands_i` and `params_i` are valid only in the `start_i`
  cycle. Capture what is needed. The self-test scrambles them every other cycle.
- **Abort mid-compute** must leave no residue: the next job must not see state
  from the aborted one (reset or fully overwrite internal state on `start_i`).
- **No dependence on job identity.** The provider never sees `hartid`/`id`.
- **Variable latency is allowed**, including data-dependent. Latency is a provider
  property; the engine assumes nothing.

## 5. How the engine drives it (`core/cvxif_example/cdfg_engine.sv`)

| Contract signal | Engine-side source |
|---|---|
| `start_i` | `prov_start = eng_take_run`: the cycle a live queue head is dispatched (engine slot and result buffer free, head not killed). |
| `operands_i`, `params_i` | Taken from the queue head (`q0_q`) in that same cycle; the engine does not keep them afterwards. `params_i` is the instruction's parameter field as `cdfg_cfg_pkg::cdfg_decode()` masked it; neither the engine nor the dispatcher masks it again. The dispatcher also takes the job's table index (`idx_i`, outside the contract) in this cycle. |
| `abort_i` | `prov_abort = eng_kill`: a kill on the commit interface matches the job in the engine slot. `eng_kill` contains `eng_q.valid`. |
| `ack_i` | `prov_ack = eng_q.valid && prov_done && !eng_kill && bbuf_free`: the result is written into the result buffer on this edge. Kill wins over done in the same cycle. |

What the refactor changed and what it preserved:

- The engine slot (`eng_q`) now holds only the identity of the running job (`valid`,
  `commit_seen`, `hartid`, `id`, `rd`). The Phase-1 states `E_RUN1..3`, `E_HOLD`, the
  counter, the datapath registers and `res_q` are gone; "provider holds `done_o` and
  `result_o`" replaces `E_HOLD`.
- **Stale-kill hazard, closed by construction.** In Phase 1 the slot kept a `killed` flag
  that stayed set after a running job was killed. Driving `abort_i` from it would have
  asserted `abort_i` together with the next `start_i` (rule C2) and hung the engine. The slot
  no longer has a `killed` flag: a kill of the running job aborts it in the same cycle, so
  there is nothing to remember. The regression still proves the checker would catch the
  mistake (mutation `abort_stale` → `CONTRACT VIOLATION C2`).
- `DONE` in the event trace is printed once per job, in the first cycle `done_o` is seen
  (`done_traced_q`, trace builds only), not on every held cycle.
- Timing is unchanged: outputs and event traces are identical to the frozen Phase-1 engine
  in every cycle (`verif/regress/autoisa_direct_ci_equiv.sh`).
- **The engine never delays `ack_i`.** It dispatches only when the result buffer is free
  and nothing else can fill the buffer while the job runs, so `bbuf_free` is always true
  at the first done cycle. A late `ack_i` therefore cannot be produced through the engine,
  with any stimulus; providers are tested against it in the contract testbench (§6). Do not
  relax dispatch to make it reachable: that would change timing.
- Since step 6 the `ACCEPT` trace prints `cdfg_cfg_pkg::cdfg_name(id)` instead of the
  Phase-1 opcode name. The generated names equal the opcode names (`DELAY`, `CDFG_DEMO`),
  so the CSVs did not change.

## 6. Verifying a provider

1. Instantiate `cdfg_provider_checker` next to the provider (simulation only; do
   not add it to `core/Flist.*`). It is procedural + `$fatal` on purpose:
   Verilator evaluates concurrent assertions only with `--assert`, which neither the
   cdfg unit-test script nor the core Makefile passes.
   The engine unit testbench (`cdfg_tb.sv`) and the equivalence testbench
   (`cdfg_engine_equiv_tb.sv`) both instantiate it on the engine-provider boundary through
   hierarchical references (`dut.prov_start`, ...), so an engine that breaks the contract
   fails as a `CONTRACT VIOLATION` instead of a hang or a silent difference. They also
   `bind` one to every provider module of the CDFG table, and so does the contract
   testbench. Since Phase 2 step 13c the three testbenches get these binds by including
   `verif/tb/cvxif_cdfg/cdfg_prov_binds.svh`, which `util/gen_cdfg_cfg.py` generates from
   the table (one bind per provider module, `NAME("<module>")`). Verilator 5.008 does not
   look for an include next to the including file, so their builds pass the folder
   (`+incdir+` in `Flist.cdfg`, `-I` in the contract and equivalence scripts). The
   dispatcher in front of the providers can break a provider's contract without anything
   showing at the engine boundary, for example by acking a provider that is idle; the
   equivalence mutations `ack_bcast_<short>` (one per table entry, made from
   `gen_cdfg_cfg.py --providers` and named after the provider without `cdfg_prov_`, for
   example `ack_bcast_varmul`) prove that the bound checker of that provider catches it.
2. Drive it with a protocol-legal engine model. `cdfg_provider_contract_tb.sv` does this
   for every provider in one build (`+DUT=ref`, `+DUT=delay`, `+DUT=demo`, `+DUT=varmul`,
   `+DUT=dispatch`): random start / late ack /
   abort in every state, scrambled operands, a scoreboard for result and exact latency,
   and a coverage floor.
   - Since Phase 2 step 12a the `+DUT=dispatch` run is table-driven: each job is of a table
     index drawn uniformly over `cdfg_cfg_pkg::NbCdfg`, with a legal parameter value and
     operands whose bit length is uniform over 0..XLEN, and its result and latency come from
     `cdfg_ref_pkg`, which the generator makes from the table's `reference` and `latency`
     (status 0; a CDFG with a status stops the run until a model exists). `+IDX=n`
     restricts it to index n, and the script runs one `+IDX` run per table entry (it reads
     the count with `+NB_CDFG`). Each index must show acks, late acks, aborts while done is
     held and, if any of its jobs ran 2 or more cycles, aborts while running; its latencies
     are reported. So a new provider in the table is covered with no testbench or script
     change: its checker `bind` is generated (item 1), and the script compiles the provider
     files that `gen_cdfg_cfg.py --providers` lists (since step 13c). A standalone
     `+DUT=<name>` run (an instance, an entry in the output mux and a model in
     `model_latency()` / `model_result()` / `model_status()`) is optional.
   - In a standalone run, a provider whose latency depends on its operands may need them
     shaped to reach the coverage floors: varmul sees an rs2 whose bit length is uniform
     over 0..XLEN. Derive such values combinationally from what the driver already draws
     (varmul's length comes from rs3, which it ignores; the dispatch run's choices from a
     hash of a cycle counter and the `dx_coin` draw). Do not add a `$urandom` to the negedge
     driver block, and do not stop reading a value it draws: Verilator removes the draw of a
     variable nothing reads, which changes every run's random stream (seen in step 12a).
   - The script builds with Verilator's `-fno-split`. Without it, Verilator split the driver
     block and ordered its `$urandom` calls differently after unrelated edits (steps 9b and
     9c), so every run got a new random stream. The statistics lines of the runs a change
     does not touch should stay identical; compare them before and after.
   This is the only place a provider meets a late `ack_i` or an abort while `done_o` is
   held: the engine always acks in the first done cycle (§5).
3. Run `bash verif/regress/autoisa_direct_ci_provider_contract.sh`. Besides the
   legal run it applies eight mutations to what the checker sees and requires
   each to be caught by the intended rule:

   | `+VIOL` | Mutation | Rule |
   |---|---|---|
   | 1 | `done_o` dropped after 2 held cycles | C6 |
   | 2 | `result_o` flipped after 2 held cycles | C6 |
   | 3 | `idle_o` high while `done_o` high | C4 |
   | 4 | `idle_o` stays low one cycle after abort | C4 |
   | 5 | `done_o` high in the start cycle | C5 |
   | 6 | `start_i` while busy | C1 |
   | 7 | `ack_i` while not done | C3 |
   | 8 | `abort_i` together with `start_i` | C2 |

## 7. Writing a new provider — checklist

1. Copy `core/cvxif_example/cdfg_prov_delay.sv`, the simplest provider in the core (the
   testbench's `cdfg_prov_ref.sv` has the same ports); keep the port list and parameter
   names. Adding it to the CDFG table, step by step: `AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`.
2. Latch `operands_i`/`params_i` in the `start_i` cycle only.
3. Drive `idle_o`, `done_o`, `result_o`, `status_o` from registers (no path from
   `start_i`/`abort_i`/`ack_i` to `done_o`).
4. `done_o` high in the last compute cycle; hold it with stable `result_o`/`status_o`.
5. On `abort_i` or `ack_i`: idle next cycle, clear `done_o`.
6. Run the checker under a legal random driver, with a scoreboard on result and latency:
   with the provider in the CDFG table, the contract self-test's dispatch and `+IDX` runs
   do this from the generated reference (§6, item 2). Since Phase 2 step 13c nothing needs
   adding by hand: run `python3 util/gen_cdfg_cfg.py`, which writes the provider's checker
   `bind` (`cdfg_prov_binds.svh`) and its line in the file lists, and the contract and
   equivalence scripts take its file from `gen_cdfg_cfg.py --providers`.
