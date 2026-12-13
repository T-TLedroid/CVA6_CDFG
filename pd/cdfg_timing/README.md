# CDFG provider timing with open-source synthesis

This flow answers one question: does a CDFG provider fit in one clock cycle of the core?
Simulation cannot answer it. Verilator gives logic zero delay, and the `latency` field in
`config/cdfg/cdfg_table.yaml` counts cycles, not time. The ASIC flow in `pd/synth/` needs
Synopsys Design Compiler and a proprietary cell library. This flow needs neither: it uses Yosys
and the open Nangate45 library and compares each provider with the core's own multiplier.

To learn to run the same synthesis and timing steps by hand, follow `yosys_synth_guide.md`
in this folder. Its practice files are in `lab/`.

## Run

```bash
source .venv/bin/activate                 # PyYAML, to read the CDFG table
python3 pd/cdfg_timing/cdfg_timing.py     # every design and variant, about 10 s

# a subset
python3 pd/cdfg_timing/cdfg_timing.py --designs cdfg_prov_demo core_multiplier --variants booth_ks

# as a check: exit status 1 unless everything fits (see "The regression check")
python3 pd/cdfg_timing/cdfg_timing.py --max-ratio 0.9
```

The regression command `verif/regress/run_autoisa_direct_ci_all.sh` runs this check as its
stage `[6/6]`, through `verif/regress/autoisa_direct_ci_timing.sh`.

The design list comes from `config/cdfg/cdfg_table.yaml`, so a new provider is picked up with
no change here. It holds:

- every provider on its own;
- the engine with all providers (`cdfg_engine`);
- the reference (`core_multiplier`);
- report only, never checked: the coprocessor's issue path back to the core (`cvxif_issue_path`,
  see "The issue path back to the core" under Results).

The script prints `summary.md` and writes these files into `pd/cdfg_timing/out/`
(git-ignored):

| File | Content |
|---|---|
| `summary.md` | The tables shown under Results |
| `summary.csv` | One row per design and variant |
| `groups.csv` | One row per register group, every variant |
| `<variant>/<design>/` | Yosys scripts and logs; `grp_NNN.log` is the ABC report for the Nth group of `analysis.ys` |
| `check.log` | Full output of the regression stage (written only by `autoisa_direct_ci_timing.sh`) |

Tools are expected at `tools/oss-cad-suite/` and `tools/nangate45/`. To use other copies, set
`YOSYS` and `LIBERTY` (in the environment or in `tools/env.local`), or pass `--yosys` and
`--liberty`. `bash verif/regress/autoisa_setup.sh synth` installs them; the steps are in
`AUTOISA_DIRECT_CI_SETUP.md` §4.7.

## Reading the result

**A provider fits if its worst register-to-register path is shorter than the core
multiplier's, that is if `vs mult` is below 1.**

The core multiplier is the yardstick for these reasons:

- `core/multiplier.sv` computes a 33×33-bit product in one cycle. Its operands come from the
  issue-stage registers (`fu_data_q`) and the product goes into `mult_result_q`.
- The repo's ASIC flow (`pd/synth/cva6_synth.tcl`) does not retime registers.
- So the core's clock period cannot be shorter than the multiplier's path, and logic shorter
  than that path cannot be what limits the clock.
- The core's real critical path may be longer still: this flow does not synthesize the whole
  core. That makes the rule conservative.

Keep a margin. The three variants below move the ratio by up to 0.2, so treat a provider above
about 0.9 as not clearly fitting.

The summary table has these columns:

- **worst register path:** the slowest path from a flip-flop to a flip-flop, in ns. For the
  reference it also counts paths from its operand inputs, which come from registers in the
  core.
- **worst from input:** the slowest path from an input port. In the core, the logic on the
  other side drives that port in the same cycle, so this is only part of a longer path.
  - For a provider, its inputs come from the engine. The `cdfg_engine` design measures them
    whole. The same holds for logic from a provider's registers to its outputs (`result_o`,
    `done_o`): it ends in engine registers, so `cdfg_engine` measures and checks it.
  - For the engine, its inputs come from the core's CV-X-IF signals, so its numbers stay
    partial.
