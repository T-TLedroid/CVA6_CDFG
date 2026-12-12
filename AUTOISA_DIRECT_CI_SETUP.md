# AutoISA Direct-CI — Local Environment Setup

> How the tool environment for the Direct-CI work is set up on this machine, and how to
> rebuild it. Used by [`AUTOISA_DIRECT_CI_RESULTS.md`](./AUTOISA_DIRECT_CI_RESULTS.md) (Phase 1)
> and [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md) (Phase 2), and by
> [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md) (adding a CDFG).
> Last verified 2026-12-10.

## 1. Daily use

```bash
source /home/user/cva6_UROP/.venv/bin/activate
bash verif/regress/run_autoisa_direct_ci_all.sh     # ~3 min; ~4 min when it rebuilds the core model (RTL changed)
deactivate                                          # restores the previous environment
```

Activating the venv is all that is needed: it selects the venv Python and also exports the
tool variables in §3. Nothing here needs `sudo`.

Expected output of the one command:

| Stage | Pass marker |
|---|---|
| `[1/6]` engine unit testbench | `[cdfg_tb] sections 1-17: 664 checks passed, 0 FAILED`, one `[cdfg_tb] matrix <NAME> ...` line per CDFG, `[cdfg_tb] matrix: N CDFGs, kills queued/running/done/buffered ...`, `[cdfg_tb] pairs: N*N ordered pairs ...`, `[cdfg_tb] mixed stream: 300 jobs ...`, `[cdfg_tb] SUMMARY: <n> checks passed, 0 FAILED`. With the three CDFGs of Phase 2 (`delay`, `cdfg_demo`, `varmul`): `matrix: 3 CDFGs, kills queued/running/done/buffered 3/3/6/3, N/A 0`, `pairs: 9`, `SUMMARY: 3069` (332 until Phase 2 step 9e added the varmul sections, 664 until step 11 added the matrix for every CDFG) |
| `[2/6]` full core (cv32a65x) + CSV reports | one `SUCCESS` line per test in `TESTS` of `verif/regress/autoisa_direct_ci.sh`; the twelve of Phase 2: `cvxif_mac`, `cvxif_delay`, `cvxif_cdfg_demo`, `autoisa_direct_ci_correctness`, `autoisa_direct_ci_overlap`, `cvxif_cdfg_class`, `cvxif_cdfg_class_illegal`, `cvxif_cdfg_varmul`, `autoisa_direct_ci_varmul`, `autoisa_direct_ci_table` (since Phase 2 step 13b; it writes no CSV), `cvxif_cdfg_rs3_raw`, `cvxif_add_rs3_rtype` (a CDFG added since may bring its own test and CSVs, [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md) step 5); then `[cdfg_report] wrote N job rows` per latency CSV (10, 6, 21, 90 for Phase 2's four). Since Phase 2 step 10 a report that cannot be made (the converter checks the trace's `cdfg_id` / `job_seq` first and writes nothing if they are wrong) or a missing `overlap.csv` fails the stage. Since step 12b the core is built with `+define+CDFG_EVENT_TRACE+CVXIF_ISSUE_CHECK`; a test the CV-X-IF issue checker stops shows as `(no marker)` (troubleshooting below) |
| `[3/6]` provider contract self-test (Phase 2) | `PASS (cdfg_prov_ref, 20000 cycles, rules C1-C6 clean)`, eight `mutation N  caught by Cx  ok`, `PASS (cdfg_prov_delay, 200000 cycles, rules C1-C6 clean)`, `PASS (cdfg_prov_demo, 200000 cycles, rules C1-C6 clean)`, `PASS (cdfg_dispatch, 200000 cycles, rules C1-C6 clean)` after one `idx <n> <NAME> ...` line per table entry, `PASS (cdfg_prov_varmul, 200000 cycles, rules C1-C6 clean)`, then per table entry an `idx` line and `PASS (cdfg_dispatch idx <n> <NAME>, 50000 cycles, rules C1-C6 clean)` (one run per table entry; since Phase 2 step 12a, which also made the dispatch run draw every table index from `cdfg_ref_pkg`), `=== provider contract self-test: PASS ===` |
| `[4/6]` CDFG configuration checks (Phase 2) | under `--- generated files are up to date ---`, one `is up to date` line per generated file: `cdfg_cfg_pkg.sv`, `cdfg_prov_bank.sv`, `cdfg_ref_pkg.sv` (since Phase 2 step 11b), `cvxif_cdfg_macros.h` (13a), `cvxif_cdfg_ref.h` (13b), `cdfg_prov_binds.svh` (13c), and the `provider block` of `core/Flist.cva6`, `core/Flist.cva6_gate` and `Flist.cdfg` (13c); `[gen_cdfg_cfg test] 15 passed, 0 failed, 0 skipped` (12 until step 11b, 13 until 13a, 14 until 13b), `[cdfg_cfg_check] PASS: ... 0 failed`, `=== CDFG configuration checks: PASS ===` |
| `[5/6]` engine equivalence (Phase 2) | three `seed N PASS: 300000 cycles, outputs identical, event traces identical (N lines), cdfg_id/job_seq checked (N jobs)`, `mutation ... rejected: ...  ok` lines, twelve fixed and one `ack_bcast_<short>` per table entry (fifteen with the three Phase-2 CDFGs; twelve in all until Phase 2 step 10a), `=== engine equivalence: PASS ===` |
| `[6/6]` CDFG timing check (Phase 2) | one `[cdfg_timing] ok ...` line per provider and engine per variant (three per provider and three for the engine: 12 with the three Phase-2 CDFGs), one `[cdfg_timing] info ... cvxif_issue_path ... (report only, not checked)` line per variant (the coprocessor's issue path back to the core), `[cdfg_timing] PASS: all N (design, variant) pairs at or below 0.90 of the core multiplier`, `=== CDFG timing check: PASS ===` |
| end | `ALL AUTOISA DIRECT-CI VERIFICATION PASSED`, exit status 0 |

Stage 2 rewrites `results/autoisa_direct_ci/*.csv`. They are deterministic, so
`git status --short results/` printing nothing means the run reproduced the committed results.
Its simulation output goes to the fixed, git-ignored `verif/sim/out_autoisa_direct_ci/` (the
logs are `veri-testharness_sim/<test>.cv32a65x.log.iss`), so other `cva6.py` runs, with or
without `-o`, no longer affect which logs it reads (since the cleanup after Phase-2 step 8).

Stage 4 can also prove that its consistency check rejects wrong tables (seven mutations, about
4 extra minutes on this machine; not part of the default run):

```bash
bash verif/regress/autoisa_direct_ci_cfg.sh --mutations
```

Phase-2 step 8 added a differential check against the Phase-1 RTL (plan §4.2). It is not part
of the default run: each target is built twice, so it takes about 12-14 minutes. It runs every
CV-X-IF test that builds on the Phase-1 RTL (`2d1b07e68`) and on the working tree, and compares
the verdict, the cycle count, the commit trace and the `[cdfg]` events. The targets are
cv32a60x, cv32a65x and `cv64a6_imafdc_sv39_copro`. That last one is the 64-bit default with the
example coprocessor switched on; the default itself builds none.

```bash
bash verif/regress/autoisa_direct_ci_phase1_diff.sh      # [--targets "..."] [--tests "..."]
```

It passes with `=== Phase-1 vs Phase-2 differential: PASS ===` and exit status 0. Exit 3 means
a target was inconclusive, not gated or not applicable. Do not run it while the regression
command runs: both use `work-ver/`. It swaps `core/cvxif_example/` and the two file lists to
the Phase-1 versions while it runs, and restores them on any exit, Ctrl-C included, with a
checksum check. With the default targets it leaves the cv32a65x Phase-2 model in `work-ver/`. Output is in
`verif/sim/out_phase1_diff/` (`summary.txt`).

Stage 4 needs PyYAML (in the venv), the RISC-V toolchain (`RISCV`) and, since Phase 2 step 13b,
the host C compiler `cc` (`/usr/bin/cc` here): `test_c_ref_matches_eval` and `test_packed_params`
compile the generated C reference for the host. Stages 3 and 5 need PyYAML too since step 13c:
they take the provider files from `python3 util/gen_cdfg_cfg.py --providers`. Stage 6 needs
PyYAML and the synthesis tools of §4.7; it takes about 10 s and writes only to the git-ignored
`pd/cdfg_timing/out/`.

## 2. What is installed where

| Component | Location | Version | In git? |
|---|---|---|---|
| RISC-V toolchain | `/home/user/cva6toolchain` | `riscv-none-elf-gcc` 13.1.0 | outside the repo |
| Python venv | `.venv/` | Python 3.12, `verif/sim/dv/requirements.txt` | no (`/.venv/` is git-ignored) |
| Verilator | `tools/verilator-v5.008/` | 5.008 (tag `v5.008` + `verif/regress/verilator-v5.patch`) | no (`/tools/` is git-ignored) |
| Spike | `tools/spike/` | 1.1.1-dev `b3149ab0` (vendored `riscv-isa-sim`) | no |
| Boost (for Spike) | `tools/boost-local/` | 1.83, unpacked from Ubuntu `.deb`s | no |
| Unit-TB build dir | `tools/cdfg_tb_obj/` | generated | no |
| Contract self-test build dir | `tools/cdfg_provider_contract_obj/` | generated | no |
| Configuration check build dir | `tools/cdfg_cfg_check_obj/` | generated | no |
| Equivalence build dirs | `tools/cdfg_equiv_obj/`, `tools/cdfg_equiv_obj.mut/` | generated | no |
| Yosys + slang plugin (OSS CAD Suite) | `tools/oss-cad-suite/` | release 2026-12-09, Yosys 0.71+220 | no |
| Nangate45 cell library | `tools/nangate45/NangateOpenCellLibrary_typical.lib` | OpenROAD-flow-scripts `6c6fc7e2` | no |

Machine: Ubuntu 24.04. The system Verilator (`/usr/bin/verilator`, 5.020) is **not** usable for
the full-core flow: `cva6.py` refuses any version other than 5.008.

`verif/tb/cvxif_cdfg/obj_dir/` used to be committed. It held generated Verilator output with
another machine's absolute paths (`/home/tt/...`) baked in, which broke the unit-testbench build
here. It is removed from git and git-ignored; `verif/tb/cvxif_cdfg/run.sh` now builds in
`tools/cdfg_tb_obj` (override with `CDFG_TB_OBJDIR`).

## 3. Variables set by `.venv/bin/activate`

The venv's `activate` script has a block appended (see §4.5) that sets:

| Variable | Value | Why |
|---|---|---|
| `RISCV` | `/home/user/cva6toolchain` (kept if already set) | required by every regression script |
| `CV_SW_PREFIX` | `riscv-none-elf-` | so `setup-env.sh` derives the right `RISCV_CC` / `RISCV_OBJCOPY` |
| `VERILATOR_INSTALL_DIR` | `tools/verilator-v5.008` | Verilator binary + include dir for the core Makefile |
| `SPIKE_INSTALL_DIR` | `tools/spike` | `cva6.py` checks the Spike version even for Verilator-only runs |
| `CDFG_TB_OBJDIR` | `tools/cdfg_tb_obj` | unit-TB build dir (same as the `run.sh` default) |
| `NUM_JOBS` | `8` (kept if already set) | parallel make |
| `PATH` | prepends Verilator, Spike and toolchain `bin` | |
| `LD_LIBRARY_PATH` | prepends `tools/boost-local/usr/lib/x86_64-linux-gnu` and `tools/spike/lib` | Spike was linked against the local Boost |
| `CPLUS_INCLUDE_PATH`, `C_INCLUDE_PATH` | prepend Verilator's `include/vltstd` | DPI headers (`svdpi.h`, `vpi_user.h`) |

`deactivate` restores `PATH` and the three path variables and unsets the rest.

## 4. Rebuilding from scratch

Run from the repo root. Each tool lands in a git-ignored directory.

### 4.1 Python venv

```bash
python3 -m venv .venv
.venv/bin/pip install -r verif/sim/dv/requirements.txt
```

### 4.2 Verilator 5.008 (a long build; not timed)

```bash
I=$PWD/tools/verilator-v5.008 && mkdir -p $I/build-v5.008 && cd $I/build-v5.008 \
 && git clone https://github.com/verilator/verilator.git -b master . && git checkout v5.008 \
 && (git apply ../../../verif/regress/verilator-v5.patch || true) \
 && unset VERILATOR_ROOT && autoconf && ./configure --prefix=$I && make -j8 && make install
cd - && tools/verilator-v5.008/bin/verilator --version      # Verilator 5.008 ...
```

Prerequisites already present on this machine: `autoconf`, `flex`, `bison`, `help2man`,
`libfl-dev`, `g++`. Run a long build detached (`setsid nohup ... &`) — it is killed if the
terminal or session that started it ends; `make` resumes from the objects already built.

### 4.3 Boost, without root

```bash
mkdir -p /tmp/boost-debs && cd /tmp/boost-debs
apt-get download libboost-dev libboost1.83-dev libboost-regex1.83-dev libboost-regex1.83.0 \
                 libboost-system1.83-dev libboost-system1.83.0
for d in *.deb; do dpkg -x $d /home/user/cva6_UROP/tools/boost-local; done
cd -
```

### 4.4 Spike (about 11 min with 8 jobs)

```bash
rm -rf verif/core-v-verif/vendor/riscv/riscv-isa-sim/build tools/spike
B=$PWD/tools/boost-local/usr
NUM_JOBS=8 BOOST_INSTALL_DIR=$B BOOST_LIBDIR=$B/lib/x86_64-linux-gnu \
CMAKE_POLICY_VERSION_MINIMUM=3.5 \
CPLUS_INCLUDE_PATH=$B/include:/usr/share/verilator/include/vltstd \
C_INCLUDE_PATH=/usr/share/verilator/include/vltstd \
LIBRARY_PATH=$B/lib/x86_64-linux-gnu LD_LIBRARY_PATH=$B/lib/x86_64-linux-gnu \
bash verif/regress/install-spike.sh
ls -l tools/spike/bin/spike        # must exist -- see the note below
```

- `install-spike.sh` has no `set -e`: it **prints success and exits 0 even when the build
  failed**. Always check that `tools/spike/bin/spike` exists.
- The `vltstd` headers above came from the system Verilator, which is what was used for the
  build here. `tools/verilator-v5.008/share/verilator/include/vltstd` holds the same standard
  DPI headers and should work equally, but that combination has not been built.

### 4.5 Tool variables on venv activation

Append this block to `.venv/bin/activate` (it is not in git, so it must be re-added whenever
the venv is recreated):

```bash
# ---- CVA6 / AutoISA Direct-CI tool environment (added for this repo) ----
_CVA6_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
_cva6_old_PATH="$PATH"
_cva6_old_LD="${LD_LIBRARY_PATH-}"
_cva6_old_CPP="${CPLUS_INCLUDE_PATH-}"
_cva6_old_C="${C_INCLUDE_PATH-}"
export RISCV="${RISCV:-/home/user/cva6toolchain}"
export CV_SW_PREFIX="riscv-none-elf-"
export VERILATOR_INSTALL_DIR="$_CVA6_ROOT/tools/verilator-v5.008"
export SPIKE_INSTALL_DIR="$_CVA6_ROOT/tools/spike"
export CDFG_TB_OBJDIR="$_CVA6_ROOT/tools/cdfg_tb_obj"
export NUM_JOBS="${NUM_JOBS:-8}"
_CVA6_BOOST="$_CVA6_ROOT/tools/boost-local/usr/lib/x86_64-linux-gnu"
export PATH="$VERILATOR_INSTALL_DIR/bin:$SPIKE_INSTALL_DIR/bin:$RISCV/bin:$PATH"
export LD_LIBRARY_PATH="$_CVA6_BOOST:$SPIKE_INSTALL_DIR/lib${_cva6_old_LD:+:$_cva6_old_LD}"
# Verilator DPI headers (svdpi.h, vpi_user.h) needed when building Spike's fesvr.
export CPLUS_INCLUDE_PATH="$VERILATOR_INSTALL_DIR/share/verilator/include/vltstd${_cva6_old_CPP:+:$_cva6_old_CPP}"
export C_INCLUDE_PATH="$VERILATOR_INSTALL_DIR/share/verilator/include/vltstd${_cva6_old_C:+:$_cva6_old_C}"

_cva6_restore_env() {
    export PATH="$_cva6_old_PATH"
    export LD_LIBRARY_PATH="$_cva6_old_LD"; [ -n "$_cva6_old_LD" ] || unset LD_LIBRARY_PATH
    export CPLUS_INCLUDE_PATH="$_cva6_old_CPP"; [ -n "$_cva6_old_CPP" ] || unset CPLUS_INCLUDE_PATH
    export C_INCLUDE_PATH="$_cva6_old_C"; [ -n "$_cva6_old_C" ] || unset C_INCLUDE_PATH
    unset CDFG_TB_OBJDIR RISCV CV_SW_PREFIX VERILATOR_INSTALL_DIR SPIKE_INSTALL_DIR NUM_JOBS
    unset -f _cva6_restore_env
}
# Hook into the venv's own deactivate so one command undoes everything.
_cva6_body="$(declare -f deactivate)"
eval "_cva6_venv_deactivate${_cva6_body#deactivate}"
unset _cva6_body
deactivate () { _cva6_restore_env; _cva6_venv_deactivate "$@"; unset -f _cva6_venv_deactivate; }
```

### 4.6 Optional: system Boost instead of §4.3 (needs root)

```bash
sudo apt install libboost-regex-dev libboost-system-dev
```

With this, §4.3 and the `BOOST_*` / `tools/boost-local` settings are unnecessary. Not done on
this machine.

### 4.7 Synthesis tools for the timing flow (no root)

`pd/cdfg_timing/cdfg_timing.py` uses these (see `pd/cdfg_timing/README.md`), and so does stage
`[6/6]` of the regression command, the CDFG timing check. Without them that stage fails.

```bash
cd tools
curl -LO https://github.com/YosysHQ/oss-cad-suite-build/releases/download/2026-12-09/oss-cad-suite-linux-x64-20261209.tgz
echo "47d45d058469b7b6b7ca0cdbaa2c9c8ce4f381b3b08271f6b2df91c77ec8b964  oss-cad-suite-linux-x64-20261209.tgz" | sha256sum -c
tar xzf oss-cad-suite-linux-x64-20261209.tgz && rm oss-cad-suite-linux-x64-20261209.tgz   # 2.3 GB unpacked

mkdir -p nangate45
curl -L -o nangate45/NangateOpenCellLibrary_typical.lib \
  https://raw.githubusercontent.com/The-OpenROAD-Project/OpenROAD-flow-scripts/6c6fc7e21b2d0b5b88b1a52d0a5860ea4d88e9e5/flow/platforms/nangate45/lib/NangateOpenCellLibrary_typical.lib
echo "8d540a4d4cf6d09d27c87ad067857a9c0c2eeb023ab7a56e058cd3113db4e9b1  nangate45/NangateOpenCellLibrary_typical.lib" | sha256sum -c
```

**Do not put `tools/oss-cad-suite/bin` on `PATH`, and do not source its `environment`
script.** The suite ships its own Verilator, and `cva6.py` accepts only 5.008. The timing
script calls `tools/oss-cad-suite/bin/yosys` by its full path.

The Nangate45 library comes with its own licence terms, given in the file header; it is not
committed.

## 5. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `No rule to make target '/home/tt/cva6_UROP/.../cdfg_tb_main.cpp'` | Building in a stale `verif/tb/cvxif_cdfg/obj_dir` from another machine | Delete that directory; `run.sh` builds in `tools/cdfg_tb_obj` |
| Full-core tests all print `(no marker)` within a second, then `FileNotFoundError ... .log.iss` | `cva6.py` aborted before simulating; `autoisa_direct_ci.sh` hides its output | Run one `cva6.py` command by hand (see `AUTOISA_DIRECT_CI_DESIGN.md` §9) to see the real error; usually one of the next three rows |
| One full-core test prints `(no marker)`, and its `verif/sim/out_autoisa_direct_ci/veri-testharness_sim/<test>.cv32a65x.log.iss` has `CVXIF ISSUE VIOLATION: instr ... accepted with register_read=..., rs_valid=...` | The coprocessor accepted an instruction before every register it reads was valid (Phase 2 step 12b checker, `core/cvxif_example/cvxif_issue_checker.sv`) | A real coprocessor fault: look at the issue guard of the path that decoded `instr` (`instr_decoder.sv` or the CDFG path in `cvxif_example_coprocessor.sv`); do not remove the define |
| `Please set the environment variable RISCV_CC` | Toolchain prefix not detected | `export CV_SW_PREFIX=riscv-none-elf-` (the venv does this) |
| `You are currently using version - unknown - of Spike` | Spike missing from `tools/spike` | §4.4 |
| `You are currently using version 5.020 of Verilator, should be: 5.008` | System Verilator picked up | Activate the venv, or §4.2 |
| Spike `configure`: `could not detect the boost libraries` | Boost not installed | §4.3 or §4.6 |
| Spike build: `Compatibility with CMake < 3.5 has been removed` (yaml-cpp) | CMake 4 rejects the old yaml-cpp project | `CMAKE_POLICY_VERSION_MINIMUM=3.5` |
| Spike build: `svdpi.h` / `vpi_user.h: No such file` | DPI headers not on the include path | add Verilator's `include/vltstd` to `CPLUS_INCLUDE_PATH` and `C_INCLUDE_PATH` |
| Stage `[3/6]` or `[5/6]`: `FAILED: cannot list the providers` | `util/gen_cdfg_cfg.py --providers` failed: no PyYAML (venv not active) or an invalid table (its error is printed above the line) | Activate the venv; fix the table (`python3 util/gen_cdfg_cfg.py --check` shows the error) |
| Verilator: `Cannot find include file: cdfg_prov_binds.svh` | Verilator 5.008 does not look next to the including file; a testbench build without the include path | Add `-I verif/tb/cvxif_cdfg` (`Flist.cdfg` carries `+incdir+verif/tb/cvxif_cdfg`; the contract and equivalence scripts pass `-I`) |
| Stage `[4/6]`: `needs one line '// BEGIN CDFG providers: ...' and after it one line '// END CDFG providers'` | A file list lost or doubled a marker line of its generated provider block | Restore the two marker lines (`#` instead of `//` in `Flist.cdfg`), then `python3 util/gen_cdfg_cfg.py` |
| Verilator: `Unknown verilator comment` | An SV comment line starts with the word `verilator` (parsed as a directive) | Reword the comment |
| Yosys sits at `Executing ABC pass` for many minutes on a multiplier | SAT sweeping (`&fraig`, `scorr`) in ABC's default script does not finish on large multipliers with Kogge-Stone adders | Use `synth -noabc` and the `ABC_SCRIPT` recipe in `pd/cdfg_timing/cdfg_timing.py`, as that script does |
| Stage `[6/6]`: `FAILED: the timing flow did not run`, with `Yosys ... not found` or `liberty ... not found` | The synthesis tools are not installed | §4.7, or point `YOSYS` / `LIBERTY` at other copies |
| `You are currently using version 5.055 of Verilator` after installing the synthesis tools | `tools/oss-cad-suite/bin` was put on `PATH` | Remove it from `PATH` (§4.7) |
