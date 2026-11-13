# AutoISA Direct-CI — CDFG Provider Contract (Phase 2, step 1)

> Part of [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md).
> Checker: `verif/tb/cvxif_cdfg/cdfg_provider_checker.sv`.
> Reference provider (template): `verif/tb/cvxif_cdfg/cdfg_prov_ref.sv`.
> Self-test: `bash verif/regress/autoisa_direct_ci_provider_contract.sh`; it also runs as stage
> `[3/3]` of `verif/regress/run_autoisa_direct_ci_all.sh`.
> Status (2026-11-12): contract, checker, reference provider and self-test are done and passing.
> **No provider is connected to the engine yet** — `cdfg_engine.sv` is unchanged from Phase 1;
> the engine-side wiring in §5 is the specification for plan step 3.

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

## 5. How the engine will drive it (implemented in step 3, documented here)

| Contract signal | Engine-side source (current `cdfg_engine.sv` name) |
|---|---|
| `start_i` | The cycle a live queue head is popped into the engine: `eng_take_run`. |
| `abort_i` | `eng_q.valid && eng_killed_now`: a job occupying the slot is killed. Kill still wins over done in the same cycle. **The `eng_q.valid &&` term is required** (see below). |
| `ack_i`  | `done_o && bbuf_free && !eng_killed_now` — the cycle the result is deposited into the result buffer (today's `deposit_now`). |

Consequences to carry into the refactor:

- **Stale `killed` flag (hazard, verified in the current code).** When a running job
  is killed, the abort branch clears `eng_d.valid` but not `eng_d.killed` (it was set
  by `if (kill_for(eng_q)) eng_d.killed = 1`, and `eng_q <= eng_d` keeps it) until
  `eng_take_run` reloads the slot. So in `E_IDLE`, `eng_killed_now` stays high.
  Phase 1 never notices because nothing reads it there. With `abort_i` mapped to
  bare `eng_killed_now`, the next `eng_take_run` would drive `start_i` and `abort_i`
  together (violating C2), and a provider that gives abort priority would silently drop
  the start and the engine would wait forever for a `done_o`. Gate abort with
  `eng_q.valid`, or clear `killed` when the slot is released.

- The Phase-1 `E_HOLD` state and `res_q` register are replaced by the provider's
  level-held `done_o`/`result_o`.
- The `DONE` trace line must print only on the **first** cycle `done_o` is seen
  (today it prints once because the FSM leaves RUN immediately), not every held cycle.
- Per analysis of the current engine, `bbuf_free` is always true when a job
  finishes (the engine only dispatches when the buffer is free and nothing else
  fills it), so `E_HOLD` is unreachable today and the engine will never delay
  `ack_i` in normal operation. **The late-`ack_i` path is therefore not exercised
  by the Phase-1 engine tests.** It is covered at the provider level by the
  self-test below, and step 11/12 must keep a test that holds `ack_i` off through
  the engine. Do not relax dispatch to make it reachable; that would change timing.
- For step 7: the `ACCEPT` trace prints `opcode_i.name()`. With the single `CDFG`
  opcode class it must print the per-`cdfg_id` name, or the CSVs lose parity.

## 6. Verifying a provider

1. Instantiate `cdfg_provider_checker` next to the provider (simulation only; do
   not add it to `core/Flist.*`). It is procedural + `$fatal` on purpose:
   Verilator evaluates concurrent assertions only with `--assert`, which neither the
   cdfg unit-test script nor the core Makefile passes.
   The checker is already listed in `verif/tb/cvxif_cdfg/Flist.cdfg` so the engine unit
   testbench can use it, but `cdfg_tb.sv` does not instantiate it yet: do that on the
   engine-provider boundary as the first act of plan step 3, so a mis-wired `abort_i`
   (the stale-`killed` hazard in §5) fails as a C2 violation instead of a hang.
2. Drive it with a protocol-legal engine model. `cdfg_provider_contract_tb.sv` is a
   template: random start / late ack / abort in every state, scrambled operands,
   a scoreboard for result and exact latency, and a coverage floor.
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

1. Copy `cdfg_prov_ref.sv`; keep the port list and parameter names.
2. Latch `operands_i`/`params_i` in the `start_i` cycle only.
3. Drive `idle_o`, `done_o`, `result_o`, `status_o` from registers (no path from
   `start_i`/`abort_i`/`ack_i` to `done_o`).
4. `done_o` high in the last compute cycle; hold it with stable `result_o`/`status_o`.
5. On `abort_i` or `ack_i`: idle next cycle, clear `done_o`.
6. Run the checker under a legal random driver, with a scoreboard on result and latency.
