# AutoISA Direct-CI — Adding a CDFG

This document explains how to add a new custom instruction ("CDFG") to the CV-X-IF example
coprocessor of this repository, and how to prove it works. It is for an engineer who knows
SystemVerilog and RISC-V but not this project. Follow the steps in order; each says what to
write, where, and what to run.

**The rule to know before you start.** If the new CDFG's latency depends on one of its
parameters, or on its operand data, you must also add a directed full-core test that measures
that latency, and commit the CSV it produces (step 5). The configuration checks compare the
table's latency expression with those measurements, and fail without them. A CDFG whose latency
is a constant needs no such test.

Background, if you want it: the shared engine and the provider boundary are described in
[`AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md`](./AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md), the
Phase-1 design in [`AUTOISA_DIRECT_CI_DESIGN.md`](./AUTOISA_DIRECT_CI_DESIGN.md), and the
history and decisions in [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md).

## How it fits together

A CDFG is one instruction of a single opcode class: opcode NMADD (`1001111`), with the CDFG's
id in funct3 and its parameters in instr[31:25]. The coprocessor decodes it from a table,
queues it in a shared engine (`core/cvxif_example/cdfg_engine.sv`), and the engine runs it on
the CDFG's **provider**: a small RTL module that computes the result. The engine handles
everything else (queue, commit and kill, result buffer, trace).

You write two things: an entry in the table `config/cdfg/cdfg_table.yaml`, and the provider
`core/cvxif_example/<provider>.sv`. The generator `util/gen_cdfg_cfg.py` turns the table into
everything else that depends on it:

| Generated | What it is |
|---|---|
| `core/cvxif_example/include/cdfg_cfg_pkg.sv` | the table and the decoder, in SystemVerilog |
| `core/cvxif_example/cdfg_prov_bank.sv` | one instance of each CDFG's provider |
| `verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv` | testbench reference: the `reference` and `latency` expressions as functions |
| `verif/tb/cvxif_cdfg/cdfg_prov_binds.svh` | a contract checker bound to every provider module (testbenches) |
| `verif/tests/custom/cv_xif/cvxif_cdfg_macros.h` | the assembler macro `<mnemonic>_cls` of each CDFG, and the ids no CDFG uses |
| `verif/tests/custom/cv_xif/cvxif_cdfg_ref.h` | C reference for the full-core tests, and `cdfg_exec()` to issue any CDFG |
| the lines between `BEGIN CDFG providers` and `END CDFG providers` in `core/Flist.cva6`, `core/Flist.cva6_gate` and `verif/tb/cvxif_cdfg/Flist.cdfg` | the provider files in the file lists |

Never edit a generated file or a marked block by hand: `python3 util/gen_cdfg_cfg.py --check`
fails if one differs from what the table gives. Never edit
`verif/tb/cvxif_cdfg/cdfg_engine_phase1_ref.sv` or
`verif/tb/cvxif_cdfg/cdfg_phase1_decode_ref_pkg.sv` either: they are frozen references.

Once the generator has run, the new CDFG is checked with no further edit by: the engine unit
testbench (every index of the table), the provider contract self-test (every index), the engine
equivalence check (a mutation per table entry), the timing check (every provider), the
illegal-encoding test (the ids that stay free), and the full-core test
`verif/tests/custom/cv_xif/autoisa_direct_ci_table.c` (every legal parameter value of every CDFG against the C reference).
Step 7.3 lists every file that changes, generated or written by you; a change anywhere else
means something in this document or in the checks is wrong.

## 0. Before you start

1. Activate the environment, from the repository root:
   ```bash
   source .venv/bin/activate
   ```
   The tools are described in [`AUTOISA_DIRECT_CI_SETUP.md`](./AUTOISA_DIRECT_CI_SETUP.md);
   `bash verif/regress/autoisa_setup.sh --check` says whether they are all in place.
   Stage 4 below needs the host C compiler `cc`; stage 6 needs the synthesis tools of SETUP
   §4.7.