- **vs mult:** the worst register path divided by the core multiplier's, in the same variant.

To each delay add the flip-flop's clock-to-output time and its setup time. For Nangate45
`DFFR_X1` that is about 0.10 to 0.15 ns. The overhead is the same for every design, so the
comparison is unaffected.

The latency counter in a provider does not buy time. Static timing gives every register stage
exactly one cycle, whatever `lat_sel` says; only another register splits a path. For example,
`cdfg_prov_demo` waits `1 << lat_sel` cycles per stage, but its multiply must still finish
within one cycle.

## The regression check

Stage `[6/6]` of `verif/regress/run_autoisa_direct_ci_all.sh` runs
`cdfg_timing.py --max-ratio 0.9` through `verif/regress/autoisa_direct_ci_timing.sh`. It takes
about 10 s and needs the tools in `AUTOISA_DIRECT_CI_SETUP.md` §4.7. The stage fails if the
tools are missing; it never skips.

What it requires:

- **Every provider and `cdfg_engine` fit, in all three variants.** The worst register path
  must be at most 0.9 times the core multiplier's in the same variant. `booth_ks` gives the
  highest ratios, so in practice it decides.
- **The ratio is compared unrounded.** 0.904 fails, even though the table shows 0.90.
- **A result that cannot be judged fails.** This covers three cases:
  - the whole-design ABC run reported no delay;
  - a register group's ABC run reported no delay although Yosys gave it logic to map
    (`Extracted <n> gates` with n above 0 in its `grp_NNN.log`), or the log is missing. Read
    as 0 ps, that group would hide its path. A group with no logic (a register fed by a wire,
    or outputs driven straight by registers) is never given to ABC and counts as 0 ps;
  - the multiplier or the design has no measured register path.

  Until Phase 2 step 14c the second case was a ratio: the slowest group had to reach 0.85 of
  the whole-design delay. It rejected a provider within budget whose deepest logic went only to
  an output port (0.83 in `booth_ks`), and it missed a failed run of any group but the slowest.

Why 0.9: the variants alone move the ratio by up to 0.2, the ABC recipe differs from the
default by about 4%, and this is one library with no wires. A provider at 0.95 would pass in
some reasonable flows and fail in others, so 0.9 is the most that counts as clearly fitting.
The latest ratios are in `out/summary.md`. With the three CDFGs of Phase 2 the worst was 0.78
(`cdfg_prov_demo`, its multiply, `booth_ks`), and the engine 0.76.

The check covers only what this flow measures. It does not cover the retiming question or the
partial paths from input ports; see Limits. The issue path back to the core is measured but
not checked: the stage prints it as one `[cdfg_timing] info` line per variant.

The stage prints one `[cdfg_timing]` line per design and variant, then
`=== CDFG timing check: PASS ===`. The full output is in `out/check.log`, and the tables are
rewritten in `out/summary.md`.

### When the check fails

1. **Read the `FAIL` line.** It names the design, the variant, the ratio, and the path from
   start register to end register. `out/summary.md` has the per-register table.
2. **`cannot be judged`:** this is a tool problem, not a timing result. The line names the
   log to read first (`ABC reported no delay for group <g>; see out/<variant>/<design>/grp_NNN.log`).
   The others are in the same folder: `prep.log`, `analysis.log`, `abc_whole.log` and
   `grp_NNN.log` (the Nth register group of `analysis.ys`). Fix the cause and rerun.
3. **Over the limit:** the logic between two registers is too long.
   - Split it with a register, as `cdfg_prov_demo` does after its multiply. The provider then
     takes more cycles, so update its `latency` expression in `config/cdfg/cdfg_table.yaml`
     to match.
   - Or simplify the logic on that path.
   - Then rerun `python3 pd/cdfg_timing/cdfg_timing.py --max-ratio 0.9`. Measure the change;
     do not estimate it (see "Delays do not add up" under Results).
