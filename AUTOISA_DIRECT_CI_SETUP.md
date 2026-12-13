# AutoISA Direct-CI — Tool Environment Setup

> How to set up the tools for the Direct-CI work on a Linux machine, and how to run
> everything. Used by [`AUTOISA_DIRECT_CI_RESULTS.md`](./AUTOISA_DIRECT_CI_RESULTS.md) (Phase 1),
> [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md) (Phase 2) and
> [`AUTOISA_DIRECT_CI_ADDING_A_CDFG.md`](./AUTOISA_DIRECT_CI_ADDING_A_CDFG.md) (adding a CDFG).
> Last verified 2026-12-13 on Ubuntu 24.04, x86_64 (WSL2), with the tools already installed:
> `--check`, the regression from a clean and from an activated shell, the Phase-1
> differential, and the `boost` and `hook` steps and the Nangate45 download, into scratch
> directories. The script's venv, toolchain, Verilator,
> Spike and OSS CAD Suite installs have not been run; those tools were installed earlier, by
> hand.

Two tracked scripts do the work, and nothing in either names a machine:

- `verif/regress/autoisa_setup.sh` checks the tools (`--check`) and installs what is missing
  into `tools/` (git-ignored), without root.
- `verif/regress/autoisa_env.sh` is the environment: it finds the tools and exports the
  variables of §3. `source .venv/bin/activate` loads it once the setup has added its hook,
  and every regression script loads it itself when it is not loaded.

## 0. A new machine

```bash
git clone --recursive <repository URL> cva6_UROP && cd cva6_UROP
bash verif/regress/autoisa_setup.sh --check     # what is there, what is missing, which host packages
bash verif/regress/autoisa_setup.sh             # install everything missing into tools/
#   ... or, to use a RISC-V GCC you already have instead of building one:
bash verif/regress/autoisa_setup.sh --riscv /path/to/toolchain
source .venv/bin/activate
bash verif/regress/run_autoisa_direct_ci_all.sh
```

A clone without `--recursive` gets its submodules from the setup's `submodules` step
(`git submodule update --init --recursive` for those not yet initialised); Spike's source is in
the `verif/core-v-verif` submodule.

**Host packages.** The setup never runs `sudo`. When a step lacks a host command or header,
that step fails with the `apt-get` and `dnf` lines that provide it, and the setup goes on with
the other steps. On Debian/Ubuntu the whole set is:

```bash
sudo apt-get install git make gcc g++ python3 python3-venv curl tar device-tree-compiler cmake \
    autoconf automake autotools-dev flex bison help2man perl libfl-dev texinfo gawk libtool bc \
    libgmp-dev libmpfr-dev libmpc-dev zlib1g-dev
```

The second line is needed only to build Verilator and the RISC-V GCC. Fedora/RHEL use
`gcc-c++`, `dtc`, `flex-devel`, `gmp-devel`, `mpfr-devel`, `libmpc-devel` and `zlib-devel` in
their place. Boost does not need to be in the list: the `boost` step unpacks it without root
(§4.3).

**Time and disk.** Spike takes about 11 minutes with 8 jobs. Verilator and the RISC-V GCC are
long builds and have not been timed. The GCC needs about 3.5 GB while it builds
(`util/toolchain-builder/README.md`). Installed, `tools/` holds about 5 GB: the OSS CAD Suite
is 2.3 GB, Spike 1.2 GB and Verilator 0.9 GB. A long build is killed if the terminal that
started it closes, so run it detached (`setsid nohup bash verif/regress/autoisa_setup.sh > setup.log 2>&1 &`).
Every step resumes or skips what is already built.

**Platform.** The setup and the flows are Linux-only. Ubuntu 24.04 on x86_64 is the only
platform they have been run on. The `dnf` package names are given but untested. The pinned OSS
CAD Suite build (Yosys, for stage 6) exists for Linux x86_64 only. Elsewhere, install Yosys with
the yosys-slang plugin yourself and set `YOSYS` to it (§4.7).

## 1. Daily use

```bash
source .venv/bin/activate                           # the venv and the tool environment (§3)
bash verif/regress/run_autoisa_direct_ci_all.sh     # ~4-5 min; ~5-6 min when it rebuilds the core model (RTL changed)
deactivate                                          # restores the previous environment
```