2. Start from a clean tree (`git status --short` prints nothing) and run the regression once,
   keeping its output and the full-core cycle counts in `tools/cdfg_add/` (`tools/` is
   git-ignored):
   ```bash
   mkdir -p tools/cdfg_add && touch tools/cdfg_add/stamp
   bash verif/regress/run_autoisa_direct_ci_all.sh 2>&1 | tee tools/cdfg_add/before.log
   find verif/sim/out_autoisa_direct_ci/veri-testharness_sim -name '*.cv32a65x.log.iss' \
        -newer tools/cdfg_add/stamp | sort | while read -r f; do
     printf "%s %s\n" "$(basename "$f" .cv32a65x.log.iss)" \
       "$(grep -oE '(SUCCESS|FAILED) \*\*\* .*after [0-9]+ cycles' "$f" | tail -1)"
   done > tools/cdfg_add/before_cycles.txt
   grep -c '\[cdfg\] ACCEPT' verif/sim/out_autoisa_direct_ci/veri-testharness_sim/autoisa_direct_ci_table.cv32a65x.log.iss \
        > tools/cdfg_add/before_jobs.txt
   ```
   The regression takes 4-5 minutes, and 5-6 when it rebuilds the core (step 6 does);
   `autoisa_direct_ci_table` makes it longer as the table grows. It must print
   `ALL AUTOISA DIRECT-CI VERIFICATION PASSED`, followed by the list of CSV reports
   (`grep -c 'ALL AUTOISA DIRECT-CI VERIFICATION PASSED' tools/cdfg_add/before.log` prints 1).
   `git status --short results/` must print nothing.
   `before_cycles.txt` has one line per test in `TESTS` of `verif/regress/autoisa_direct_ci.sh`,
   each `SUCCESS`. The `-newer` filter keeps only the logs this run wrote: the
   output folder is never cleaned, so it may hold logs of tests that no longer exist (for
   example from an earlier try on another branch). `before_jobs.txt` holds the number of jobs
   `autoisa_direct_ci_table` ran, which it does not print; step 7.1 needs it, and step 6
   overwrites the trace it is counted from.
3. Choose:
   - an **id**: a value in 1..7 that no CDFG uses. `python3 util/gen_cdfg_cfg.py --list`
     shows the ids in use; `CDFG_FREE_IDS` in `verif/tests/custom/cv_xif/cvxif_cdfg_macros.h`
     lists the free ones. Id 0 is reserved. An id is never reused or renumbered;
   - a **name** (lower_snake_case). Its upper-case form appears in the trace and the CSVs;
   - a **mnemonic** (lower_snake_case), for the assembler macro `<mnemonic>_cls`;
   - a **provider** module name. Use `cdfg_prov_<something>`: the equivalence check names its
     mutation after the provider without that prefix.

## 1. Add the table entry

Append an entry to the `cdfgs:` list of `config/cdfg/cdfg_table.yaml`. The comment block at the
top of that file is the schema. Three of its entries make good examples: `delay` (one
parameter, latency set by it), `cdfg_demo` (three operands, so only 2 parameter bits) and
`varmul` (no parameters, latency set by operand data). The fields:

```yaml
  - id: <1..7, unused>
    name: <name>
    mnemonic: <mnemonic>
    provider: <provider>
    description: >-
      <one or two sentences: what rd is, and how long it takes>
    operands:                       # in rs1, rs2, rs3 order; only the registers it reads
      - {reg: rs1, name: a}
      - {reg: rs2, name: b}
    params:                         # [] if none; packed from instr[25] up, in this order
      - {name: <p>, width: <bits>, values: [...]}   # values: optional, default all
    result: {writeback: true, status_width: 0}
    reference: "<expression for rd>"
    latency: "<expression for the cycle count>"
```

- **operands.** Each is `{reg: rs1|rs2|rs3, name: <name>}`. The provider sees all three source
  registers as `operands_i[0]`, `[1]`, `[2]` = rs1, rs2, rs3, whatever the list says; the list
  says which registers the core must read (and wait for).
- **params.** Each is `{name, width}` plus an optional `values` list (the legal values; default
  every value of the width). They are packed LSB first: the first parameter starts at bit 0 of
  the parameter field (instr[25]), the next one right above it, and so on. All of them together
  may use 7 bits (instr[31:25]), or only 2 bits (instr[26:25]) when rs3 is an operand, because
  instr[31:27] then holds rs3. Undeclared bits of the field must be 0 in an instruction. The
  tests use only the listed `values`.
- **Names.** Operand and parameter names are lower_snake_case, unique within the entry, and not
  `rd`, `rs1`, `rs2`, `rs3` or `x<n>`.
- **result.** Use `writeback: true, status_width: 0` (see Limits).
- **reference.** The value written to rd, over the operand and parameter names. Arithmetic is
  modulo 2^XLEN.
- **latency.** The number of cycles the provider takes, counted as in step 2: from its start
  cycle to the first cycle `done_o` is high. It must be exactly what your RTL does, for every
  legal parameter value and every operand value. It may use operand names (a data-dependent
  latency) and parameter names. The generator requires 1..65535 cycles for every legal
  parameter value with the operands at 0, 1 and all-ones.
