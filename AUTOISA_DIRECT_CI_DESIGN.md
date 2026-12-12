# AutoISA Direct-CI — Phase 1 Design

> Implementation of the Phase 1 "compute-only Direct-CI substrate" defined in
> [`AUTOISA_DIRECT_CI_TUTORIAL.md`](./AUTOISA_DIRECT_CI_TUTORIAL.md).
>
> Target: CVA6 `cv32a65x` (superscalar-in-issue, CV-X-IF enabled), Verilator.
> Status: **Phase 1 complete** — engine implemented, op semantics aligned to the
> tutorial, and the verification infrastructure (event instrumentation, randomized
> vectors, module-level commit/kill testbench) in place and passing; results in
> [`AUTOISA_DIRECT_CI_RESULTS.md`](./AUTOISA_DIRECT_CI_RESULTS.md).
> Phase 2 (configuration-driven CDFG providers) is tracked in
> [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md). Section 4 reflects
> the Phase-2 engine/provider split (step 3); the instruction encodings, coprocessor
> integration and behaviour described here are unchanged. How to add a CDFG to the
> Phase-2 table, step by step: [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md).

## 1. What was built

A **decoupled Direct-CI execution substrate** was added to the existing
`core/cvxif_example/` CV-X-IF coprocessor. It accepts two custom instructions,
runs them asynchronously on a small CDFG execution engine, and returns results
tagged by transaction id — while the 1-cycle combinational `copro_alu`
(`cus_add`, `cus_mac`, …) is left untouched.

The two Phase-1 operations (tutorial §10, Task 1):

| Instruction | Encoding | Function | Latency |
|---|---|---|---|
| `cus_delay rd, rs1, lat` | CUSTOM-3, funct3=`0x2` | `rd = rs1` (pure latency probe) | `1<<lat`, lat 0..4 → 1,2,4,8,16 cyc (also accepted: 5 → 32; 6, 7 → 1, see §4) |
| `cus_cdfg_demo rd, rs1, rs2, rs3, lat` | MADD (R4), funct3=`0x2` | `rd = ((rs1*rs2)+rs3) ^ (rs1+rs3)` | 3 stages × `1<<lat`, lat 0..3 → 1,2,4,8/stage |

`cus_cdfg_demo` is a small CDFG with **two parallel paths** (`rs1*rs2` and
`rs1+rs3`) and a non-trivial critical path, executed as three pipelined stages.

## 2. Architecture

```
CV-X-IF issue/register ──► is_cdfg_op? ──► REQUEST QUEUE (depth 2)
   (valid/ready/accept)                      issue_ready = queue_has_free
                                                  │ (head, engine idle, buf free)
                                                  ▼
                                         CDFG EXECUTION ENGINE (1 FSM)
                                          DELAY:     1 stage  -> rd = rs1
                                          CDFG_DEMO: 3 stages -> rd = ((rs1*rs2)+rs3)^(rs1+rs3)
                                                  │ (compute_done)
                                                  ▼
                                         RESULT BUFFER (depth 1, ready/valid)
                                                  │   result_valid = done && commit_seen && !killed
                                                  ▼
CV-X-IF result ◄── (arbiter w/ copro_alu; ALU priority) ◄── result
CV-X-IF commit/kill ──► JOB STATE (commit_seen, killed flags on queue/engine/buffer)
```

Key invariants (tutorial §3.1, §4, §8):

- `issue_ready = request_queue_has_free_entry` — **not** `!engine_busy`. An
  accepted CI may wait in the queue while the engine runs.
- Acceptance is atomic on `issue_valid && issue_ready && issue_resp.accept`; the
  full job (id, rd, operands, CDFG table index and parameter field; opcode and
  latency before Phase 2 step 6) is captured into the queue that
  cycle and no longer depends on the host holding the issue signals.
- Results, commits, and kills are all keyed on `hartid + id`.
- `result_valid = compute_done && commit_seen && !killed`. Speculative compute
  that finishes before commit stays private in the result buffer.