The regression scripts also run from a shell where nothing is activated: each one loads
`verif/regress/autoisa_env.sh` itself, and that activates `.venv`. Nothing here needs `sudo`.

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
4 extra minutes on the machine where this was verified; not part of the default run):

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
the host C compiler `cc`: `test_c_ref_matches_eval` and `test_packed_params`
compile the generated C reference for the host. Stages 3 and 5 need PyYAML too since step 13c:
they take the provider files from `python3 util/gen_cdfg_cfg.py --providers`. Stage 6 needs
PyYAML and the synthesis tools of §4.7 (`YOSYS`, `LIBERTY`); it takes about 10 s and writes only to the git-ignored
`pd/cdfg_timing/out/`.

## 2. What is installed where

Each tool has a default location under `AUTOISA_TOOLS_DIR` (default `<repo>/tools`, which is
git-ignored) and a variable that points elsewhere (§3). The setup step in the last column
installs it at the default location.

| Component | Default location | Override | Version | Setup step |
|---|---|---|---|---|
| RISC-V GCC | `tools/env.local`'s `RISCV` if it sets one; else `tools/riscv`; else the first `riscv*-elf-gcc` on `PATH` | `RISCV` | GCC 13.1.0, `riscv-none-elf` (`util/toolchain-builder`, config `gcc-13.1.0-baremetal`) | `toolchain`, or `--riscv DIR` |
| Python venv | `.venv/` | `AUTOISA_VENV` | Python 3 with `verif/sim/dv/requirements.txt` (PyYAML) | `venv` |
| Verilator | `tools/verilator-v5.008/` | `VERILATOR_INSTALL_DIR` | 5.008 (tag `v5.008` + `verif/regress/verilator-v5.patch`) | `verilator` |
| Boost (for Spike) | the system's; else `tools/boost-local/` | -- | regex and system, the distribution's version (1.83 on Ubuntu 24.04) | `boost` |
| Spike | `tools/spike/` | `SPIKE_INSTALL_DIR` | 1.1.1-dev, the vendored `riscv-isa-sim` of `verif/core-v-verif` | `spike` |
| Yosys + slang plugin (OSS CAD Suite) | `tools/oss-cad-suite/` | `YOSYS` (the `yosys` binary) | release 2026-12-09, Yosys 0.71+220 | `synth` |
| Nangate45 cell library | `tools/nangate45/NangateOpenCellLibrary_typical.lib` | `LIBERTY` | OpenROAD-flow-scripts `6c6fc7e2` | `synth` |
| Unit-TB build dir | `tools/cdfg_tb_obj/` | `CDFG_TB_OBJDIR` | generated | -- |
| Contract self-test build dir | `tools/cdfg_provider_contract_obj/` | `CDFG_PROV_OBJDIR` | generated | -- |
| Configuration check build dir | `tools/cdfg_cfg_check_obj/` | `CDFG_CFG_OBJDIR` | generated | -- |
| Equivalence build dirs | `tools/cdfg_equiv_obj/`, `tools/cdfg_equiv_obj.mut/` | `CDFG_EQUIV_OBJDIR` | generated | -- |

The build directories always stay in this clone's `tools/`, even when `AUTOISA_TOOLS_DIR`
points elsewhere. A system Verilator (Ubuntu 24.04 ships 5.020) is **not** usable for the
full-core flow: `cva6.py` refuses any version other than 5.008.

The committed `results/autoisa_direct_ci/*.csv` were made with GCC 13.1.0 from
`util/toolchain-builder`. Another GCC gives the same test verdicts, but code generation decides
the cycle counts of the C tests, so their CSVs can differ.

`verif/tb/cvxif_cdfg/obj_dir/` used to be committed. It held generated Verilator output with
another machine's absolute paths baked in, which broke the unit-testbench build anywhere else.
It is removed from git and git-ignored; `verif/tb/cvxif_cdfg/run.sh` builds in
`tools/cdfg_tb_obj` (override with `CDFG_TB_OBJDIR`).

## 3. The environment: `verif/regress/autoisa_env.sh`

Source it from bash. `source .venv/bin/activate` does so once the `hook` step has added one
line to the venv's `activate`; `source verif/regress/autoisa_env.sh` does the same without the
hook and activates `.venv` itself.

Each variable keeps a value already set in the environment. Otherwise it is taken from
`tools/env.local`, if that file sets it, and otherwise from the default below.
`tools/env.local` is a git-ignored shell file for this clone's own choices. Write each line as
`VAR="${VAR:-value}"`, so that the environment still wins. `autoisa_setup.sh --riscv DIR`
writes the `RISCV` line there. For tools shared by several clones, put
`AUTOISA_TOOLS_DIR="${AUTOISA_TOOLS_DIR:-/shared/tools}"` there.

