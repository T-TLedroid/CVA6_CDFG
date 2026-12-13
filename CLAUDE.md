# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

CVA6 is a 6-stage, single-issue, in-order RISC-V CPU core implementing:
- 64-bit RISC-V ISA (I, M, A, C extensions per Volume I: User-Level ISA v2.3)
- 32-bit variants (CV32A6) and 64-bit variants (CV64A6)
- Three privilege levels (M, S, U) for Unix-like OS support
- External debug spec 0.13 compliance
- Separate TLBs, hardware page table walker, and branch prediction

The project is part of the CORE-V ecosystem by OpenHW Foundation.

## Essential Setup

**Before any development, set up the environment:**

```bash
# Check, or install without root, every tool the flows need (any Linux machine):
bash verif/regress/autoisa_setup.sh --check      # then without --check to install what is missing

# Activate the repo's virtual environment. Its hook sources verif/regress/autoisa_env.sh,
# which exports RISCV, CV_SW_PREFIX, VERILATOR_INSTALL_DIR, SPIKE_INSTALL_DIR, YOSYS,
# LIBERTY, NUM_JOBS and the library paths (`source verif/regress/autoisa_env.sh` does the
# same without the hook). The AutoISA regression scripts load it themselves when it is not loaded.
source .venv/bin/activate

# Source setup script (sets paths for tools); the regression scripts do this themselves
source verif/sim/setup-env.sh
```

The venv, Verilator 5.008, Spike, the synthesis tools and (when the system has none) Boost
are installed under git-ignored paths (`.venv/`, `tools/`) by `verif/regress/autoisa_setup.sh`.
Each tool's location can be overridden by its variable or in the git-ignored
`tools/env.local`. On this machine, `tools/env.local` points `RISCV` at a GCC 13.1.0
`riscv-none-elf` toolchain outside the repository, built by `util/toolchain-builder`. `cva6.py` rejects any Verilator
other than 5.008 (the system one is 5.020) and needs Spike even for Verilator-only runs. Steps,
variables, manual equivalents and a troubleshooting table are in `AUTOISA_DIRECT_CI_SETUP.md`.
Python dependencies (`verif/sim/dv/requirements.txt`) are already installed in the venv; do not
`pip install` into the system Python.

## Common Commands

### Running Simulations

```bash
# Run a single test with Verilator
export DV_SIMULATORS=veri-testharness
cd verif/sim
python3 cva6.py --target cv32a60x --iss=$DV_SIMULATORS --iss_yaml=cva6.yaml \
    --c_tests ../tests/custom/hello_world/hello_world.c \
    --linker=../../config/gen_from_riscv_config/linker/linker.ld

# Run with Spike ISS for comparison (verifies against reference model)
export DV_SIMULATORS=veri-testharness,spike

# Run a C program with printf (requires RISC-V Proxy Kernel)
bash verif/regress/veri-testharness-pk-tests.sh
```

### Regression Tests

```bash
# Smoke tests (builds and runs initial verification)
export DV_SIMULATORS=veri-testharness,spike
bash verif/regress/smoke-tests.sh

# RISC-V compliance tests
bash verif/regress/dv-riscv-compliance.sh

# RISC-V architecture tests
bash verif/regress/dv-riscv-arch-test.sh

# Random instruction generation tests
bash verif/regress/dv-generated-tests.sh

# Coremark benchmark
bash verif/regress/coremark.sh
```

### Build Targets

```bash
# Verilator build
make verilate

# VCS build
make vcs_build

# Clean build artifacts
make clean
```

### AutoISA Direct-CI (CV-X-IF CDFG engine)