- **Kill wins over `engine_done` in the same cycle.** Kill handling by state:
  QUEUED → dropped (never dispatched); RUNNING → aborted; DONE → buffered result
  deleted.

## 3. Instruction encoding

Latency is an instruction-immediate selector (tutorial §2.2 allows
opcode/funct/immediate bits). The decode mask leaves the latency bits
don't-care so all latency variants decode to a single opcode; the latency
selector is read from the raw instruction in `instr_decoder.sv`. (Phase 2: since step 6
the selector is the CDFG table's parameter field from `cdfg_decode()`, and since step 7c
`instr_decoder.sv` no longer decodes these two instructions at all; the encodings below
are still accepted, as legacy aliases in the table. Since step 7d the class encoding of the
Phase-2 plan §7.1 runs through the core as well, with the macros `cus_delay_cls` /
`cus_cdfg_demo_cls`. Step 9 added a third CDFG in the class encoding only, `cus_varmul`, id 3,
macro `cus_varmul_cls rd, rs1, rs2`: rd = rs1 * rs2 in max(1, bitlen(rs2)) cycles.)

```
DELAY      R-type:  funct7[6:3]=0000 (base) | funct7[2:0]=lat_sel | funct3=010 | opcode=1111011 (CUSTOM-3)
CDFG_DEMO  R4-type:  rs3[31:27] | funct2[1:0]=lat_sel | funct3=010 | opcode=1000011 (MADD)
```

Package entries (`core/cvxif_example/include/cvxif_instr_pkg.sv`):

```systemverilog
// cus_delay rd, rs1, lat   (reads rs1 only)
instr: 32'b00000_00_00000_00000_0_10_00000_1111011,
mask:  32'b11110_00_00000_00000_1_11_00000_1111111,   // funct7[2:0] don't-care
resp:  '{accept:1, writeback:1, register_read:{1'b0,1'b0,1'b1}}, opcode:DELAY

// cus_cdfg_demo rd, rs1, rs2, rs3, lat   (reads rs1, rs2, rs3)
instr: 32'b00000_00_00000_00000_0_10_00000_1000011,
mask:  32'b00000_00_00000_00000_1_11_00000_1111111,   // funct2, rs3 don't-care
resp:  '{accept:1, writeback:1, register_read:{1'b1,1'b1,1'b1}}, opcode:CDFG_DEMO
```

`funct3=0x2` is unused in both opcode spaces, cleanly separating the new ops
from the existing ones. Assembler macros live in
`verif/tests/custom/cv_xif/cvxif_macros.h`.

## 4. Engine microarchitecture (`cdfg_engine.sv`)

**Request queue** — depth 2, two entries `q0` (head) + `q1` (tail).
`queue_free_o = !q1.valid`. Push fills the lowest empty slot; pop shifts `q1→q0`.

**Engine slot and provider** — since Phase 2 (step 3) the engine contains no datapath.
The engine slot `eng_q` holds only the identity of the running job (`valid`,
`commit_seen`, `hartid`, `id`, `rd`); the computation runs in a *provider* behind the
contract in [`AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`](./AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md):

```
queue head ──start (operands, param, idx)──► dispatcher ──► provider[idx] ──done/result──► result buffer
                 engine slot: identity only        ▲ abort (kill)   ack (result taken)
```

Since Phase 2 step 6 a job carries its CDFG table entry, not a Phase-1 opcode: the
coprocessor decodes the instruction with `cdfg_cfg_pkg::cdfg_decode()` and the queue holds
the table index `idx` (selects the provider) and the parameter field `param` (for these two
CDFGs, `lat_sel`); the CDFG id names the job in the `ACCEPT` trace and, since step 7a, is
kept in the queue entry too, for the later trace events of plan step 10. The engine's provider is
`cdfg_dispatch.sv`: it starts the provider at `idx` and routes `ack`/`abort` to the one
holding the job. The providers, one per table entry, are instantiated by the generated
`cdfg_prov_bank.sv`: `cdfg_prov_delay.sv` and `cdfg_prov_demo.sv` (Phase 2 steps 3-5 moved
the two Phase-1 datapaths there unchanged), and since step 9 `cdfg_prov_varmul.sv`, a
shift-add multiply that takes one bit of rs2 per cycle and ends after its highest set bit (the
first latency that depends on operand data; added without changing the engine, the
dispatcher or the coprocessor). The flow of the two datapaths is unchanged
(`DELAY` is the one-stage case, in its own provider):