- **Expressions** may use integer constants, the names, `+ - * & | ^ << >>`, unary `-` and `~`,
  `bitlen(x)` (bits needed to write x; 0 for 0), and `x if a <cmp> b else y` with exactly one
  comparison (`< <= > >= == !=`) as its condition.
- Do not add a `legacy_alias`: it exists only so that the Phase-1 encodings keep working.

## 2. Write the provider

Create `core/cvxif_example/<provider>.sv` declaring `module <provider>`. The generator checks
that this file exists and declares that module. Copy `core/cvxif_example/cdfg_prov_delay.sv`
(the simplest provider) and keep its parameter and port list exactly:

```systemverilog
module <provider> #(
  parameter int unsigned XLEN     = 32,
  parameter int unsigned PARAM_W  = <your parameter bits, at least 1>,
  parameter int unsigned STATUS_W = 1
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  logic                 start_i,     // begin a job: operands_i, params_i valid this cycle only
  input  logic                 abort_i,     // drop the job, idle next cycle
  input  logic                 ack_i,       // the engine took the result, idle next cycle
  input  logic [2:0][XLEN-1:0] operands_i,  // rs1, rs2, rs3
  input  logic [PARAM_W-1:0]   params_i,    // the parameter field
  output logic                 idle_o,
  output logic                 done_o,
  output logic [XLEN-1:0]      result_o,
  output logic [STATUS_W-1:0]  status_o
);
```

The core instantiates it with `PARAM_W = 7`; the defaults only matter for tools that build the
module alone. What it must do (the full rules, C1-C6, are in §3-§4 of the provider contract):

- **Capture at start.** `operands_i` and `params_i` are valid only in the cycle `start_i` is
  high. Store what you need in that cycle.
- **Parameters** sit in `params_i` at the bit positions of step 1: the first parameter at
  `params_i[width-1:0]`, the next right above it. `cdfg_prov_delay` reads its 3-bit `lat_sel`
  as `params_i[2:0]`.
- **Latency.** Call the start cycle cycle 0. The latency L (at least 1) is the first cycle in
  which `done_o` is high. `done_o` must come from registers only (no path from `start_i`,
  `abort_i` or `ack_i`), and rise in the last compute cycle, not one cycle after it. The idiom
  of the committed providers: load a counter with L at start, `done_o = busy && cnt <= 1`, and
  count down while not done. This L is what the table's `latency` expression must give.
- **Hold.** Keep `done_o`, `result_o` and `status_o` stable until `ack_i` or `abort_i`; after
  either, be idle (`idle_o` high, `done_o` low) in the next cycle. `abort_i` can come in any
  state. `idle_o` is high exactly when no job is inside.
- **No residue.** A job started after an abort must not see state of the aborted one.
- **`status_o`**: tie it to `'0`.
- **One cycle of logic.** The timing check (stage 6) requires the worst register-to-register
  path of the provider to be at most 0.9 of the core multiplier's. Split long arithmetic over
  several cycles and count them in the latency. Logic from your registers to `result_o` or
  `done_o` is allowed (`cdfg_prov_varmul` adds its last partial product there); it continues
  into the engine's registers and is judged in the `cdfg_engine` design.
- Do not start a comment line with the word `verilator`: Verilator reads it as a directive.

Do not add the file to any file list yourself: step 3 does it.

## 3. Run the generator

```bash
python3 util/gen_cdfg_cfg.py
```

It validates the table, checks the provider file, and prints one line per output: `wrote` for
the files and file-list blocks that changed, `unchanged` for the others. For a new CDFG expect
`wrote` for all six generated files and the three file-list blocks. An error names the entry and
the field (see Troubleshooting) and writes nothing.

Then check:

```bash
python3 util/gen_cdfg_cfg.py --check       # every line says "is up to date"
python3 util/gen_cdfg_cfg.py --list        # your id, mnemonic, provider and its .insn line
python3 util/gen_cdfg_cfg.py --providers   # your entry, with its provider file
```

The `.insn` line of `--list` is what `<mnemonic>_cls` expands to. The macro's arguments are rd,
then the operand registers in the order of `operands`, then the parameter values in the order of
`params`; for example `cus_delay_cls a3, a0, 4` and `cus_cdfg_demo_cls a3, a0, a1, a2, 2`.

Optional, about 10 seconds: synthesize the provider alone and inside the engine, as stage 6
will. This is also the quickest way to see whether the provider compiles:

```bash
python3 pd/cdfg_timing/cdfg_timing.py --designs <provider> cdfg_engine core_multiplier \
    --max-ratio 0.9 --out tools/cdfg_add/timing | grep '^\[cdfg_timing\]'
```

It prints progress lines (`done ...` per design and variant, `written: ...`), then the check
lines of stage 6. A provider that does not compile stops it with `yosys failed on ...` and the
end of the Yosys log.

## 4. Record the golden values

`test_table_values` in `util/test_gen_cdfg_cfg.py` holds the expected encoding of every CDFG, as
a check on the generator. Add an entry for yours to its `want` dictionary, next to the others:

```python
        "<name>": dict(id=<id>, instr=0x...., mask=0x...., register_read=0b..., param_mask=0b...,
                       alias=None),
```

Work the values out by hand from the encoding rules. Do not copy them from the generator's
output: that would make the check meaningless.

- `instr = 0x0000004F | (id << 12)` (NMADD with the id in funct3).
- `param_mask = (1 << P) - 1`, where P is the total width of the parameters (0 if none).
- `mask = 0x0000707F | (Z << 25)`. The CDFG owns 7 bits of the parameter field (0x7F), or 2
  bits (0x3) if rs3 is an operand; Z is the owned bits it does not declare: `Z = owned & ~param_mask`.
- `register_read`: bit 0 for rs1, bit 1 for rs2, bit 2 for rs3, for the registers in `operands`.
- `alias=None`.

The committed entries agree with these rules: `delay` (id 1, rs1, 3 parameter bits) has
`instr=0x0000104F`, `mask=0xF000707F`; `cdfg_demo` (id 2, rs1-rs3, 2 bits) `0x0000204F`,
`0x0000707F`; `varmul` (id 3, rs1 and rs2, no parameters) `0x0000304F`, `0xFE00707F`.

## 5. Add a directed full-core test (if the latency is not a constant)

Skip this step if the latency expression names no parameter and no operand.

Otherwise write `verif/tests/custom/cv_xif/cvxif_cdfg_<name>.S`, a self-checking assembler test
that runs on the full CVA6 core (cv32a65x, RV32). Model it on
`verif/tests/custom/cv_xif/cvxif_cdfg_class.S`. Its frame, for a CDFG that reads rs1 and rs2 and
has two parameters `<p1>` and `<p2>`:

```asm
#include "cvxif_macros.h"

# CASE n, a, b, p1, p2, expect: one instruction, its result checked
.macro CASE n, a, b, p1, p2, expect
    li   s11, \n
    li   a0, \a
    li   a1, \b
    <mnemonic>_cls a3, a0, a1, \p1, \p2
    li   t0, \expect
    bne  a3, t0, fail
.endm

  .globl main
main:
    CASE 1, 0x00000003, 0x00000005, 0, 0, 0x........
    ...

pass:
    li   a0, 0x0
    jal  exit

fail:
    mv   a0, s11       # a failing case exits with its number
    jal  exit
```