| Variable | Default | Why |
|---|---|---|
| `RISCV` | `$AUTOISA_TOOLS_DIR/riscv` if it holds a `riscv*-gcc`, else the directory above the first `riscv*-elf-gcc` on `PATH` | required by every full-core regression script |
| `CV_SW_PREFIX` | from the first `$RISCV/bin/riscv*-gcc` (`riscv-none-elf-` for the toolchain of §4.8) | so `setup-env.sh` derives the right `RISCV_CC` / `RISCV_OBJCOPY` |
| `VERILATOR_INSTALL_DIR` | `$AUTOISA_TOOLS_DIR/verilator-v5.008` | Verilator binary + include dir for the core Makefile |
| `SPIKE_INSTALL_DIR` | `$AUTOISA_TOOLS_DIR/spike` | `cva6.py` checks the Spike version even for Verilator-only runs |
| `YOSYS`, `LIBERTY` | `$AUTOISA_TOOLS_DIR/oss-cad-suite/bin/yosys`, `$AUTOISA_TOOLS_DIR/nangate45/NangateOpenCellLibrary_typical.lib` | the timing flow (§4.7) |
| `NUM_JOBS` | one per GiB of memory, at most one per CPU | parallel make; more jobs than that can run out of memory building the core |
| `PATH` | prepends Verilator's, Spike's and the toolchain's `bin` | |
| `LD_LIBRARY_PATH` | prepends `tools/boost-local`'s library directory (when there is one) and Spike's `lib` | Spike may be linked against the local Boost |
| `CPLUS_INCLUDE_PATH`, `C_INCLUDE_PATH` | prepend Verilator's `include/vltstd` | DPI headers (`svdpi.h`, `vpi_user.h`) |
| `AUTOISA_ENV_ROOT` | this clone | marks the environment as loaded, so scripts do not load it again |

`AUTOISA_TOOLS_DIR` and `AUTOISA_VENV` are read, not exported. `deactivate` restores `PATH`,
the library and include paths, and unsets the variables the file set; a variable that was set
before it keeps its value. `autoisa_env_off` does the same and leaves the venv active.
Activating the venv again, or sourcing the file again, in the same shell unloads and loads
again; a shell started from a loaded one keeps the loaded environment. When a tool is missing,
loading prints `autoisa_env.sh: not found: ...` and points at `--check`.

## 4. Setting up a machine

Run everything from the repository root. Each tool goes into a git-ignored directory.

### 4.0 The setup script

```text
bash verif/regress/autoisa_setup.sh --check          # report only; exit 0 if all is in place
bash verif/regress/autoisa_setup.sh [STEP...]        # install what is missing (all steps by default)
bash verif/regress/autoisa_setup.sh --riscv DIR      # use the RISC-V GCC in DIR (writes tools/env.local)
bash verif/regress/autoisa_setup.sh --jobs N ...     # parallel jobs (default: NUM_JOBS, §3)
```

The steps run in this order. A step whose tool is already in place does nothing.

| Step | Does | By hand |
|---|---|---|
| `submodules` | `git submodule update --init --recursive` for the submodules not initialised (a checked-out one is left alone) | -- |
| `venv` | `python3 -m venv .venv`, then `pip install -r verif/sim/dv/requirements.txt` | §4.1 |
| `toolchain` | with `--riscv DIR`: records `DIR`; with a toolchain already found: nothing; else builds GCC 13.1.0 into `tools/riscv` | §4.8 |
| `verilator` | `verif/regress/install-verilator.sh` into `tools/verilator-v5.008` | §4.2 |
| `boost` | nothing if the system has Boost regex; else unpacks the distribution's packages into `tools/boost-local` | §4.3, §4.6 |
| `spike` | `verif/regress/install-spike.sh` into `tools/spike`, with the Boost and include paths it needs; fails if no `spike` binary results | §4.4 |
| `synth` | downloads the pinned OSS CAD Suite and Nangate45 library and checks their sha256 | §4.7 |
| `hook` | adds the line that sources `autoisa_env.sh` to `.venv/bin/activate`, replacing the inline block of earlier versions (kept as `activate.before-autoisa-hook`) | §4.5 |

