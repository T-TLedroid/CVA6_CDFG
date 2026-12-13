# Yosys synthesis and timing analysis, by hand

This guide is a hands-on walk through what `cdfg_timing.py` automates. You synthesize
`cdfg_prov_demo` onto the Nangate45 cell library, find its slowest path, time one register,
then test your own logic. For what the flow is for and how to read its tables, see `README.md`
in this folder.

**Before you start:**
- The tools must be installed as in `AUTOISA_DIRECT_CI_SETUP.md` §4.7.
- The practice files are in `pd/cdfg_timing/lab/`. The logs and diagrams you produce there are
  git-ignored.
- Work from the repo root, because all paths below are relative to it.
- The repo's virtual environment is not needed for steps 0–7. The `yosys` alias runs the
  suite's own binary, and the lab scripts use no Python. Step 8 reads files that
  `cdfg_timing.py` writes, so run that script once first, with the venv active
  (`source .venv/bin/activate`): it reads the CDFG table with PyYAML.
- The expected numbers were recorded on 2026-12-09 with Yosys 0.71+220. They change if the RTL
  or the tools change.

## The idea

- **Synthesis** turns RTL into gates taken from a cell library (the `.lib` file).
- The library gives every gate a delay, which depends on what the gate drives.
- **Timing analysis** adds up the delays along every path from one flip-flop to the next.
- The slowest path sets the shortest possible clock period.

## 0. Setup (once per terminal)

```bash
cd /path/to/cva6_UROP                                   # the repository root
alias yosys="${YOSYS:-$PWD/tools/oss-cad-suite/bin/yosys}"
```

Use an alias, not `PATH`: the suite's own Verilator would otherwise shadow the 5.008 one that
`cva6.py` needs.

## 1. Read the design

Type `yosys` to get the `yosys>` prompt. You can type or paste several commands at once,
except lines that start with `!` (steps 4 and 5): enter each of those on its own. Yosys treats
`!` as "run a shell command" only at the start of an input, so in a multi-line paste a later
`!` line fails with `No such command`. The lines before it still run, and the ones after it are
skipped.

Enter:

```
plugin -i slang
read_slang -G PARAM_W=7 core/cvxif_example/cdfg_prov_demo.sv
hierarchy -top cdfg_prov_demo
stat
```

- `plugin -i slang` loads the SystemVerilog reader.
- `-G PARAM_W=7` sets the parameter the same way the provider bank does.
- `stat` lists high-level cells such as `1 $mul` and `2 $add`. There are no gates and no
  delays yet.

Optionally, `show -format svg -prefix pd/cdfg_timing/lab/demo_rtl` draws this as a diagram;
open the SVG in a browser.

## 2. Synthesize to simple gates

```
synth -top cdfg_prov_demo -flatten -noabc -booth -extra-map +/choices/kogge-stone.v
```

- `-flatten` merges the hierarchy into one module.
- `-booth` builds the multiplier with Booth encoding.
- `-extra-map ...kogge-stone.v` makes every adder a fast Kogge-Stone adder.
- `-noabc` postpones the gate optimisation to step 4, where you control the recipe.

The design is now about 3,900 generic gates: `$_AND_`, `$_XOR_`, `$_OR_`, and `$_DFFE_PN0P_`.
The last one is a flip-flop that clocks on the rising edge, has an active-low reset to 0, and
has an enable. These gates still have no delays, because they are not library cells yet.

## 3. Map the flip-flops onto the library

```
dfflibmap -liberty tools/nangate45/NangateOpenCellLibrary_typical.lib
read_liberty -lib tools/nangate45/NangateOpenCellLibrary_typical.lib
stat
design -save before_abc
```

- `stat` now shows 204 `DFFR_X1` and 1 `DFFS_X1`: real flip-flop cells.
- `read_liberty -lib` tells Yosys which pins of each cell are inputs and which are outputs.
  Step 5 needs this.
- `design -save` takes a snapshot you can return to.

## 4. Time the whole design

```
tee -q -o pd/cdfg_timing/lab/whole.log abc -liberty tools/nangate45/NangateOpenCellLibrary_typical.lib -constr pd/cdfg_timing/lab/constr.txt -script pd/cdfg_timing/lab/map.abc
!grep -E "Delay =|Start-point" pd/cdfg_timing/lab/whole.log
stat -liberty tools/nangate45/NangateOpenCellLibrary_typical.lib
```

You should see `Delay = 1312.63 ps`, `Start-point = pi23 (\b_q [2])`, and a chip area of
4903 µm².

- **ABC** is the optimiser inside Yosys that maps logic onto library cells.
  - It cuts the design at every flip-flop. A flip-flop's output is where a path starts, and its
    input is where a path ends.
  - The `Delay` it reports is therefore the slowest flip-flop-to-flip-flop path: here 1.31 ns,
    starting at `b_q`.
  - The end-point has an auto-generated name. It is the enable multiplexer in front of `mul_q`.
- **`constr.txt`** sets the test conditions: every input is driven by a `BUF_X1` buffer, and
  every path end has a 3 fF load.
- **`map.abc`** is the ABC recipe, the same one `cdfg_timing.py` uses. Its last command,
  `stime -p`, prints the timing report.