```
P_IDLE ──start──► P_RUN1 ──cnt──► {DELAY: done, rd=rs1}
                           │
                           (CDFG) ──► P_RUN2 ──cnt──► P_RUN3 ──cnt──► done, rd=...
```

| Stage | State | Computes (parallel where shown) |
|---|---|---|
| 1 | `P_RUN1` | `n_mul = rs1*rs2`  ‖  `n_addB = rs1+rs3` |
| 2 | `P_RUN2` | `n_addA = n_mul + rs3` |
| 3 | `P_RUN3` | `rd = n_addA ^ n_addB` |

Each stage counts down `cnt = 1<<lat_sel` cycles. `cnt` is 6 bits wide, so for
`lat_sel` 6 and 7 the count truncates to 0 and the stage ends in its first cycle (one
cycle in total for `cus_delay`). This is the intended, tested behaviour (Phase-2 plan,
decision 5). `done` is raised in the last compute
cycle and held until the engine acknowledges it, which it does in that same cycle (the
result buffer is always free then), so the latencies are those of Phase 1. A kill of the
running job (`eng_kill`) aborts the provider immediately and discards the compute.

The Phase-1 in-engine FSM (`E_IDLE/E_RUN1..3/E_HOLD`) survives only as the frozen
reference model `verif/tb/cvxif_cdfg/cdfg_engine_phase1_ref.sv`, against which the
refactored engine is checked cycle by cycle (`verif/regress/autoisa_direct_ci_equiv.sh`).

**Result buffer** — depth 1 (`rbuf`). A computed result deposits only when the
buffer is free (`bbuf_free = !rbuf.valid`), so an unconsumed result is never
overwritten. The buffer drains on `result_valid && result_ready`, or is deleted
if its job is killed.

**Job state** — `commit_seen` / `killed` are carried as flags on the queue
entries and the result buffer; the engine slot carries `commit_seen` only (a killed
running job is aborted at once, so it needs no `killed` flag). The same-cycle commit-at-issue of the
real core is captured at push time (`init_commit_seen`), so directed tests see
results as soon as compute completes.

## 5. Coprocessor integration (`cvxif_example_coprocessor.sv`)

- **Issue routing**: `is_cdfg_op = issue_valid && cdfg_decode(instr).hit`.
  `issue_ready = is_cdfg_op ? (cdfg_rs_ready && queue_free) : (dec_ready && ~alu_busy)`.
  `copro_alu` is inert for the new opcodes (its `case` hits `default`, `valid=0`).
- **CDFG issue path** (Phase 2 step 7b, plan decision 7): on a table hit the coprocessor
  answers the request itself, from the table entry: accept, `writeback` and
  `register_read`; `cdfg_rs_ready` waits for every register the CDFG reads (rs3 whenever
  `NrRgprPorts >= 3`, since Phase 2 step R); the engine gets those registers (others zero), and the job identity
  straight from the request (hartid, transaction id, `rd = instr[11:7]`). Since step 7c
  `instr_decoder` decodes only the ALU instructions; a simulation-only check stops the run
  if it and `cdfg_decode()` ever both claim an instruction. Since step 7d the class encoding
  (opcode NMADD, CDFG id in funct3) runs through the real core as well as the Phase-1
  aliases (`cvxif_cdfg_class.S`); an id the table does not configure, or an undeclared
  parameter bit, raises an illegal-instruction exception (`cvxif_cdfg_class_illegal.S`).