`--check` also checks the host commands every run needs (`make`, `g++`, `cc`, `git`, `python3`,
`dtc`), and prints the resulting `NUM_JOBS` and `RISCV`.

### 4.1 Python venv

```bash
python3 -m venv .venv
.venv/bin/pip install -r verif/sim/dv/requirements.txt
```

Debian/Ubuntu need the `python3-venv` package for `python3 -m venv`.

### 4.2 Verilator 5.008 (a long build; not timed)

```bash
VERILATOR_INSTALL_DIR=$PWD/tools/verilator-v5.008 NUM_JOBS=8 bash verif/regress/install-verilator.sh
tools/verilator-v5.008/bin/verilator --version      # Verilator 5.008 ...
```

This clones Verilator into `tools/verilator-v5.008/build-v5.008`, checks out `v5.008`, applies
`verif/regress/verilator-v5.patch`, builds, runs Verilator's own tests (failures are accepted)
and installs. It needs `autoconf`, `flex`, `bison`, `help2man`, `perl`, `g++` and the
`FlexLexer.h` header (`libfl-dev`).

### 4.3 Boost, without root

Spike needs Boost regex. A system Boost (§4.6) is used as it is. Otherwise, on Debian/Ubuntu,
the `boost` step downloads the distribution's packages with `apt-get download` and unpacks
them with `dpkg -x`; neither needs root. By hand:

```bash
V=$(apt-cache depends libboost-regex-dev | sed -n 's/.*Depends: libboost-regex\([0-9.]*\)-dev.*/\1/p')
mkdir -p /tmp/boost-debs && cd /tmp/boost-debs
apt-get download libboost$V-dev libboost-regex$V-dev libboost-system$V-dev \
    $(apt-cache depends libboost-regex$V-dev libboost-system$V-dev | sed -n 's/^ *Depends: \(libboost[^ <>]*\)$/\1/p' | sort -u)
for d in *.deb; do dpkg -x "$d" "$OLDPWD/tools/boost-local"; done
cd -
```

`V` is 1.83 on Ubuntu 24.04. The runtime libraries land in `tools/boost-local/usr/lib/<multiarch>/`
(`x86_64-linux-gnu`, `aarch64-linux-gnu`, ...), which `autoisa_env.sh` finds and puts on
`LD_LIBRARY_PATH`.

### 4.4 Spike (about 11 min with 8 jobs)

```bash
B=$PWD/tools/boost-local/usr
BL=$(dirname $(ls $B/lib/*/libboost_regex.so))          # tools/boost-local's library directory
VLT=$PWD/tools/verilator-v5.008/share/verilator/include/vltstd
NUM_JOBS=8 SPIKE_INSTALL_DIR=$PWD/tools/spike BOOST_INSTALL_DIR=$B BOOST_LIBDIR=$BL \
CMAKE_POLICY_VERSION_MINIMUM=3.5 CPLUS_INCLUDE_PATH=$B/include:$VLT C_INCLUDE_PATH=$VLT \
LIBRARY_PATH=$BL LD_LIBRARY_PATH=$BL \
bash verif/regress/install-spike.sh
ls -l tools/spike/bin/spike        # must exist -- see the note below
```

With a system Boost, leave out `BOOST_INSTALL_DIR`, `BOOST_LIBDIR`, `LIBRARY_PATH`,
`LD_LIBRARY_PATH` and `$B/include`.

- `install-spike.sh` has no `set -e`: it **prints success and exits 0 even when the build
  failed**. Always check that `tools/spike/bin/spike` exists (the `spike` step does).
- It builds in `verif/core-v-verif/vendor/riscv/riscv-isa-sim/build` and does not configure
  again when that directory has a `config.log`: a build directory configured for another prefix
  would install there. The `spike` step removes such a directory first.
- `CMAKE_POLICY_VERSION_MINIMUM=3.5` lets CMake 4 build the bundled yaml-cpp. Configure needs
  `dtc` (`device-tree-compiler`).
- The Spike on the machine where this was verified was built with the system Verilator's
  `vltstd` headers (`/usr/share/verilator/include/vltstd`); the `spike` step uses Verilator
  5.008's copy of the same standard DPI headers.

### 4.5 Tool variables on venv activation