```bash
# The one regression command: engine unit TB (3,069 checks), 12 full-core tests on cv32a65x
# with CSV reports, and the Phase-2 stages: provider contract self-test, CDFG
# configuration checks, engine equivalence against the frozen Phase-1 engine, and the
# timing check (every provider and the engine at most 0.9 of the core multiplier's
# worst path; needs Yosys + Nangate45 in tools/). ~4-5 min, ~5-6 min when the core is rebuilt.
bash verif/regress/run_autoisa_direct_ci_all.sh

# CDFG table -> generated files. Edit config/cdfg/cdfg_table.yaml, never a generated file
# ("GENERATED FILE -- DO NOT EDIT") or the lines between the "BEGIN CDFG providers" and
# "END CDFG providers" markers of the three file lists.
python3 util/gen_cdfg_cfg.py              # rewrites core/cvxif_example/include/cdfg_cfg_pkg.sv,
                                          # core/cvxif_example/cdfg_prov_bank.sv, in
                                          # verif/tb/cvxif_cdfg/ cdfg_ref_pkg.sv (reference) and
                                          # cdfg_prov_binds.svh (checker binds), in
                                          # verif/tests/custom/cv_xif/ cvxif_cdfg_macros.h
                                          # (<mnemonic>_cls macros, free ids) and cvxif_cdfg_ref.h
                                          # (C reference, cdfg_exec()), and the provider block of
                                          # core/Flist.cva6, core/Flist.cva6_gate and
                                          # verif/tb/cvxif_cdfg/Flist.cdfg
python3 util/gen_cdfg_cfg.py --check      # all up to date? (stage 4 also runs the 15 generator
                                          # tests: python3 util/test_gen_cdfg_cfg.py; they need
                                          # the host C compiler cc)
python3 util/gen_cdfg_cfg.py --list       # ids, providers, .insn line per CDFG
python3 util/gen_cdfg_cfg.py --providers  # "idx name provider path" per CDFG: the contract and
                                          # equivalence scripts compile the providers from it

# Timing: every provider in the table, alone and inside the engine, against the core's
# multiplier (Yosys + Nangate45, open-source; ~10 s), plus the coprocessor's issue path back
# to the core (report only). Tables in pd/cdfg_timing/out/summary.md.
python3 pd/cdfg_timing/cdfg_timing.py
python3 pd/cdfg_timing/cdfg_timing.py --max-ratio 0.9   # the regression's check; exit 1 if over

# Phase-1 vs Phase-2 differential (step 8; not in the default run, ~12-16 min, 6 core builds):
# every buildable CV-X-IF test on the Phase-1 RTL (2d1b07e68) and the working tree, on
# cv32a60x, cv32a65x and cv64a6_imafdc_sv39_copro (64-bit default + example coprocessor);
# verdict, cycles, commit trace and [cdfg] events must be identical. Since step R the
# Phase-1 side gets the step-R fixes (see below). Since step 10 the events are compared
# with split lines rejoined and without the cdfg_id/job_seq suffix, which only Phase 2
# prints; the Phase-2 side is checked with cdfg_events_to_csv.py check. Swaps core/cvxif_example
# temporarily and restores it on any exit. Never run it alongside the regression command.
bash verif/regress/autoisa_direct_ci_phase1_diff.sh
```