- **The path itself:** open `whole.log`. Each `ABC: Path N` line is one gate on the slowest
  path, and `Df =` is the arrival time so far, in picoseconds. You will see the multiplier's XOR
  tree followed by the adder's carry gates (`AOI21`/`OAI21`).
- **Helpers:** `tee -q -o file` saves a command's output to a file instead of printing it. `!`
  runs a shell command from inside Yosys; enter a `!` line on its own (see step 1).
- **Run `abc` only once per mapping.** After `abc` the design is mapped, and a second `abc` finds
  nothing left to map: its log has no `Delay` line. To redo this step, run
  `design -load before_abc` first.

## 5. Time one register

```
design -load before_abc
select -set ep w:mul_q %ci1
select -list @ep
select @ep %ci*:-DFFR_X1,DFFS_X1[Q,QN]
select -count
tee -q -o pd/cdfg_timing/lab/mul_q.log abc -liberty tools/nangate45/NangateOpenCellLibrary_typical.lib -constr pd/cdfg_timing/lab/constr.txt -script pd/cdfg_timing/lab/map.abc
select -clear
!grep -E "Delay =|Start-point" pd/cdfg_timing/lab/mul_q.log
```

You should see 3955 objects selected, then `Delay = 1314.57 ps` starting at `b_q`.

- `design -load before_abc` undoes the mapping from step 4.
- `w:mul_q %ci1` selects the wire `mul_q` and steps one cell backwards, which reaches the 32
  flip-flops driving it. `select -list` shows them.
- `%ci*:-DFFR_X1,DFFS_X1[Q,QN]` keeps stepping backwards through logic, but never through a
  flip-flop's output. That leaves exactly the logic that feeds `mul_q` within one cycle.
- `abc` maps and times only the selected cells.

Try `w:adda_q` instead: you should get 719 ps, a single 32-bit add. Leave with `exit`.

## 6. The same steps as a script

```bash
yosys -q -l pd/cdfg_timing/lab/demo_timing.log pd/cdfg_timing/lab/demo_timing.ys
grep -E "Delay =|Start-point" pd/cdfg_timing/lab/whole.log pd/cdfg_timing/lab/mul_q.log
```

`demo_timing.ys` contains steps 1–5. `-q` keeps the console quiet and `-l` writes the full log.
Scripts are how you make a measurement repeatable.

## 7. Exercise: multiply and add in one stage

`lab/mac_test.sv` computes `a*b + c` in a single cycle; `lab/mul_test.sv` computes only `a*b`.

```bash
yosys -q pd/cdfg_timing/lab/mul_timing.ys
yosys -q pd/cdfg_timing/lab/mac_timing.ys
grep -o "Delay = *[0-9.]* ps" pd/cdfg_timing/lab/mul.log pd/cdfg_timing/lab/mac.log
```

Expect 1223.72 ps for the multiply and 1518.91 ps with the add.

The lesson: **delays do not add up.** On its own the add takes 0.72 ns, but chained after the
multiply it costs only 0.3 ns, because its low bits start while the multiplier's top bits are
still settling. Measure; do not add.

This is also how you judge a new CDFG node. Compare the result with the core multiplier's
1.70 ns (`README.md`): 1.52 ns fits, though with a demo-style enable it would be about 1.6 ns,
which is close to the limit. Then edit `mac_test.sv` to try your own ideas, such as two
multiplies or 64-bit operands.

## 8. Read the flow's own scripts

Every run of `cdfg_timing.py` writes the exact scripts it used into
`pd/cdfg_timing/out/<variant>/<design>/`:

- **`prep.ys`** does steps 1–3, then names the flip-flops `ff_0`, `ff_1`, and so on.
- **`analysis.ys`** does step 4, then step 5 for every register, selecting flip-flops by those
  names.

To rerun one by hand, run it inside its folder, because it uses relative paths:

```bash
cd pd/cdfg_timing/out/booth_ks/core_multiplier
yosys -q -l prep.log prep.ys && yosys -q -l analysis.log analysis.ys
grep -o "Delay = *[0-9.]* ps" grp_*.log
```

One of the results should be 1702.01 ps: the core multiplier's 1.70 ns.

## Cheat sheet

| Command | What it does |
|---|---|
| `help <command>` | Full documentation for any command |
| `stat`, `stat -liberty <lib>` | Cell counts; with the library, area in µm² |
| `select -list` / `select -count` | Show the current selection, or count it |
| `design -save <name>` / `design -load <name>` | Take a snapshot / go back to it |
| `tee -q -o <file> <command>` | Save a command's output to a file |
| `!<shell command>` | Run a shell command without leaving Yosys |

**If something goes wrong:**
- **`Can't open input file`:** you started Yosys outside the repo root.
- **`No such command: !grep`:** you pasted the `!grep` line together with other lines. Enter it
  on its own. The lines pasted before it already ran, so do not repeat an `abc` from that paste
  without `design -load before_abc` first.
- **The selection holds only flip-flops, or `abc` prints no `Delay`:** you skipped
  `read_liberty -lib`.
- **`abc` runs for minutes:** you used ABC's default recipe on a large multiplier; pass
  `-script pd/cdfg_timing/lab/map.abc`.