The `hook` step adds these two lines to the end of `.venv/bin/activate` (the path is this
clone's):

```bash
# ---- CVA6 / AutoISA Direct-CI tool environment (verif/regress/autoisa_setup.sh hook) ----
. "/path/to/cva6_UROP/verif/regress/autoisa_env.sh"
```

The venv is not in git, so after recreating it, run `bash verif/regress/autoisa_setup.sh hook`
again. Earlier versions of this document had a 30-line block appended there instead, with
one machine's paths in it. The `hook` step replaces that block, from its
`# ---- CVA6 / AutoISA Direct-CI tool environment` line to the end of the file.

### 4.6 Optional: system Boost instead of §4.3 (needs root)

```bash
sudo apt install libboost-regex-dev libboost-system-dev     # Fedora/RHEL: sudo dnf install boost-devel
```

With this, §4.3 and the `BOOST_*` / `tools/boost-local` settings are unnecessary; the `boost`
step finds it and does nothing.

### 4.7 Synthesis tools for the timing flow (no root)

`pd/cdfg_timing/cdfg_timing.py` uses these (see `pd/cdfg_timing/README.md`), and so does stage
`[6/6]` of the regression command, the CDFG timing check. Without them that stage fails.
`bash verif/regress/autoisa_setup.sh synth` does the following:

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

The pinned suite is the Linux x86_64 build. On another architecture, install Yosys with the
[yosys-slang](https://github.com/povik/yosys-slang) plugin and set `YOSYS` to its `yosys`, in
the environment or in `tools/env.local`. Only the pinned Yosys has been tried.

**Do not put `tools/oss-cad-suite/bin` on `PATH`, and do not source its `environment`
script.** The suite ships its own Verilator, and `cva6.py` accepts only 5.008. The timing
script calls Yosys by its full path (`YOSYS`).

The Nangate45 library comes with its own licence terms, given in the file header; it is not
committed.

### 4.8 RISC-V toolchain

The committed results were made with GCC 13.1.0 for `riscv-none-elf`, built by the in-tree
`util/toolchain-builder` with its default configuration, `gcc-13.1.0-baremetal` (binutils
2.40, newlib 4.3.0). The `toolchain` step builds that toolchain into `tools/riscv`:

```bash
bash util/toolchain-builder/get-toolchain.sh gcc-13.1.0-baremetal          # sources into util/toolchain-builder/src
NUM_JOBS=8 bash util/toolchain-builder/build-toolchain.sh gcc-13.1.0-baremetal $PWD/tools/riscv
```

It needs the packages of `util/toolchain-builder/README.md` (`libgmp-dev`, `libmpfr-dev`,
`libmpc-dev`, `texinfo`, ...).

To use a toolchain built elsewhere, or a prebuilt bare-metal RISC-V GCC, pass its directory
(the one that holds `bin/`): `bash verif/regress/autoisa_setup.sh --riscv /path/to/toolchain`.
Exporting `RISCV` works as well. `CV_SW_PREFIX` follows its tool names (`riscv-none-elf-`,
`riscv64-unknown-elf-`, ...). With another GCC version, `--check` warns that the C tests'
CSVs may differ (§2).

## 5. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `autoisa_env.sh: not found: ...` when the venv is activated or a script starts | A tool is not installed, or not where the environment looks | `bash verif/regress/autoisa_setup.sh --check` names each missing piece and the step or variable that provides it |
| `Error: no RISC-V toolchain (RISCV is not set)` | No `RISCV`, no `tools/env.local`, no `tools/riscv`, no `riscv*-elf-gcc` on `PATH` | `bash verif/regress/autoisa_setup.sh --riscv DIR` for a toolchain you have, or `... toolchain` to build one (§4.8) |
| `--check`: `hook OLD` | The venv's `activate` still has the inline block of earlier versions of this document | `bash verif/regress/autoisa_setup.sh hook` replaces it; the old file is kept as `activate.before-autoisa-hook` |
| `--check`: `not GCC 13.1.0` | `RISCV` names another GCC | Tests pass or fail the same, but the C tests' cycle counts, and so `results/autoisa_direct_ci/*.csv`, can differ: use GCC 13.1.0 (§4.8) to reproduce the committed results |
| A tool installed in another clone is used | `AUTOISA_ENV_ROOT` is exported from a shell where another clone's environment is loaded | `deactivate` there first, or open a new shell |
| `No rule to make target '/home/tt/cva6_UROP/.../cdfg_tb_main.cpp'` | Building in a stale `verif/tb/cvxif_cdfg/obj_dir` from another machine | Delete that directory; `run.sh` builds in `tools/cdfg_tb_obj` |
| Full-core tests all print `(no marker)` within a second, then `FileNotFoundError ... .log.iss` | `cva6.py` aborted before simulating; `autoisa_direct_ci.sh` hides its output | Run one `cva6.py` command by hand (see `AUTOISA_DIRECT_CI_DESIGN.md` §9) to see the real error; usually one of the next three rows |
| One full-core test prints `(no marker)`, and its `verif/sim/out_autoisa_direct_ci/veri-testharness_sim/<test>.cv32a65x.log.iss` has `CVXIF ISSUE VIOLATION: instr ... accepted with register_read=..., rs_valid=...` | The coprocessor accepted an instruction before every register it reads was valid (Phase 2 step 12b checker, `core/cvxif_example/cvxif_issue_checker.sv`) | A real coprocessor fault: look at the issue guard of the path that decoded `instr` (`instr_decoder.sv` or the CDFG path in `cvxif_example_coprocessor.sv`); do not remove the define |
| `Please set the environment variable RISCV_CC` | Toolchain prefix not detected | `autoisa_env.sh` derives `CV_SW_PREFIX` from `$RISCV/bin/riscv*-gcc`; set it by hand (e.g. `export CV_SW_PREFIX=riscv-none-elf-`) if `RISCV` holds several |
| `You are currently using version - unknown - of Spike` | Spike missing from `SPIKE_INSTALL_DIR` (default `tools/spike`), or it cannot load its Boost libraries | `bash verif/regress/autoisa_setup.sh spike` (§4.4); `--check` shows `spike BROKEN` when `spike -v` fails |
| `You are currently using version 5.020 of Verilator, should be: 5.008` | A system Verilator picked up: the environment is not loaded, or Verilator 5.008 is not installed | `source .venv/bin/activate`; `bash verif/regress/autoisa_setup.sh verilator` (§4.2) |
| Spike `configure`: `could not detect the boost libraries` | Boost not installed | `bash verif/regress/autoisa_setup.sh boost` (§4.3) or §4.6 |
| Spike `configure`: `device-tree-compiler not found` | `dtc` missing | install `device-tree-compiler` (apt) or `dtc` (dnf) |
| Spike build: `Compatibility with CMake < 3.5 has been removed` (yaml-cpp) | CMake 4 rejects the old yaml-cpp project | `CMAKE_POLICY_VERSION_MINIMUM=3.5` |
| Spike build: `svdpi.h` / `vpi_user.h: No such file` | DPI headers not on the include path | add Verilator's `include/vltstd` to `CPLUS_INCLUDE_PATH` and `C_INCLUDE_PATH` |
| Stage `[3/6]` or `[5/6]`: `FAILED: cannot list the providers` | `util/gen_cdfg_cfg.py --providers` failed: no PyYAML (venv not active) or an invalid table (its error is printed above the line) | Activate the venv; fix the table (`python3 util/gen_cdfg_cfg.py --check` shows the error) |
| Verilator: `Cannot find include file: cdfg_prov_binds.svh` | Verilator 5.008 does not look next to the including file; a testbench build without the include path | Add `-I verif/tb/cvxif_cdfg` (`Flist.cdfg` carries `+incdir+verif/tb/cvxif_cdfg`; the contract and equivalence scripts pass `-I`) |
| Stage `[4/6]`: `needs one line '// BEGIN CDFG providers: ...' and after it one line '// END CDFG providers'` | A file list lost or doubled a marker line of its generated provider block | Restore the two marker lines (`#` instead of `//` in `Flist.cdfg`), then `python3 util/gen_cdfg_cfg.py` |
| Verilator: `Unknown verilator comment` | An SV comment line starts with the word `verilator` (parsed as a directive) | Reword the comment |
| Yosys sits at `Executing ABC pass` for many minutes on a multiplier | SAT sweeping (`&fraig`, `scorr`) in ABC's default script does not finish on large multipliers with Kogge-Stone adders | Use `synth -noabc` and the `ABC_SCRIPT` recipe in `pd/cdfg_timing/cdfg_timing.py`, as that script does |
| Stage `[6/6]`: `FAILED: the timing flow did not run`, with `Yosys ... not found` or `liberty ... not found` | The synthesis tools are not installed | `bash verif/regress/autoisa_setup.sh synth` (§4.7), or point `YOSYS` / `LIBERTY` at other copies |
| `You are currently using version 5.055 of Verilator` after installing the synthesis tools | `tools/oss-cad-suite/bin` was put on `PATH` | Remove it from `PATH` (§4.7) |