The coprocessor's rs3 guard fault is fixed (Phase 2 step R). On cv32a65x it gets `NrRgprPorts = 6`,
which made its `NrRgprPorts == 3` guards false: it accepted rs3-reading instructions before rs3
was valid, and its ALU dropped rs3. The nine guards now test `>= 3`.
`verif/tests/custom/cv_xif/cvxif_cdfg_rs3_raw.S` is the regression test, run in the one command.
Step R.4 (decision 15) also changed the upstream `ADD_RS3_R` (`cus_add_rs3_rtype rs1, rs2, rs3`):
it wrote a fixed x10 while the core tracked its rd field, so dependent instructions close
behind it read wrong values. It now writes the rd field, which also names rs3, so it means
rs3 = rs1 + rs2 + rs3; `cvxif_add_rs3_rtype.S` is its regression test, in the one command.
The step-8 differential gives its Phase-1 reference both fixes (`--ref-patch step-r`, the
default; `--ref-patch none` turns them off). See design doc §5, the Phase-2 plan §4.4 and §6
risk 6. Since step 12b the one command and the differential build with
`+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK` (one `+define+`: `verif/sim/Makefile` strips every
`+define+`), which binds the simulation-only `core/cvxif_example/cvxif_issue_checker.sv`
(listed in `core/Flist.cva6`, empty without the define) to the coprocessor. It stops a test
whose coprocessor accepts an instruction before the registers it reads are valid: "CVXIF ISSUE
VIOLATION" in `<test>.cv32a65x.log.iss`, shown by the one command as "(no marker)". With it,
the `instr_decoder.sv` rs3 guard set back to `== 3` fails `cvxif_cdfg_rs3_raw` and
`cvxif_add_rs3_rtype` (before, it passed every test), and the coprocessor's CDFG guard set
back fails `cvxif_cdfg_rs3_raw` (the only test tried; `cvxif_add_rs3_rtype` runs on the ALU
path).

The one regression command must stay green after every change to `core/cvxif_example/`, and
`results/autoisa_direct_ci/*.csv` must stay byte-identical (`git status --short results/`)
unless a change is meant to alter timing. They changed once on purpose, in Phase 2 step 10b
(decision 16): every `[cdfg]` event line ends with `cdfg_id=<n> job_seq=<n>`; `job_seq`
numbers the jobs and, unlike the core's transaction id, is never reused. So `*_latency.csv`
has one row per job (before, a later job with the same id replaced an earlier one), and both
CSV kinds end with `cdfg_id,job_seq`. `cdfg_events_to_csv.py` checks those two fields before
it writes (`check`); stage 2 fails if a report cannot be made.
`verif/tb/cvxif_cdfg/cdfg_engine_phase1_ref.sv` is the frozen Phase-1 engine the equivalence
stage compares against (it strips the two fields, which the frozen engine cannot print, and
checks them on their own; decision 17), and
`verif/tb/cvxif_cdfg/cdfg_phase1_decode_ref_pkg.sv` the frozen Phase-1 decode table the
configuration checks compare the legacy aliases against; never edit either (the engine copy's
header comment, which named the wrong copyright holder and author, was corrected on 2026-12-12
with the owner's approval; its code is unchanged). Since Phase 2
step 3 the engine (`cdfg_engine.sv`) holds no datapath: computation lives in providers
(`cdfg_prov_*.sv`) behind the provider contract. Since step 6 the engine carries the CDFG
table index from `cdfg_decode()`, and `cdfg_dispatch.sv` starts the provider at that index
(instances generated into `cdfg_prov_bank.sv`). Since step 7c the coprocessor decodes CDFG
instructions with `cdfg_decode()` alone and answers them from the table; `instr_decoder.sv`
decodes only the ALU instructions. Since step 7d the class encoding runs through the real
core too (`<mnemonic>_cls` macros, generated since step 13a into `cvxif_cdfg_macros.h`, which
`cvxif_macros.h` includes; tests `cvxif_cdfg_class*.S`). Since
step 9 the table holds a third CDFG, `varmul` (id 3, `cus_varmul_cls`, `cdfg_prov_varmul.sv`):
rd = rs1 * rs2 in max(1, bitlen(rs2)) cycles, the first latency that depends on operand data
(table expression `bitlen(b) if b != 0 else 1`). `cdfg_engine.sv`, `cdfg_dispatch.sv` and
`cvxif_example_coprocessor.sv` did not change; the RTL change is the provider plus the two
generated files. Since step 13 the generator also writes the test macros, a C reference, the
checker binds and the provider lines of the file lists, and the scripts take the providers from
`--providers`. How to add a CDFG, step by step, with what each stage checks and the limits:
`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md` (besides the table entry and the provider, a new CDFG needs
its golden values in `test_table_values` and, if its latency is not a constant, a directed test
and its CSV).
Its tests are `cvxif_cdfg_varmul.S` (latency of every job checked against the table) and
`autoisa_direct_ci_varmul.c`. Since step 11 the engine unit testbench (`cdfg_tb.sv`) runs the
protocol matrix (kill queued / running / done cycle / buffered, backpressure 1/2/4/8,
queue-full, commit gate, randomized), every ordered pair back to back and a mixed stream for
every table index, with result and latency from `cdfg_ref_pkg.sv`, which the generator makes
from the table's `reference` and `latency` (latency is computed modulo 2^XLEN and must be
1..65535 cycles, decision 19). A new CDFG needs no unit-testbench change: since step 13c the
checker `bind`s come from the generated `cdfg_prov_binds.svh`. Its sections 1-17 (664 checks,
printed as a subtotal) stay unchanged (decision 20).
Since step 12a the provider contract self-test's dispatch run does the same through the
dispatcher (every table index, model from `cdfg_ref_pkg`), plus one `+IDX=n` run per table
entry; there too a new CDFG needs nothing. Since step 13b the full-core test
`autoisa_direct_ci_table.c` runs every table index and legal parameter value through the core
(408 jobs today) against the generated C reference `cvxif_cdfg_ref.h`.
Documents:

- `AUTOISA_DIRECT_CI_TUTORIAL.md` (spec; instructor-provided, local only, see below), `AUTOISA_DIRECT_CI_DESIGN.md`, `AUTOISA_DIRECT_CI_RESULTS.md` — Phase 1
- `AUTOISA_DIRECT_CI_PHASE2_PLAN.md` — Phase 2 plan and current status (configuration-driven CDFG providers)
- `AUTOISA_DIRECT_CI_PHASE2_RESULTS.md` — Phase 2 results: every stage's figures, the differential, each exit criterion with its evidence, limits and follow-on work
- `AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md` — engine/provider interface rules C1-C6
- `AUTOISA_DIRECT_CI_ADDING_A_CDFG.md` — how to add a CDFG (table entry, provider, tests), what each regression stage checks for it, limits, troubleshooting
- `AUTOISA_DIRECT_CI_SETUP.md` — local tool environment
- `pd/cdfg_timing/README.md` — does a provider fit in one cycle: method, latest results, limits, the regression check and what to do when it fails
- `pd/cdfg_timing/yosys_synth_guide.md` — hands-on Yosys synthesis and timing tutorial (practice files in `pd/cdfg_timing/lab/`)

Instructor-provided documents: `AUTOISA_DIRECT_CI_TUTORIAL.md`, `autoisa-direct-ci-integration.md`
and `AutoISA_Direct_CI_CDFG_Configuration_Plan.md` are the instructor's working instructions and
must not be published. They are untracked and ignored through `.git/info/exclude` (local only),
with a lasting copy in `/home/user/cva6_UROP_instructor_docs/`; never `git add` or push them.
Checking out a commit that still tracks them (older `master`, the `phase2-*` branches) and coming
back deletes the working copies: restore them from that folder.