The macro takes one argument per operand register (loaded into a0, a1, a2) and one per
parameter, in the order of step 3's macro arguments; drop the ones your CDFG does not have.
Write the expected results out as constants (32-bit, two's complement), worked out from the
`reference` expression. A failing case ends the test with its case number as exit code; any
trap ends it too. How many cases depends on what the latency uses:

- **Latency set by parameters** (like `delay`): issue the CDFG at least once for every
  combination of the legal values of the parameters that the latency expression names.
  `test_latency_matches_measured_csv` reads the parameter field of every measured job from the
  CSV (column `lat`), splits it into the parameters, compares the measured latency with the
  expression, and requires each such combination to have been measured. That is all the
  check needs. The parameters the latency does not name are your choice:
  `autoisa_direct_ci_table` already runs every legal combination of all parameters against
  the reference, so cover them here only as far as you want this test to check results too.
- **Latency set by operand data** (like `varmul`): issue every instance of the CDFG through a
  macro whose name starts with `VEC`, one macro line per instruction, in program order, and use
  `<mnemonic>_cls` nowhere outside a `.macro`. Each line is `VEC<suffix> n, <operands in the
  order of operands>, <expected rd> [, more values]`; the check reads the case number, the
  operands and the expected rd, and ignores further values, so parameter values can go there
  (or be fixed inside the macro). The test pairs the i-th job of the CDFG in the events CSV
  with the i-th `VEC` line, takes the parameters from the trace, and checks latency and
  result. Cover the shortest and the longest latency. Then register the test in
  `DATA_DEPENDENT_TESTS` in `util/test_gen_cdfg_cfg.py`:
  ```python
      "<name>": (os.path.join(REPO, "verif", "tests", "custom", "cv_xif", "cvxif_cdfg_<name>.S"),
                 "<name>_events.csv"),
  ```
  `verif/tests/custom/cv_xif/cvxif_cdfg_varmul.S` is the example.

Then wire the test in:

1. `verif/tests/testlist_cvxif.yaml`: append at the end of the file (the order of the entries
   does not matter; `TESTS` below sets the order of the run):
   ```yaml
     - test: cvxif_cdfg_<name>
       <<: *common_test_config_lgcc
       iterations: 1
       asm_tests: <path_var>/custom/cv_xif/cvxif_cdfg_<name>.S
   ```
   `<path_var>` is written as it stands: `cva6.py` replaces it. Only `<name>` is yours.
2. `verif/regress/autoisa_direct_ci.sh`: append `cvxif_cdfg_<name>` at the end of `TESTS`
   (the existing tests keep their places in the stage-2 lines of the log; in the cycle files,
   which are sorted by name, your test's line lands among the others), and below the
   other `csv_events` lines add
   ```bash
   csv_events cvxif_cdfg_<name> <name>_events.csv <name>_latency.csv
   ```
   The latency file name must end in `latency.csv`: the configuration checks read
   `results/autoisa_direct_ci/*latency.csv`.
3. `verif/regress/autoisa_direct_ci_phase1_diff.sh`: add `cvxif_cdfg_<name>` to `P2ONLY32`
   (the tests that only the Phase-2 hardware can run).

## 6. Run the regression

```bash
touch tools/cdfg_add/stamp
bash verif/regress/run_autoisa_direct_ci_all.sh 2>&1 | tee tools/cdfg_add/after.log
```

The core is rebuilt (step 0 gives the time). It must print
`ALL AUTOISA DIRECT-CI VERIFICATION PASSED` (check with the `grep -c` of step 0, on
`after.log`). Then write the cycle counts again (the `find` loop
of step 0, into `tools/cdfg_add/after_cycles.txt`) and compare both with step 0. The unit
testbench's build lines differ from run to run, so leave them out of the log comparison:

```bash
F='^(g\+\+|Archive|echo|rm |make)'
diff <(grep -vE "$F" tools/cdfg_add/before.log) <(grep -vE "$F" tools/cdfg_add/after.log)
diff tools/cdfg_add/before_cycles.txt tools/cdfg_add/after_cycles.txt
```

The cycle diff must show the changed lines of `autoisa_direct_ci_table` and
`cvxif_cdfg_class_illegal`, one added line for your directed test if you wrote one, and
nothing else. Read the log diff stage by stage against this table of what each stage checks
for the new CDFG, and what may and may not change:

| Stage | What it checks for the new CDFG | Changes | Must not change |
|---|---|---|---|
| `[1/6]` unit testbench | every kill, backpressure, queue-full and commit-gate case, every ordered pair, and a mixed stream, with each job's result and latency from the reference; the bound contract checker | the `SUMMARY` check count; one more `matrix <NAME>` line; `matrix: N CDFGs`, `pairs: N*N ordered pairs`, the mixed-stream line; the testbench's build lines, which the `diff` above leaves out (it is rebuilt because generated files changed; step 0 may have rebuilt it too) | `sections 1-17: 664 checks passed, 0 FAILED` |
| `[2/6]` full core | `autoisa_direct_ci_table` runs every legal parameter combination with corner and random operands against the C reference; `cvxif_cdfg_class_illegal` rejects the ids that stay free; your directed test | a new `SUCCESS` line for your test (last, see step 5); the cycles of `autoisa_direct_ci_table` (it runs your CDFG too) and `cvxif_cdfg_class_illegal` (it rejects one id fewer); for each new CSV a `[cdfg_report] wrote ...` line, and after the latency one a summary line per parameter-field value | the cycles of every other test; every existing CSV (byte for byte) |
| `[3/6]` contract self-test | the dispatcher's run draws the new index; one more `+IDX` run for it alone | every line of the dispatch run (`cdfg_dispatch: ...` and its `idx` lines: its draws are now spread over one more index, which gets its own `idx` line); one more `+IDX` run, which prints two statistics lines (`cdfg_dispatch idx <n> <NAME>: ...` and `idx <n> <NAME> ...`) and `PASS (cdfg_dispatch idx <n> <NAME>, ...)`. `<n>` is the entry's position in the table counted from 0 (the first column of `--providers`), not its id | the `cdfg_prov_ref` line and the eight mutations; expected also the standalone `cdfg_prov_delay`, `_demo` and `_varmul` lines and the `+IDX` runs of the existing indexes |
| `[4/6]` configuration checks | the generated files are current; your golden values; the latency against your CSV | `(N CDFGs)` in the nine `is up to date` lines; the notes (counts in brackets) of several generator tests, among them the latency test for your kind of latency: `test_latency_matches_measured_csv` for one set by parameters (it calls its points `(cdfg, lat_sel) points` whatever the parameters are called: one per combination of the parameters the latency names), `test_data_dependent_latency_matches_measured_csv` for one set by operand data; the `[cdfg_cfg_check] PASS: ...` counts | `15 passed, 0 failed, 0 skipped` |
| `[5/6]` equivalence | `ack_bcast_<short>`, where `<short>` is the provider name without `cdfg_prov_` (`ack_bcast_varmul` for `cdfg_prov_varmul`): the dispatcher acks your idle provider, and its bound checker must catch it as `C3 [<provider>]` | one more mutation line | the three seed lines (expected: the equivalence testbench issues only the two Phase-1 operations) |
| `[6/6]` timing | your provider alone (its register-to-register paths) and the engine with it (also the paths through your provider's outputs into the engine), each at most 0.9 of the core multiplier | three more `ok` lines for your provider (one per synthesis variant); `PASS: all N (design, variant) pairs`; the `cdfg_engine` lines may move (they name the engine's worst path, which may lie elsewhere: your provider's paths inside it are in `pd/cdfg_timing/out/summary.md`); the `cvxif_issue_path` info lines (report only) | the other providers' lines |

`git status --short results/` must show your new CSVs as untracked (`??`) and no modified
(` M`) file: a modified CSV means an existing test's timing changed.

If the run fails, find the cause with Troubleshooting below and fix it. If you changed the
table or a provider, run `python3 util/gen_cdfg_cfg.py` again (step 3); in every case
`python3 util/gen_cdfg_cfg.py --check` must pass. Keep the failed log under another name
(`mv tools/cdfg_add/after.log tools/cdfg_add/after_try1.log`), then repeat step 6.

## 7. Update the descriptions, check reproducibility, and commit

1. Update the descriptions that name the current table. No check reads them, so keep these
   edits to comments and documents:
   - with a directed test (step 5): the header comments of `verif/regress/autoisa_direct_ci.sh`
     (the tests it runs and the CSVs they write) and of
     `verif/regress/run_autoisa_direct_ci_all.sh` (its item 3 lists the CSVs);
   - three counts in `CLAUDE.md`: the unit testbench's check count (`engine unit TB (<n>
     checks)`, written there with a thousands comma; the new one is the `SUMMARY` line of
     stage 1 in `after.log`, which prints it without one), the number of
     full-core tests (`<n> full-core tests`), and the job count of `autoisa_direct_ci_table`
     (`(<n> jobs today)`). That test prints no job count; count its jobs in its trace, as in
     step 0:
     ```bash
     grep -c '\[cdfg\] ACCEPT' verif/sim/out_autoisa_direct_ci/veri-testharness_sim/autoisa_direct_ci_table.cv32a65x.log.iss
     ```
     It must equal `tools/cdfg_add/before_jobs.txt` plus (4^n + 8) times the number of legal
     parameter combinations of your entry, n being the number of registers it reads (Limits).

   The dated tables in `pd/cdfg_timing/README.md` (Results, and the issue path per number of
   table entries) record past runs: leave them, or add a row for your entry.
   `pd/cdfg_timing/out/summary.md` always has the latest run.
2. Run the regression once more, on exactly what you will commit. Copy your new CSVs aside
   first: they are untracked, so `git status` cannot show a change in them.
   ```bash
   cp results/autoisa_direct_ci/<name>_*.csv tools/cdfg_add/
   touch tools/cdfg_add/stamp
   bash verif/regress/run_autoisa_direct_ci_all.sh 2>&1 | tee tools/cdfg_add/rerun.log
   ```
   It must pass again (the core is not rebuilt; step 0 gives the time). Write the cycle counts into
   `tools/cdfg_add/rerun_cycles.txt` (the `find` loop of step 0); they must be identical to
   `after_cycles.txt`. `cmp` each new CSV with its copy in `tools/cdfg_add/`: the CSVs are
   deterministic, so the run must rewrite them byte for byte. `git status --short results/`
   must look as it did after step 6.
3. `git status --short` should then list exactly:
   ```
    M CLAUDE.md
    M config/cdfg/cdfg_table.yaml
    M core/Flist.cva6
    M core/Flist.cva6_gate
    M core/cvxif_example/cdfg_prov_bank.sv
    M core/cvxif_example/include/cdfg_cfg_pkg.sv
    M util/test_gen_cdfg_cfg.py
    M verif/regress/autoisa_direct_ci.sh
    M verif/regress/autoisa_direct_ci_phase1_diff.sh
    M verif/regress/run_autoisa_direct_ci_all.sh
    M verif/tb/cvxif_cdfg/Flist.cdfg
    M verif/tb/cvxif_cdfg/cdfg_prov_binds.svh
    M verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv
    M verif/tests/custom/cv_xif/cvxif_cdfg_macros.h
    M verif/tests/custom/cv_xif/cvxif_cdfg_ref.h
    M verif/tests/testlist_cvxif.yaml
   ?? core/cvxif_example/<provider>.sv
   ?? results/autoisa_direct_ci/<name>_events.csv
   ?? results/autoisa_direct_ci/<name>_latency.csv
   ?? verif/tests/custom/cv_xif/cvxif_cdfg_<name>.S
   ```
   Without a directed test (constant latency) these are absent: the `.S`, the two CSVs,
   `verif/tests/testlist_cvxif.yaml` and the three scripts under `verif/regress/`. In
   `util/test_gen_cdfg_cfg.py` the only change is your `want`
   entry (and your `DATA_DEPENDENT_TESTS` entry, for a data-dependent latency). Anything else
   in the list, or a larger change in a listed file, is an edit this document does not ask
   for: find out why before you commit. Commit all of it together, the new CSVs included: they
   are the baseline later runs are compared with. One commit per CDFG, on your working branch,
   with a subject such as `CDFG table: add <name> (id <id>)` and a body naming the provider,
   the directed test and what the reference and latency are.
4. Optional, about 12-16 minutes, and never while the regression runs:
   `bash verif/regress/autoisa_direct_ci_phase1_diff.sh`. It runs every CV-X-IF test on the
   Phase-1 hardware and on yours, on three targets. It must pass, with your test listed as
   "ok (phase 2 only)" on the two 32-bit targets.

## Limits

- **7 ids.** The id is funct3 and id 0 is reserved, so at most 7 CDFGs.
- **Parameter bits.** 7 in total, or 2 when rs3 is an operand.
- **`status_width` must be 0.** The generator accepts up to 8 status bits, but the contract
  self-test's dispatch run stops on a CDFG with a status (it has no model for one).
- **`writeback` must be true.** `false` is accepted by the generator, but no test exercises it,
  and `autoisa_direct_ci_table` compares rd with the reference.
- **32-bit targets only, through the core.** On targets with an FPU (for example
  `cv64a6_imafdc_sv39_copro`) the NMADD opcode executes on the FPU, so CDFG instructions never
  reach the coprocessor there. The regression runs on cv32a65x.
- **Latency.** 1..65535 cycles, computed modulo 2^XLEN, for every legal parameter value. Long
  latencies run into the testbenches' bounds before that:
  - the unit testbench's mixed stream must finish 300 jobs of all CDFGs within 100,000 cycles;
  - the contract self-test's run for one index lasts 50,000 cycles and needs at least 200
    starts, 50 acks and 25 late acks. Its driver aborts a running job in about 4% of the
    cycles, so a job of L cycles completes with probability about 0.96^L: 0.27 at 32 cycles,
    0.02 at 100;
  - a full-core test stops at 2,000,000 cycles. `autoisa_direct_ci_table` issues, per legal
    parameter combination, 4^n + 8 jobs (n = registers read), at roughly 300 cycles a job
    (measured: 408 jobs in 120,651 cycles with `delay`, `cdfg_demo` and `varmul`).
- **Timing.** The provider's worst register path at most 0.9 of the core multiplier's, in all
  three synthesis variants ([`pd/cdfg_timing/README.md`](./pd/cdfg_timing/README.md)).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `gen_cdfg_cfg: error: cdfgs[<i>].<field>: ...` | the entry breaks a table rule; the message names it (a reserved or used id, too many parameter bits, a name that is not lower_snake_case, a latency below 1 or above 65535 for some value, an unknown name in an expression) | fix the entry, run the generator again |
| `gen_cdfg_cfg: error: <name>.provider: '<provider>' has no file ...` or `does not declare module` | the provider file is missing, misnamed, or declares another module | `core/cvxif_example/<provider>.sv` with `module <provider>` |
| `--check`: `... is stale` | a generated file or block was edited, or the generator was not run after a table change | `python3 util/gen_cdfg_cfg.py` |
| Stage 4: `FAIL  test_table_values: ('<name>', '<key>', <got>, <want>)` or `AssertionError: [...]` listing names | a golden value is wrong, or the entry is missing from `want` | recompute with the rules of step 4 |
| Stage 4: `test_latency_matches_measured_csv: <name>: no measurement for (<params>) = [...]` | the directed test does not cover these parameter combinations, its CSV step is missing, or the regression has not written the CSV yet (running `python3 util/test_gen_cdfg_cfg.py` before step 6 fails this way) | add the cases or the `csv_events` line; run the regression |
| Stage 4: `test_latency_matches_measured_csv` fails with a row and a number | the latency expression does not describe the RTL | fix the provider or the expression |
| Stage 4: `FAIL  test_<x>: <Error>: <message> (at <file>:<line>)` | a generator test stopped on an error rather than a failed check (the other tests still run); the message says what, the line where | read that line of `util/test_gen_cdfg_cfg.py`; a `CfgError` there comes from a table the test builds from yours |
| Stage 4: `no directed test with VEC lines for ['<name>']` | a data-dependent CDFG without a `DATA_DEPENDENT_TESTS` entry | step 5 |
| Stage 4: `<n> accepts, <n> done, <n> VEC lines` or `... outside a VEC* macro` | the test issues the CDFG somewhere other than one `VEC` line per instruction | one `VEC` macro line per instruction |
| Stage 1 fails on the new index (result or latency), or `CONTRACT VIOLATION C<n> [<provider>]` in any stage | the provider breaks the contract rule n, or its result or latency differ from the table | the contract's §3-§4; compare the RTL with `reference` and `latency` |
| Stage 2: `autoisa_direct_ci_table  FAILED` | in its log (`verif/sim/out_autoisa_direct_ci/veri-testharness_sim/autoisa_direct_ci_table.cv32a65x.log.iss`) `tohost = 100 + k`: k jobs (at most 99 counted) gave a result other than the reference | fix the provider or the `reference` |
| Stage 2: your test `FAILED` | `tohost` is the number of the failing case | check that case's expected value and the provider |
| Stage 2: `cvxif_cdfg_class_illegal  FAILED` | `tohost = k` in its log: for k up to the number of free ids, the k-th free id was accepted; for k = 8, the number of traps is wrong. The core and `cvxif_cdfg_macros.h` disagree about which ids are free | `python3 util/gen_cdfg_cfg.py --check`, then rerun the regression (it rebuilds the core) |
| Stage 2: your test `(no log from this run)` | it did not build: no testlist entry, a name that differs between testlist and `TESTS`, or an assembler error (for example the wrong number of `<mnemonic>_cls` arguments) | run its `cva6.py` command by hand (`AUTOISA_DIRECT_CI_DESIGN.md` §9) to see the error |
| Stage 2: `FAILED: CSV report of cvxif_cdfg_<name>` | the trace of that test could not be converted (the converter checks it first and writes nothing) | read the `[cdfg_report]` lines above it |
| Stage 3: `COVERAGE FAIL: idx <n> ...` | too few completed jobs in the 50,000-cycle run of the new index: the latency is too long | shorten the latency (Limits) |
| Stage 5: `mutation ack_bcast_<short> expected CONTRACT VIOLATION C3 [<provider>], got ...  FAILED` | no checker on the provider (the generator was not run), or the provider ignores `ack_i` while idle in a way the checker cannot see | `python3 util/gen_cdfg_cfg.py --check`; the provider must follow C3/C4 |
| Stage 6: a `FAIL` line for the provider or `cdfg_engine` above 0.90 | the provider's logic is too deep for one cycle | split it over more cycles and raise `latency`; see "When the check fails" in `pd/cdfg_timing/README.md` |
| Stage 6: `cannot be judged: ABC reported no delay for group <g>; see out/<variant>/<design>/grp_NNN.log` | a synthesis run of that register group failed: a tool problem, not a timing result | read that log under `pd/cdfg_timing/`; "When the check fails" in `pd/cdfg_timing/README.md` |
| Verilator: `Unknown verilator comment` | a comment line starts with the word `verilator` | reword it |
| Stage 3 or 5: `FAILED: cannot list the providers` | `util/gen_cdfg_cfg.py --providers` failed: the venv is not active, or the table is invalid | `source .venv/bin/activate`; `python3 util/gen_cdfg_cfg.py --check` shows the error |

More rows, for the environment, are in the troubleshooting table of
[`AUTOISA_DIRECT_CI_SETUP.md`](./AUTOISA_DIRECT_CI_SETUP.md) §5.