4. **Do not raise the limit to get a pass.** Changing 0.9 is a decision about the margin.
   If it is made, change `MAX_RATIO` in `verif/regress/autoisa_direct_ci_timing.sh` and record
   the reason in this section.

## Results (2026-12-10, three CDFGs, Yosys 0.71+220, Nangate45 typical)

Headline variant `booth_ks`:

| design | flops | area µm² | worst register path (ns) | from → to | vs mult | worst from input (ns) | from → to |
|---|---:|---:|---:|---|---:|---:|---|
| cdfg_prov_delay | 39 | 335 | 0.31 | `cnt_q` → `cnt_q` | 0.18 | 0.16 | `ack_i` → `a_q` |
| cdfg_prov_demo | 205 | 4889 | 1.32 | `b_q` → `mul_q` | 0.78 | 0.19 | `ack_i` → `a_q` |
| cdfg_prov_varmul | 97 | 1170 | 0.77 | `b_q` → `acc_q` | 0.45 | 0.08 | `start_i` → `busy_q` |
| cdfg_engine | 630 | 8939 | 1.30 | `cdfg_demo.b_q` → `cdfg_demo.mul_q` | 0.76 | 0.48 | `commit_id_i` → `varmul.a_q` |
| core_multiplier | 108 | 7976 | 1.70 | `mult_valid_i` → `mult_result_q` | 1.00 | – | |

Path names are shortened for display; the CSV files keep the full flattened names. Inside the
engine, a register of a provider reads `<CDFG name>.<register>` (the provider bank names each
instance `i_<CDFG name>`, so `cdfg_demo.b_q` is in `cdfg_prov_demo`), and a register of the
engine itself `engine.<register>`. One prefix rule in `cdfg_timing.py` does this for any table;
until Phase 2 step 13c each provider had its own entry, and `cdfg_demo.` read `demo.`.

The same comparison in all three variants:

| variant | core multiplier (ns) | cdfg_prov_demo | vs mult | cdfg_prov_varmul | vs mult | cdfg_engine | vs mult |
|---|---:|---:|---:|---:|---:|---:|---:|
| `booth_ks` | 1.70 | 1.32 | 0.78 | 0.77 | 0.45 | 1.30 | 0.76 |
| `booth` | 2.58 | 1.65 | 0.64 | 1.12 | 0.43 | 1.62 | 0.63 |
| `array` | 2.63 | 1.56 | 0.59 | 1.12 | 0.43 | 1.59 | 0.60 |

With two CDFGs (2026-12-09) the engine measured 1.33 / 1.60 / 1.58 ns (531 flops, 7674 µm² in
`booth_ks`); the providers and the multiplier are unchanged.

What the numbers say:

- **`cus_cdfg_demo` fits, provided the synthesis flow does not retime.** Its slowest path is
  the 32×32 multiply (`b_q` → `mul_q`), at 0.59 to 0.78 of the core multiplier's.
  - Its two 32-bit adds take 0.7 to 0.8 ns and its counter and state machine 0.36 ns.
  - The three-stage split is what keeps the multiply alone in its stage.
  - The repo's own flow (`pd/synth/`) does not retime. Under a flow that does, the multiply would
    likely be the longest single-cycle path; see Limits. Which flow the target chip uses has to
    be settled with whoever owns its synthesis.
- **`cus_delay` is trivial.** Its slowest path is the 6-bit counter, 0.31 ns.
- **`cus_varmul` fits easily.** Its slowest path is one partial product into the accumulator
  (`b_q` → `acc_q`: the select by `b_q[0]` and a 32-bit add), 0.43 to 0.45 of the core
  multiplier's. The early end costs a 31-bit zero test of `b_q`, which drives `done_o`.