Copyright: a new file gets `Copyright 2026 Man To Tam` and
`SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0` (the generator writes both into its outputs); a
changed CVA6 file gets one `Modified <year> by Man To Tam: <what changed>` line under its original,
untouched notices (the Phase-1 differential's precondition ignores such lines). See `NOTICE`.

## Environment Variables

Key variables for simulation and testing:

- `RISCV` - Path to RISC-V toolchain (required; set by the venv)
- `CV_SW_PREFIX` - Toolchain name prefix, `riscv-none-elf-` here (set by the venv)
- `DV_SIMULATORS` - Simulator(s) to use: `veri-testharness`, `vcs-testharness`, `vcs-uvm`, `spike` (default: `veri-testharness,spike`)
- `DV_TARGET` - Hardware configuration: `cv64a6_imafdc_sv39`, `cv32a60x`, `cv32a65x`, etc. (default: `cv64a6_imafdc_sv39`)
- `DV_TESTLISTS` - Test list YAML files to run
- `DV_OPTS` - Additional options passed to cva6.py
- `NUM_JOBS` - Number of parallel jobs for make
- `VERILATOR_INSTALL_DIR` - Path to Verilator installation
- `SPIKE_INSTALL_DIR` - Path to Spike installation

## Directory Structure

### Core CPU (`core/`)

The standalone CVA6 core RTL (no APU dependencies):

- **Pipeline Stages:**
  - `frontend/` - Instruction fetch, branch prediction (BTB, BHT, RAS)
  - `id_stage.sv` - Instruction decode
  - `issue_stage.sv` - Issue stage
  - `ex_stage.sv` - Execute stage (ALU, multiplier, divider)
  - `commit_stage.sv` - Commit stage

- **Functional Units:**
  - `alu.sv`, `mul_unit.sv`, `div_unit.sv` - Arithmetic units
  - `load_store_unit.sv` - Memory operations
  - `acc_dispatcher.sv`, `seri_engine.sv` - Accelerator interface
  - `cvfpu/` - Floating-point unit (using fpnew from cvfpu submodule)

- **Memory Management:**
  - `cva6_mmu/` - MMU, TLB, page table walker
  - `cache_subsystem/` - I-cache, D-cache, HPDcache
  - `pmp/` - Physical memory protection

- **Control:**
  - `csr_regfile.sv` - CSRs (large file ~127KB)
  - `controller.sv` - Control logic
  - `cva6.sv` - Top-level core module

### APU Platform (`corev_apu/`)

FPGA emulation platform with peripherals (UART, timer, PLIC, debug module).

### Verification (`verif/`)

- `sim/cva6.py` - Main simulation script
- `sim/dv/` - riscv-dv integration for random instruction generation
- `regress/*.sh` - 40+ regression test scripts
- `tests/` - Test sources (custom, compliance, arch-tests)
- `bsp/` - Board support package for test programs
- `tb/core/` - Testbench for standalone core
- `core-v-verif/` - Shared verification infrastructure (submodule)

### Configuration (`config/`)

- Hardware configurations managed via `riscv-config`
- Generated configs in `config/gen_from_riscv_config/`

### Tools (`util/`)

- `toolchain-builder/` - Build RISC-V GCC toolchain
- Various utility scripts

## Architecture Overview

**Pipeline Stages (6-stage, in-order):**
1. **Frontend** - Fetch with branch prediction (BTB, BHT, RAS)
2. **ID Stage** - Instruction decode
3. **Issue Stage** - Scoreboard and issue
4. **EX Stage** - Execute (ALU, multiplier, divider, LSU)
5. **Commit Stage** - Writeback and commit

**Key Interfaces:**
- AXI interface for memory (via `axi_shim.sv`)
- CVXIF (CORE-V eXtension Interface) for custom accelerators
- RVFI (RISC-V Formal Interface) probes for formal verification

**Configuration System:**
- Use `riscv-config` to generate hardware configurations
- Config packages in `core/include/` define parameters (XLEN, cache sizes, etc.)
- Target selection via `DV_TARGET` or Makefile `target` parameter

## Verification Approach

1. **Directed tests** - riscv-tests, riscv-compliance, riscv-arch-test suites
2. **Random tests** - riscv-dv generates random instruction sequences
3. **Comparison** - Spike ISS used as reference model for trace comparison
4. **UVM** - VCS UVM testbench with coverage (industrial verification)

Logs are written to `verif/sim/out_YEAR-MONTH-DAY/`.

## Code Style Notes

- SystemVerilog RTL in `core/`
- Uses `verible-verilog-format` for formatting
- Parameters preferred over `ifdef` for configuration
- Eclipse Contributor Agreement (ECA) required for contributions
- See `CONTRIBUTING.md` for contribution guidelines
