# AutoISA Direct-CI — Local Environment Setup

> How the tool environment for the Direct-CI work is set up on this machine, and how to
> rebuild it. Used by [`AUTOISA_DIRECT_CI_RESULTS.md`](./AUTOISA_DIRECT_CI_RESULTS.md) (Phase 1)
> and [`AUTOISA_DIRECT_CI_PHASE2_PLAN.md`](./AUTOISA_DIRECT_CI_PHASE2_PLAN.md) (Phase 2).
> Last verified 2026-11-12.

## 1. Daily use

```bash
source /home/user/cva6_UROP/.venv/bin/activate
bash verif/regress/run_autoisa_direct_ci_all.sh     # ~2.5 min (rebuilds the core model when RTL changed)
deactivate                                          # restores the previous environment
```

Activating the venv is all that is needed: it selects the venv Python and also exports the
tool variables in §3. Nothing here needs `sudo`.

Expected output of the one command:

| Stage | Pass marker |
|---|---|
| `[1/5]` engine unit testbench | `[cdfg_tb] SUMMARY: 332 checks passed, 0 FAILED` |
| `[2/5]` full core (cv32a65x) + CSV reports | five `SUCCESS` lines: `cvxif_mac`, `cvxif_delay`, `cvxif_cdfg_demo`, `autoisa_direct_ci_correctness`, `autoisa_direct_ci_overlap` |
| `[3/5]` provider contract self-test (Phase 2) | `PASS (cdfg_prov_ref, 20000 cycles, rules C1-C6 clean)`, eight `mutation N  caught by Cx  ok`, `PASS (cdfg_prov_delay, 200000 cycles, rules C1-C6 clean)`, `PASS (cdfg_prov_demo, 200000 cycles, rules C1-C6 clean)`, `PASS (cdfg_dispatch, 200000 cycles, rules C1-C6 clean)`, `=== provider contract self-test: PASS ===` |
| `[4/5]` CDFG configuration checks (Phase 2) | `cdfg_cfg_pkg.sv is up to date`, `cdfg_prov_bank.sv is up to date`, `[gen_cdfg_cfg test] 10 passed, 0 failed, 0 skipped`, `[cdfg_cfg_check] PASS: ... 0 failed`, `=== CDFG configuration checks: PASS ===` |
| `[5/5]` engine equivalence (Phase 2) | three `seed N PASS: 300000 cycles, outputs identical, event traces identical`, eleven `mutation ... rejected: ...  ok`, `=== engine equivalence: PASS ===` |
| end | `ALL PHASE-1 VERIFICATION PASSED`, exit status 0 |

Stage 2 rewrites `results/autoisa_direct_ci/*.csv`. They are deterministic, so
`git status --short results/` printing nothing means the run reproduced the committed results.

Stage 4 can also prove that its consistency check rejects wrong tables (seven mutations, about
2 extra minutes; not part of the default run):

```bash
bash verif/regress/autoisa_direct_ci_cfg.sh --mutations
```

Stage 4 needs PyYAML (in the venv) and the RISC-V assembler (`RISCV`).

## 2. What is installed where

| Component | Location | Version | In git? |
|---|---|---|---|
| RISC-V toolchain | `/home/user/cva6toolchain` | `riscv-none-elf-gcc` 13.1.0 | outside the repo |
| Python venv | `.venv/` | Python 3.12, `verif/sim/dv/requirements.txt` | no (`.git/info/exclude`) |
| Verilator | `tools/verilator-v5.008/` | 5.008 (tag `v5.008` + `verif/regress/verilator-v5.patch`) | no (`/tools/` is git-ignored) |
| Spike | `tools/spike/` | 1.1.1-dev `b3149ab0` (vendored `riscv-isa-sim`) | no |
| Boost (for Spike) | `tools/boost-local/` | 1.83, unpacked from Ubuntu `.deb`s | no |
| Unit-TB build dir | `tools/cdfg_tb_obj/` | generated | no |
| Contract self-test build dir | `tools/cdfg_provider_contract_obj/` | generated | no |
| Configuration check build dir | `tools/cdfg_cfg_check_obj/` | generated | no |
| Equivalence build dirs | `tools/cdfg_equiv_obj/`, `tools/cdfg_equiv_obj.mut/` | generated | no |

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
echo ".venv/" >> .git/info/exclude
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

## 5. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `No rule to make target '/home/tt/cva6_UROP/.../cdfg_tb_main.cpp'` | Building in a stale `verif/tb/cvxif_cdfg/obj_dir` from another machine | Delete that directory; `run.sh` builds in `tools/cdfg_tb_obj` |
| Full-core tests all print `(no marker)` within a second, then `FileNotFoundError ... .log.iss` | `cva6.py` aborted before simulating; `autoisa_direct_ci.sh` hides its output | Run one `cva6.py` command by hand (see `AUTOISA_DIRECT_CI_DESIGN.md` §9) to see the real error; usually one of the next three rows |
| `Please set the environment variable RISCV_CC` | Toolchain prefix not detected | `export CV_SW_PREFIX=riscv-none-elf-` (the venv does this) |
| `You are currently using version - unknown - of Spike` | Spike missing from `tools/spike` | §4.4 |
| `You are currently using version 5.020 of Verilator, should be: 5.008` | System Verilator picked up | Activate the venv, or §4.2 |
| Spike `configure`: `could not detect the boost libraries` | Boost not installed | §4.3 or §4.6 |
| Spike build: `Compatibility with CMake < 3.5 has been removed` (yaml-cpp) | CMake 4 rejects the old yaml-cpp project | `CMAKE_POLICY_VERSION_MINIMUM=3.5` |
| Spike build: `svdpi.h` / `vpi_user.h: No such file` | DPI headers not on the include path | add Verilator's `include/vltstd` to `CPLUS_INCLUDE_PATH` and `C_INCLUDE_PATH` |
| Verilator: `Unknown verilator comment` | An SV comment line starts with the word `verilator` (parsed as a directive) | Reword the comment |