- **rs3 gating on `cv32a65x`** (found in step 7d, confirmed 2026-12-10, **fixed in Phase 2
  step R**, plan §4.4): `ariane.sv` passes the core's `NrRgprPorts`, which is 6 on this
  superscalar target (3 registers per instruction x 2 issue ports). Before the fix, every
  `NrRgprPorts == 3` guard in the coprocessor (`instr_decoder`, the CDFG issue path,
  `copro_alu`) was false there. The coprocessor
  never waits for `rs_valid[2]`. The core, in contrast, keeps stalling on a pending rs3 that
  `register_read[2]` asks for, and does not ack the issue, so it presents the instruction
  again; the coprocessor then accepts it again. A step-7d break first showed this with a
  delay forced to read rs3 behind a divide: four `ACCEPT`s of one instruction.
  The reproducer `verif/tests/custom/cv_xif/cvxif_cdfg_rs3_raw.S` puts a long divide into
  the rs3 of `cus_cdfg_demo` and of `cus_mac`. Its results on cv32a65x before the fix,
  identical on the Phase-1 RTL (`2d1b07e68`) and the Phase-2 RTL:
  - `cus_cdfg_demo` (CDFG path): one instruction is accepted nine times while the divide
    runs. `rd` receives the value computed with rs3's **old** value: `0x0033bb66` against
    `0x0074ab66` with the divide's. In the warm second run the core stops committing, and
    the testbench ends the test at its cycle limit (2,000,013 cycles). The extra results
    carry a reused transaction id; whether they cause the hang was not traced.
  - `cus_mac` (ALU path): `rd = rs1 * rs2` with no rs3 at all, because `copro_alu` also
    drops rs3 when `NrRgprPorts != 3` (note in §6).

  On cv32a60x (`NrRgprPorts = 3`) every case passes, with one `ACCEPT` per CDFG instruction.
  This accounts for the Phase-1 "rs3 unreliable under RAW" limitation (results doc §2): the
  coprocessor computes with whatever rs3 holds before its producer finishes, a coprocessor
  fault rather than one in the core's forwarding. (Phase 1's randomized test was not rerun.)

  **The fix (Phase 2 step R):** the nine guards test `NrRgprPorts >= 3`: one in the CDFG
  issue path, one in `instr_decoder.sv` (ALU issue), seven in `copro_alu.sv`. With CV-X-IF
  the core has 3 ports or, dual-issue, 6, and sends 3 registers per instruction either way,
  rs3 in slot 2. So `>= 3` holds exactly when an instruction carries rs3; `cdfg_engine.sv`
  already tested it that way. The reproducer is now a regression test in the one command:
  every case passes on cv32a65x and cv32a60x, with one `ACCEPT` per CDFG instruction. The
  values change on cv32a65x where an ALU instruction reads a nonzero rs3, which four upstream
  tests do without checking the result (plan §4.4). The step-8 differential gives its
  Phase-1 reference the same fix. Passing `NrRgprPorts / NrIssuePorts` from `ariane.sv`
  would have been the alternative; it changes a file outside `core/cvxif_example/`.
  Not part of this fault, fixed separately in step R.4 (decision 15): the upstream
  `ADD_RS3_R` wrote a fixed x10 while the core tracked its rd field (which names rs3), so a
  dependent instruction close behind it read wrong values. It now writes the rd field:
  `cus_add_rs3_rtype rs1, rs2, rs3` means rs3 = rs1 + rs2 + rs3, and the core's hazard
  tracking names the register written. Regression test `cvxif_add_rs3_rtype.S` (plan §6
  risk 6).

  **The issue checker (Phase 2 step 12b, decision 21).** The fix above has a check of its
  own: `core/cvxif_example/cvxif_issue_checker.sv`, simulation only, bound to the
  coprocessor. In a cycle with `issue_valid && issue_ready && issue_resp.accept`, every
  register in `issue_resp.register_read` must have its `rs_valid` bit; otherwise the test
  stops with `CVXIF ISSUE VIOLATION` (in its `.log.iss`). Before it, the `instr_decoder.sv`
  guard set back to `== 3` passed every test: the core re-presents an instruction while its
  registers are pending, the decoder accepted it each time, and the core keeps only the last
  result, the one computed with rs3. With the checker, that break fails `cvxif_cdfg_rs3_raw` and
  `cvxif_add_rs3_rtype`, and the CDFG-path guard set back fails `cvxif_cdfg_rs3_raw` at the
  checker instead of at the cycle limit. The whole file is inside
  `` `ifdef CVXIF_ISSUE_CHECK ``; the one command and the step-8 differential define it
  (`+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK`), every other build sees an empty file.
- **Accept pulse**: `cdfg_push = is_cdfg_op && cdfg_rs_ready && queue_free`.
- **Result arbitration**: the ALU result is a single-cycle pulse with no buffer,
  so it takes priority; the CDFG result (buffered) is granted on any ALU-idle
  cycle. `cdfg_grant = cdfg_result_valid && !alu_valid`; the engine's
  `result_ready_i = cvxif_req_i.result_ready && cdfg_grant`.
- **Commit & backpressure**: the previously-ignored `cvxif_req_i.commit(_valid)`
  and `cvxif_req_i.result_ready` are now wired to the engine.

## 6. Core changes required for rs3 forwarding

`cus_cdfg_demo` reads rs3. On the superscalar `cv32a65x` target
(`SuperscalarEn=1`, `NrIssuePorts=2`), rs3 was silently dropped to 0 because two
core spots gated rs3's width on `NrRgprPorts == 3` *exactly* — a single-issue
assumption. With the 6 read ports needed for 3-operand superscalar forwarding
(`NrRgprPorts/NrIssuePorts = 3`), rs3 truncated to `FLen` bits (≈0 with no FPU).

| File | Change |
|---|---|
| `core/include/issue_stage.sv` | `rs3_len_t` width gate: `NrRgprPorts==3` → `(NrRgprPorts/NrIssuePorts)==3` |
| `core/issue_read_operands.sv` | `rs3_res` width gate (same fix) |
| `core/include/build_config_pkg.sv` | `NrRgprPorts = CvxifEn ? (Superscalar?6:3) : (Superscalar?4:2)` — give CV-X-IF targets a 3rd operand-per-instruction read port |

These conditions are equivalent for every existing (non-CV-X-IF-superscalar)
config, so other regressions are unaffected. See the project memory entry
`cvxif-rs3-forwarding-superscalar-bug` for the full debugging trail.

> Note: the pre-existing `copro_alu.sv` MAC unit had its own `NrRgprPorts == 3`
> exact checks, so `cus_mac` with non-zero rs3 dropped rs3 under the 6-port config
> (confirmed on cv32a65x by `cvxif_cdfg_rs3_raw.S`, case 3). Fixed in Phase 2 step R
> (`>= 3`, §5), together with the same exact checks that kept the coprocessor from waiting
> for rs3 to be valid (§5, "rs3 gating", found in Phase 2 step 7d, confirmed 2026-12-10).

## 7. Protocol mapping to the tutorial

| Tutorial requirement | Where implemented |
|---|---|
| Acceptance handshake captures full job (§4) | `cdfg_push` → queue push |
| Asynchronous execution, id correlation (§5) | engine + result tagged by `id` |
| Independent scalar overlap (§5.2) | CI offloaded + decoupled; native scalars run on the core ALU meanwhile |
| Dependent consumer waits (§6) | result returns by `id`; core scoreboard handles RAW (exercised by dependency test cases) |
| Result backpressure, stable payload (§6.1) | `rbuf` holds under `!result_ready`; deposit only when buffer free |
| Two-phase commit gate (§8.1) | `result_valid = done && commit_seen && !killed` |
| Kill QUEUED/RUNNING/DONE + race (§8.4) | drop / abort / delete; `deposit_now` gated on `!killed` |
| In-order retirement (§5.3) | unchanged core behavior |

The tutorial (§8.5) notes the example coprocessor did not consume the commit
interface and defers full-core `commit_kill` validation. This implementation
**does** consume it, but the real core still drives `commit_kill=0`, so kill is
only exercisable at module level — the remaining testbench work. The unit testbench
(`verif/tb/cvxif_cdfg/cdfg_tb.sv`) does that for the Phase-1 operations and, since Phase 2
step 9e, for `cus_varmul`: kill while running and in its done cycle, backpressure 1/2/4/8,
a delay/varmul/demo queue and 132 randomized vectors. Since Phase 2 step 11 it runs the whole
matrix for every CDFG in the table, against a reference generated from the table
(`cdfg_ref_pkg.sv`): kill queued, running, in the done cycle and buffered, backpressure
1/2/4/8, queue-full, the commit gate and randomized jobs; then every ordered pair of CDFGs
back to back and a mixed stream of 300 jobs.

## 8. File inventory

**New**
- `core/cvxif_example/cdfg_engine.sv` — the Direct-CI substrate (queue + engine slot + result buffer + job state; no datapath since Phase 2 step 3).
- `core/cvxif_example/cdfg_dispatch.sv` — table-driven dispatcher: starts the provider of the job's table index, routes `ack`/`abort` to the provider holding the job (Phase 2 step 6; replaced the transitional `cdfg_prov_legacy.sv`).
- `core/cvxif_example/cdfg_prov_bank.sv` — generated from `config/cdfg/cdfg_table.yaml`: one provider instance per CDFG (Phase 2 step 6).
- `core/cvxif_example/cdfg_prov_delay.sv` — the `cus_delay` provider (Phase 2 step 4).
- `core/cvxif_example/cdfg_prov_demo.sv` — the `cus_cdfg_demo` provider (Phase 2 step 5).
- `core/cvxif_example/cdfg_prov_varmul.sv` — the `cus_varmul` provider (Phase 2 step 9).
- `verif/tests/custom/cv_xif/cvxif_delay.S`, `cvxif_cdfg_demo.S` — directed self-check tests.
- `verif/tests/custom/cv_xif/cvxif_cdfg_class.S`, `cvxif_cdfg_class_illegal.S` — the class
  encoding through the real core: every configured id and parameter value, read-after-write
  on rs1, the unused rs3 checked by timing; and the encodings the table must reject (Phase 2
  step 7d).
- `verif/tests/custom/cv_xif/cvxif_cdfg_varmul.S`, `autoisa_direct_ci_varmul.c` — `cus_varmul`
  through the real core: 84 directed cases whose measured latencies are checked against the
  table, and 167 randomized vectors against a C reference (Phase 2 step 9d).
- `verif/tests/custom/cv_xif/cvxif_cdfg_rs3_raw.S`, `cvxif_add_rs3_rtype.S` — regression tests
  of step R: instructions that read an rs3 still being written (R.1), and `ADD_RS3_R`'s
  destination (R.4).
- `core/cvxif_example/cvxif_issue_checker.sv` — simulation-only CV-X-IF issue checker bound
  to the coprocessor; empty unless `CVXIF_ISSUE_CHECK` is defined (Phase 2 step 12b, §5).
- `verif/tests/custom/cv_xif/cvxif_cdfg_macros.h` — generated from the table: the class-encoded
  `<mnemonic>_cls` macros and the ids no CDFG uses (`CDFG_FREE_IDS`, which
  `cvxif_cdfg_class_illegal.S` expects to be rejected) (Phase 2 step 13a).
- `verif/tests/custom/cv_xif/cvxif_cdfg_ref.h`, `autoisa_direct_ci_table.c` — the generated C
  reference (`cdfg_ref_result()`, `cdfg_ref_latency()`, `cdfg_exec()` to issue any table entry
  with any legal parameter value) and the full-core test that runs every table index and legal
  parameter value against it: 4^n + 8 jobs per legal parameter combination (n = registers
  read), 408 for the three CDFGs of Phase 2 (Phase 2 step 13b).
- `verif/tb/cvxif_cdfg/cdfg_prov_binds.svh` — generated: a provider contract checker bound to
  every provider module, included by the unit, contract and equivalence testbenches (Phase 2
  step 13c).

**Modified**
- `core/cvxif_example/include/cvxif_instr_pkg.sv` — `DELAY`/`CDFG_DEMO` opcodes + entries (Phase 2 step 7c removed the two entries; the opcode values stay for the frozen Phase-1 engine and the testbenches).
- `core/cvxif_example/instr_decoder.sv` — emitted `latency_sel_o` (Phase 2 step 7c restored the upstream file; step R changed its rs3 guard to `NrRgprPorts >= 3`).
- `core/cvxif_example/copro_alu.sv` — the MAC unit (Phase 1); since Phase 2 step R its rs3 guards test `NrRgprPorts >= 3`, and since step R.4 `ADD_RS3_R` writes its rd field instead of x10.
- `core/cvxif_example/cvxif_example_coprocessor.sv` — engine instance, issue routing, result arbiter, commit/backpressure wiring; since Phase 2 step 6 also `cdfg_decode()` of the instruction for the engine, and since step 7b the CDFG issue path that answers CDFG instructions from the table; since step 7c a simulation-only check that `instr_decoder` and `cdfg_decode()` never both claim an instruction.
- `core/include/issue_stage.sv`, `core/issue_read_operands.sv`, `core/include/build_config_pkg.sv` — rs3 forwarding fixes.
- `core/Flist.cva6`, `core/Flist.cva6_gate` — added `include/cdfg_cfg_pkg.sv`, `cdfg_engine.sv`, `cdfg_prov_delay.sv`, `cdfg_prov_demo.sv`, `cdfg_prov_varmul.sv`, `cdfg_prov_bank.sv` and `cdfg_dispatch.sv`. `core/Flist.cva6` alone also lists `cvxif_issue_checker.sv` (step 12b). Since Phase 2 step 13c the provider lines sit between `// BEGIN CDFG providers` and `// END CDFG providers` marker lines, and `util/gen_cdfg_cfg.py` writes them from the table (as it does in `verif/tb/cvxif_cdfg/Flist.cdfg`).
- `verif/tests/custom/cv_xif/cvxif_macros.h` — `cus_delay` / `cus_cdfg_demo` macros; since
  Phase 2 step 7d also the class-encoded `cus_delay_cls` / `cus_cdfg_demo_cls`, and since
  step 9c `cus_varmul_cls`. Since step 13a the class-encoded macros are generated into
  `cvxif_cdfg_macros.h`, which this file includes.