- **The engine adds no longer path.** With all three providers inside it, the worst path is
  still the demo's multiply.
  - Engine control, the dispatcher and `cdfg_decode()` into the queue all stay under 0.55 ns.
  - The longest path from an input (0.48 to 0.51 ns, `commit_id_i` → provider abort) is the
    kill path.
    The current core ties `commit_kill` to 0 (`core/cvxif_issue_register_commit_if_driver.sv`),
    so a full-core build would remove that logic until kill is enabled.
- **The adder architecture moves the ratio.** Kogge-Stone shortens the core multiplier's 64-bit
  final adder more than the demo's 32-bit one, so `booth_ks` gives the highest and least
  favourable ratio. That is why it is the headline variant.

**Budget for a new CDFG stage:** about the core multiplier's 1.70 ns in `booth_ks` terms.
- One 32×32 multiply uses 1.32 ns of it, which leaves about 0.4 ns.
- Delays do not add up. A test stage computing `a*b + c` took 1.52 ns, against 1.22 ns for
  `a*b` alone, so the chained add cost 0.3 ns, not its standalone 0.7 ns. Those test registers
  have no enable. With an enable mux like the demo's, the stage would come to roughly 1.6 ns,
  about 0.94 of the core multiplier's: under the bound, but inside the margin.
- So one multiply per stage is safe and a multiply followed by an add is borderline. Put a
  register after each multiply, as the demo does, or measure the chained stage.

### The issue path back to the core (report only, measured 2026-12-10)

Since Phase-2 step 7, `cdfg_decode()` decides in the issue cycle whether the coprocessor accepts
an instruction: the core presents `issue_req.instr` and `register.rs_valid` and needs
`issue_ready` and the issue response (accept, writeback, `register_read`) back in the same
cycle. The design `cvxif_issue_path` (`wrappers/cvxif_copro_synth_top.sv`) is the real
`cvxif_example_coprocessor` with the cv32a65x CV-X-IF types, built as `core/cva6.sv` builds
them; only `issue_ready` and `issue_resp` leave the wrapper, so synthesis removes the result
datapaths.

| table entries | worst path into an output (ns) | from -> to | vs mult (`booth_ks`) |
|---:|---:|---|---:|
| 2 (`delay`, `cdfg_demo`) | 0.37 in all three variants | `issue_req.instr[28]` -> `issue_ready` | 0.22 |
| 3 (+ `varmul`, 2026-12-10) | 0.43 in all three variants | `issue_req.instr[13]` -> `issue_ready` | 0.25 |
| 3, after the rs3 fix (step R, 2026-12-10) | 0.40 in all three variants | `issue_req.instr[14]` -> `issue_ready` | 0.23 |

- `cdfg_decode()` compares the instruction with every entry's mask and then selects the CDFG
  or the ALU answer for `issue_ready`; that is the logic that grows with every table entry.
- With two entries the worst start was `instr[28]` (bit 236 of `cvxif_req_i`), a parameter
  bit compared with each CDFG's must-be-zero bits. With three it is `instr[13]` (bit 221),
  funct3[1] in the id field, which now separates ids 1, 2 and 3. The third entry added
  0.06 ns.
- Step R made the coprocessor wait for rs3 on this configuration: `issue_ready` now also
  depends on `register.rs_valid[2]` in the CDFG and the ALU path (the wrapper has 6 register
  ports, as on cv32a65x, where the guards used to be false). The worst path still starts in
  the instruction, now at `instr[14]` (bit 222), and is 0.03 ns shorter.
- It is only the coprocessor's share: the path starts in core registers and ends in core
  registers, and the core logic on both sides is not measured. So there is no budget and no
  check, only the trend. For scale, 0.40 ns is about a quarter of the core multiplier's path.

These numbers go stale as the RTL changes. Rerun the script to refresh them; every run of the
regression command also rewrites `out/summary.md`. The tables above are not updated
automatically.

## Method

1. Yosys reads the SystemVerilog with its slang plugin, which handles the CVA6 packages and
   struct parameters directly.
2. It runs `synth -flatten -noabc` with the variant's options, then `dfflibmap`, which maps
   flip-flops onto Nangate45 cells.
3. The script groups flip-flops by register. The name is the wire their Q output drives,
   preferring names that end in `_q`.
4. For each group, `select @ep %ci*:-<flip-flop types>[Q,QN]` takes the logic feeding those
   flip-flops and stops at every other flip-flop. The output ports are treated the same way.
5. ABC maps only that logic onto Nangate45 and `stime -p` reports the latest arrival and where
   the path starts. That arrival is the group's delay. The recipe is `ABC_SCRIPT` in
   `cdfg_timing.py`, the same for every design.
6. The whole design is also mapped once, for its area and as a cross-check. It agrees with the
   worst group to within about 6%.

Fixed conditions for every design:

- Inputs are driven by a `BUF_X1` buffer, and every endpoint has a 3 fF load.
- The corner is typical.
- There is no wire-load model and no placement.

The three variants:

| Variant | Multipliers | Adders | Note |
|---|---|---|---|
| `booth_ks` | Booth-encoded, adder tree | Kogge-Stone | closest to what commercial synthesis builds under a tight clock; headline |
| `booth` | Booth-encoded, adder tree | Brent-Kung (Yosys default) | |
| `array` | array (Yosys default) | Brent-Kung | |

The ABC recipe leaves out the SAT sweeping (`&fraig`, `scorr`) of Yosys's default script, and
`synth` runs with `-noabc` for the same reason. With Kogge-Stone adders, SAT sweeping on the
core multiplier did not finish in 10 minutes. Without it the delays are within about 4% of the
default script's, measured on `booth` (2.66 vs 2.56 ns).

Two wrappers in `wrappers/` reproduce what drives the designs in the core:

- **`core_mult_synth_top.sv`** adds the cv32a65x EX-stage operand select (two issue ports,
  `core/ex_stage.sv`) and the multiply-valid logic of `core/mult.sv`. The reference path
  therefore matches the core's.
- **`cdfg_engine_synth_top.sv`** feeds the engine from `cdfg_cfg_pkg::cdfg_decode()` of the
  instruction word, as `cvxif_example_coprocessor.sv` does. Its type parameters are those of the
  engine testbenches.

## Limits

- **Absolute nanoseconds are not the chip's.** They are Nangate45 typical with no wires, while
  the ASIC flow of `pd/synth/` uses a proprietary library. Only ratios carry over.
- **This is not sign-off timing.** ABC's timing is gate delay from the library's tables, with
  no interconnect, clock skew or hold checks.
- **The verdict assumes no retiming.** `core/multiplier.sv` says the unit "relies on retiming
  features of the synthesizer".
  - If the flow retimes, `mult_result_q` moves into the multiply, and the multiply and the
    output stage share two cycles. The output stage is the 0.26 ns result select measured here,
    plus the core's writeback logic, which is not measured.
  - The per-cycle budget then drops toward roughly (1.70 + 0.26) / 2 ≈ 1.0 ns, plus a share of
    that writeback logic.
  - The demo's 1.32 ns multiply would then likely exceed the budget. Its registers have enables,
    which also makes them harder for a tool to retime.
  - `pd/synth/cva6_synth.tcl` does not retime. The upstream CI synthesis uses an external flow
    that is not in this repo.
- **The decode path back to the core is measured only in part.** Since step 7 of the Phase-2
  plan `cdfg_decode()` drives `issue_ready` and the issue response back to the core in the same
  cycle. `cvxif_issue_path` measures the coprocessor's share of that path (Results, "The issue
  path back to the core"); the core logic before and after it is not measured, so it is
  reported, not checked.
- **The core's critical path is not measured.** The multiplier only gives a lower bound on the
  clock period.
- **Multiply-then-add is pessimistic here.** Yosys maps a multiply and a following add
  separately (`booth` runs before `alumacc`), so a fused multiply-add costs more here than it
  would in a commercial tool.