- `verif/tests/testlist_cvxif.yaml` — testlist entries.

## 9. Build & run

```bash
source .venv/bin/activate          # RISCV, CV_SW_PREFIX, Verilator 5.008, Spike (AUTOISA_DIRECT_CI_SETUP.md)
source verif/sim/setup-env.sh
export DV_SIMULATORS=veri-testharness          # no Spike: custom opcodes
export DV_OPTS="--issrun_opts=+debug_disable=1+UVM_VERBOSITY=UVM_NONE"
cd verif/sim
python3 cva6.py --testlist=../tests/testlist_cvxif.yaml --test cvxif_cdfg_demo \
    --iss_yaml cva6.yaml --target cv32a65x --iss=$DV_SIMULATORS $DV_OPTS
# likewise: --test cvxif_delay , --test cvxif_mac , --test cvxif_cdfg_class ,
#           --test cvxif_cdfg_class_illegal , --test cvxif_cdfg_varmul ,
#           --test autoisa_direct_ci_varmul , --test cvxif_cdfg_rs3_raw ,
#           --test cvxif_add_rs3_rtype
```

The whole suite (unit testbench, all directed tests, CSV reports, and the Phase-2 stages:
provider contract self-test, configuration checks, engine equivalence, timing check) is one
command: `bash verif/regress/run_autoisa_direct_ci_all.sh`.

Pass/fail is reported by the Verilator testbench as `*** SUCCESS *** (tohost = 0)`
or `*** FAILED *** (tohost = 1)` in the `*.log.iss`.
