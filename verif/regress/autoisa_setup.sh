#!/usr/bin/env bash
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_setup.sh -- install, or check, the tools the AutoISA Direct-CI flows
# need, on a Linux machine, without root.
#
#   bash verif/regress/autoisa_setup.sh --check         # what is there, what is missing
#   bash verif/regress/autoisa_setup.sh                 # install everything missing
#   bash verif/regress/autoisa_setup.sh STEP...         # only these steps
#   bash verif/regress/autoisa_setup.sh --riscv DIR     # use the RISC-V GCC in DIR
#                                                       # instead of building one
#
# Steps, in this order:
#   submodules  initialise the git submodules that are not (Spike's source is in
#               verif/core-v-verif)
#   venv        .venv (or AUTOISA_VENV) with verif/sim/dv/requirements.txt
#   toolchain   RISC-V GCC 13.1.0 (riscv-none-elf) built by util/toolchain-builder
#               into tools/riscv; or, with --riscv DIR, DIR recorded in
#               tools/env.local; or any toolchain RISCV already names
#   verilator   Verilator 5.008 into tools/verilator-v5.008 (install-verilator.sh)
#   boost       Boost regex/system for Spike: the system's, or else Debian/Ubuntu
#               packages unpacked into tools/boost-local
#   spike       Spike into tools/spike (install-spike.sh)
#   synth       Yosys with the slang plugin (OSS CAD Suite, linux x86_64) and the
#               Nangate45 library, for the timing stage
#   hook        one line in the venv's activate that sources
#               verif/regress/autoisa_env.sh
#
# A step whose tool is already there does nothing, so the script can be run
# again at any time. A missing host package is named (apt and dnf), never
# installed: nothing here runs sudo. Where tools go and what overrides them:
# AUTOISA_TOOLS_DIR, RISCV, VERILATOR_INSTALL_DIR, SPIKE_INSTALL_DIR, YOSYS,
# LIBERTY, NUM_JOBS (verif/regress/autoisa_env.sh, AUTOISA_DIRECT_CI_SETUP.md).
#
# Exit status: 0 if every step asked for is in place (--check: every step).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"

ALL_STEPS="submodules venv toolchain verilator boost spike synth hook"
TOOLCHAIN_CONFIG=gcc-13.1.0-baremetal
OSS_CAD_DATE=2026-12-09
OSS_CAD_TGZ=oss-cad-suite-linux-x64-${OSS_CAD_DATE//-/}.tgz
OSS_CAD_SHA256=47d45d058469b7b6b7ca0cdbaa2c9c8ce4f381b3b08271f6b2df91c77ec8b964
NANGATE_URL=https://raw.githubusercontent.com/The-OpenROAD-Project/OpenROAD-flow-scripts/6c6fc7e21b2d0b5b88b1a52d0a5860ea4d88e9e5/flow/platforms/nangate45/lib/NangateOpenCellLibrary_typical.lib
NANGATE_SHA256=8d540a4d4cf6d09d27c87ad067857a9c0c2eeb023ab7a56e058cd3113db4e9b1

usage() { sed -n '5,34p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

CHECK=0 RISCV_DIR="" STEPS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    --riscv) [ $# -ge 2 ] || { echo "--riscv needs a directory" >&2; exit 2; }
             RISCV_DIR="$(cd "$2" 2>/dev/null && pwd)" || { echo "--riscv: no directory $2" >&2; exit 2; }
             shift ;;
    --jobs)  [ $# -ge 2 ] || { echo "--jobs needs a number" >&2; exit 2; }
             export NUM_JOBS="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "unknown option $1 (see --help)" >&2; exit 2 ;;
    *) case " $ALL_STEPS " in
         *" $1 "*) STEPS="$STEPS $1" ;;
         *) echo "unknown step $1; steps: $ALL_STEPS" >&2; exit 2 ;;
       esac ;;
  esac
  shift
done
[ -n "$STEPS" ] || STEPS="$ALL_STEPS"
[ -z "$RISCV_DIR" ] || case " $STEPS " in *" toolchain "*) ;; *) STEPS="$STEPS toolchain" ;; esac

# The values the flows will use: the same file, so the same answers.
load_env() {
  if declare -F autoisa_env_off >/dev/null; then autoisa_env_off; fi
  unset AUTOISA_ENV_ROOT
  # shellcheck source=verif/regress/autoisa_env.sh
  . "$REPO/verif/regress/autoisa_env.sh" 2>/dev/null
  TOOLS="${AUTOISA_TOOLS_DIR:-$REPO/tools}"
  VENV="${AUTOISA_VENV:-$REPO/.venv}"
}
load_env

say()  { printf '  %-11s %-8s %s\n' "$1" "$2" "$3"; }
note() { printf '  %-11s %-8s %s\n' "" "" "$1"; }

# need STEP cmd... : name the missing host commands with the packages that give them.
declare -A APT=( [git]=git [python3]=python3 [make]=make [gcc]=gcc [g++]=g++ [cc]=gcc
  [autoconf]=autoconf [automake]=automake [flex]=flex [bison]=bison [help2man]=help2man
  [perl]=perl [makeinfo]=texinfo [gawk]=gawk [libtool]=libtool [bc]=bc [curl]=curl
  [tar]=tar [sha256sum]=coreutils [dtc]=device-tree-compiler [cmake]=cmake )
declare -A DNF=( [g++]=gcc-c++ [cc]=gcc [makeinfo]=texinfo [dtc]=dtc [sha256sum]=coreutils )
need() {
  local step="$1" c miss="" apt="" dnf=""; shift
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 && continue
    miss="$miss $c"; apt="$apt ${APT[$c]:-$c}"; dnf="$dnf ${DNF[$c]:-${APT[$c]:-$c}}"
  done
  [ -z "$miss" ] && return 0
  say "$step" MISSING "host commands:$miss"
  note "Debian/Ubuntu: sudo apt-get install$apt"
  note "Fedora/RHEL:   sudo dnf install$dnf"
  return 1
}
# need_header STEP header apt-pkg dnf-pkg...
need_header() {
  local step="$1" h="$2" apt="$3" dnf="$4"
  echo "#include <$h>" | ${CXX:-g++} -x c++ -E - >/dev/null 2>&1 && return 0
  say "$step" MISSING "header <$h>"
  note "Debian/Ubuntu: sudo apt-get install $apt"
  note "Fedora/RHEL:   sudo dnf install $dnf"
  return 1
}

# ---------------------------------------------------------------- submodules
uninit_submodules() { git -C "$REPO" submodule status 2>/dev/null | awk '/^-/ {print $2}'; }
check_submodules() {
  local u; u="$(uninit_submodules)"
  if [ -z "$u" ]; then say submodules ok "all initialised"; return 0; fi
  say submodules MISSING "not initialised: $(echo $u)"; return 1
}
install_submodules() {
  local u; u="$(uninit_submodules)"
  [ -n "$u" ] || return 0
  need submodules git || return 1
  # Only the ones not initialised: a submodule already checked out is left as it is.
  # shellcheck disable=SC2086
  git -C "$REPO" submodule update --init --recursive -- $u
}

# ---------------------------------------------------------------------- venv
check_venv() {
  local v
  if ! v="$("$VENV/bin/python3" -c 'import sys, yaml; print("Python %d.%d.%d, PyYAML %s" % (sys.version_info[:3] + (yaml.__version__,)))' 2>/dev/null)"; then
    say venv MISSING "${VENV#$REPO/}: no venv with PyYAML"; return 1
  fi
  say venv ok "${VENV#$REPO/} ($v)"
}
install_venv() {
  need venv python3 || return 1
  [ -f "$REPO/verif/sim/dv/requirements.txt" ] || {
    say venv MISSING "verif/sim/dv/requirements.txt is in the verif/sim/dv submodule: run the submodules step"; return 1; }
  if [ ! -x "$VENV/bin/python3" ]; then
    python3 -m venv "$VENV" || {
      note "python3 -m venv failed; Debian/Ubuntu need the python3-venv package"; return 1; }
  fi
  "$VENV/bin/python3" -m pip install -r "$REPO/verif/sim/dv/requirements.txt"
}

# ----------------------------------------------------------------- toolchain
check_toolchain() {
  local gcc v
  if [ -z "${RISCV-}" ]; then
    say toolchain MISSING "no RISC-V GCC: not in RISCV, tools/env.local, ${TOOLS#$REPO/}/riscv or on PATH"; return 1
  fi
  gcc="$RISCV/bin/${CV_SW_PREFIX-}gcc"
  if ! v="$("$gcc" --version 2>/dev/null | head -1)"; then
    say toolchain MISSING "RISCV=$RISCV has no ${CV_SW_PREFIX-riscv*-}gcc"; return 1
  fi
  say toolchain ok "$RISCV ($v)"
  case "$v" in
    *" 13.1.0"*) ;;
    *) note "not GCC 13.1.0: tests pass or fail the same, but the C tests' cycle counts,"
       note "and so results/autoisa_direct_ci/*.csv, may differ from the committed ones" ;;
  esac
}
write_env_local() {  # write_env_local VAR VALUE: VAR="${VAR:-VALUE}" in tools/env.local
  local f="$REPO/tools/env.local" line="$1=\"\${$1:-$2}\""
  mkdir -p "$REPO/tools"
  if [ ! -f "$f" ]; then
    { echo "# tools/env.local -- this checkout's own tool choices (git-ignored), read by"
      echo "# verif/regress/autoisa_env.sh. Each line keeps a value set in the environment."
    } > "$f"
  fi
  grep -v "^$1=" "$f" > "$f.tmp"; echo "$line" >> "$f.tmp"; mv "$f.tmp" "$f"
  echo "  wrote $line to tools/env.local"
}
install_toolchain() {
  if [ -n "$RISCV_DIR" ]; then
    ls "$RISCV_DIR"/bin/riscv*-gcc >/dev/null 2>&1 || {
      say toolchain MISSING "--riscv $RISCV_DIR: no bin/riscv*-gcc there"; return 1; }
    write_env_local RISCV "$RISCV_DIR"
    return 0
  fi
  [ -z "${RISCV-}" ] || return 0
  need toolchain git make gcc g++ autoconf automake flex bison makeinfo gawk bc curl || return 1
  need_header toolchain gmp.h libgmp-dev gmp-devel || return 1
  need_header toolchain mpfr.h libmpfr-dev mpfr-devel || return 1
  need_header toolchain mpc.h libmpc-dev libmpc-devel || return 1
  need_header toolchain zlib.h zlib1g-dev zlib-devel || return 1
  echo "  building $TOOLCHAIN_CONFIG into $TOOLS/riscv (sources in util/toolchain-builder/src; a long build)"
  ( cd "$REPO/util/toolchain-builder" \
    && bash get-toolchain.sh "$TOOLCHAIN_CONFIG" \
    && NUM_JOBS="$NUM_JOBS" bash build-toolchain.sh "$TOOLCHAIN_CONFIG" "$TOOLS/riscv" )
}

# ----------------------------------------------------------------- verilator
check_verilator() {
  local v
  v="$("$VERILATOR_INSTALL_DIR/bin/verilator" --version 2>/dev/null)" || {
    say verilator MISSING "no $VERILATOR_INSTALL_DIR/bin/verilator"; return 1; }
  case "$v" in
    "Verilator 5.008 "*) say verilator ok "${VERILATOR_INSTALL_DIR#$REPO/} ($v)" ;;
    *) say verilator WRONG "${VERILATOR_INSTALL_DIR#$REPO/} is $v; cva6.py accepts only 5.008"; return 1 ;;
  esac
}
install_verilator() {
  [ ! -x "$VERILATOR_INSTALL_DIR/bin/verilator" ] || return 0
  need verilator git make g++ autoconf flex bison help2man perl python3 || return 1
  need_header verilator FlexLexer.h libfl-dev flex-devel || return 1
  VERILATOR_INSTALL_DIR="$VERILATOR_INSTALL_DIR" NUM_JOBS="$NUM_JOBS" \
    bash "$REPO/verif/regress/install-verilator.sh"
}

# --------------------------------------------------------------------- boost
local_boost_libdir() {
  local g
  for g in "$TOOLS"/boost-local/usr/lib/*/libboost_regex.so "$TOOLS"/boost-local/usr/lib/libboost_regex.so; do
    if [ -e "$g" ]; then echo "${g%/*}"; return 0; fi
  done
  return 1
}
system_boost() {
  echo '#include <boost/regex.hpp>' | ${CXX:-g++} -x c++ -E - >/dev/null 2>&1 \
    && { ldconfig -p 2>/dev/null | grep -q 'libboost_regex\.so '; }
}
check_boost() {
  local d
  if d="$(local_boost_libdir)"; then say boost ok "${TOOLS#$REPO/}/boost-local (${d#$TOOLS/boost-local/})"; return 0; fi
  if system_boost; then say boost ok "system Boost"; return 0; fi
  say boost MISSING "no Boost regex for Spike (system or ${TOOLS#$REPO/}/boost-local)"; return 1
}
install_boost() {
  local_boost_libdir >/dev/null && return 0
  system_boost && return 0
  if ! command -v apt-get >/dev/null || ! command -v apt-cache >/dev/null || ! command -v dpkg >/dev/null; then
    say boost MISSING "no apt-get/dpkg to unpack Boost without root; install the Boost"
    note "regex and system development packages (Fedora/RHEL: sudo dnf install boost-devel)"
    return 1
  fi
  # The distribution's Boost version, from what libboost-regex-dev depends on.
  local ver p d pkgs="" tmp
  ver="$(apt-cache depends libboost-regex-dev 2>/dev/null \
         | sed -n 's/.*Depends: libboost-regex\([0-9.]*\)-dev.*/\1/p' | head -1)"
  [ -n "$ver" ] || { say boost MISSING "apt-cache knows no libboost-regex-dev (apt-get update?)"; return 1; }
  for p in libboost$ver-dev libboost-regex$ver-dev libboost-system$ver-dev; do
    apt-cache show "$p" >/dev/null 2>&1 || continue
    pkgs="$pkgs $p"
    # and its own Boost libraries (libboost-regex1.83.0, ...)
    for d in $(apt-cache depends "$p" 2>/dev/null | sed -n 's/^ *\(Pre\)\{0,1\}Depends: \(libboost[^ <>]*\)$/\2/p'); do
      case " $pkgs " in *" $d "*) ;; *) pkgs="$pkgs $d" ;; esac
    done
  done
  echo "  Boost $ver without root: apt-get download$pkgs"
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2086
  ( cd "$tmp" && apt-get download $pkgs ) || { rm -rf "$tmp"; return 1; }
  mkdir -p "$TOOLS/boost-local"
  for p in "$tmp"/*.deb; do dpkg -x "$p" "$TOOLS/boost-local" || { rm -rf "$tmp"; return 1; }; done
  rm -rf "$tmp"
  local_boost_libdir >/dev/null || { say boost MISSING "unpacked, but no libboost_regex.so in ${TOOLS#$REPO/}/boost-local"; return 1; }
}

# --------------------------------------------------------------------- spike
SPIKE_SRC="${SPIKE_SRC_DIR:-$REPO/verif/core-v-verif/vendor/riscv/riscv-isa-sim}"
check_spike() {
  local v
  v="$("$SPIKE_INSTALL_DIR/bin/spike" -v 2>&1 | head -1)" && [ -n "$v" ] || {
    if [ -e "$SPIKE_INSTALL_DIR/bin/spike" ]; then
      say spike BROKEN "$SPIKE_INSTALL_DIR/bin/spike -v fails: $v (Boost libraries?)"
    else
      say spike MISSING "no $SPIKE_INSTALL_DIR/bin/spike"
    fi
    return 1; }
  say spike ok "${SPIKE_INSTALL_DIR#$REPO/} ($v)"
}
install_spike() {
  [ ! -e "$SPIKE_INSTALL_DIR/bin/spike" ] || return 0
  need spike make gcc g++ cmake dtc || return 1
  [ -f "$SPIKE_SRC/configure" ] || { say spike MISSING "no Spike source in ${SPIKE_SRC#$REPO/}: run the submodules step"; return 1; }
  [ -d "$VERILATOR_INSTALL_DIR/share/verilator/include/vltstd" ] || {
    say spike MISSING "Spike's build needs Verilator's DPI headers: run the verilator step first"; return 1; }
  # A build directory configured for another prefix would install there:
  # install-spike.sh does not configure again when config.log exists.
  if [ -f "$SPIKE_SRC/build/config.log" ] && ! grep -q -- "--prefix=$SPIKE_INSTALL_DIR\\b" "$SPIKE_SRC/build/config.log"; then
    echo "  removing ${SPIKE_SRC#$REPO/}/build (configured for another prefix)"
    rm -rf "$SPIKE_SRC/build"
  fi
  local vlt="$VERILATOR_INSTALL_DIR/share/verilator/include/vltstd" b bl
  if bl="$(local_boost_libdir)"; then
    b="$TOOLS/boost-local/usr"
    env NUM_JOBS="$NUM_JOBS" SPIKE_INSTALL_DIR="$SPIKE_INSTALL_DIR" SPIKE_SRC_DIR="$SPIKE_SRC" \
        BOOST_INSTALL_DIR="$b" BOOST_LIBDIR="$bl" CMAKE_POLICY_VERSION_MINIMUM=3.5 \
        CPLUS_INCLUDE_PATH="$b/include:$vlt" C_INCLUDE_PATH="$vlt" \
        LIBRARY_PATH="$bl" LD_LIBRARY_PATH="$bl" \
        bash "$REPO/verif/regress/install-spike.sh"
  else
    env NUM_JOBS="$NUM_JOBS" SPIKE_INSTALL_DIR="$SPIKE_INSTALL_DIR" SPIKE_SRC_DIR="$SPIKE_SRC" \
        CMAKE_POLICY_VERSION_MINIMUM=3.5 CPLUS_INCLUDE_PATH="$vlt" C_INCLUDE_PATH="$vlt" \
        bash "$REPO/verif/regress/install-spike.sh"
  fi
  # install-spike.sh exits 0 even when the build failed.
  [ -e "$SPIKE_INSTALL_DIR/bin/spike" ] || { say spike FAILED "the build did not produce $SPIKE_INSTALL_DIR/bin/spike; see its output above"; return 1; }
}

# --------------------------------------------------------------------- synth
check_synth() {
  local rc=0 v
  if v="$("$YOSYS" -V 2>/dev/null | head -1)" && [ -n "$v" ]; then
    say yosys ok "${YOSYS#$REPO/} ($v)"
  else
    say yosys MISSING "no $YOSYS"; rc=1
  fi
  if [ -f "$LIBERTY" ]; then
    if [ "$LIBERTY" = "$TOOLS/nangate45/NangateOpenCellLibrary_typical.lib" ] \
       && ! echo "$NANGATE_SHA256  $LIBERTY" | sha256sum -c --status 2>/dev/null; then
      say nangate45 WRONG "${LIBERTY#$REPO/}: not the pinned file (sha256)"; rc=1
    else
      say nangate45 ok "${LIBERTY#$REPO/}"
    fi
  else
    say nangate45 MISSING "no $LIBERTY"; rc=1
  fi
  return $rc
}
install_synth() {
  need synth curl tar sha256sum || return 1
  if [ ! -x "$YOSYS" ]; then
    if [ "$YOSYS" != "$TOOLS/oss-cad-suite/bin/yosys" ]; then
      say yosys MISSING "YOSYS=$YOSYS does not exist; unset YOSYS to install the pinned one"; return 1
    fi
    case "$(uname -s)-$(uname -m)" in
      Linux-x86_64) ;;
      *) say yosys MISSING "the pinned OSS CAD Suite is for Linux x86_64 only; on $(uname -s)-$(uname -m)"
         note "install Yosys with the yosys-slang plugin and set YOSYS to its yosys"
         return 1 ;;
    esac
    mkdir -p "$TOOLS"
    ( cd "$TOOLS" \
      && curl -fL -o "$OSS_CAD_TGZ" "https://github.com/YosysHQ/oss-cad-suite-build/releases/download/$OSS_CAD_DATE/$OSS_CAD_TGZ" \
      && echo "$OSS_CAD_SHA256  $OSS_CAD_TGZ" | sha256sum -c \
      && tar xzf "$OSS_CAD_TGZ" && rm -f "$OSS_CAD_TGZ" ) || { rm -f "$TOOLS/$OSS_CAD_TGZ"; return 1; }
  fi
  if [ ! -f "$LIBERTY" ]; then
    if [ "$LIBERTY" != "$TOOLS/nangate45/NangateOpenCellLibrary_typical.lib" ]; then
      say nangate45 MISSING "LIBERTY=$LIBERTY does not exist; unset LIBERTY to download the pinned one"; return 1
    fi
    mkdir -p "$TOOLS/nangate45"
    ( curl -fL -o "$LIBERTY.part" "$NANGATE_URL" \
      && echo "$NANGATE_SHA256  $LIBERTY.part" | sha256sum -c \
      && mv "$LIBERTY.part" "$LIBERTY" ) || { rm -f "$LIBERTY.part"; return 1; }
  fi
}

# ---------------------------------------------------------------------- hook
HOOK_MARK="# ---- CVA6 / AutoISA Direct-CI tool environment"
check_hook() {
  if [ ! -f "$VENV/bin/activate" ]; then say hook MISSING "no venv yet"; return 1; fi
  if grep -qF "verif/regress/autoisa_env.sh" "$VENV/bin/activate"; then
    say hook ok "${VENV#$REPO/}/bin/activate sources verif/regress/autoisa_env.sh"; return 0
  fi
  if grep -qF "$HOOK_MARK" "$VENV/bin/activate"; then
    say hook OLD "${VENV#$REPO/}/bin/activate has the earlier inline block; the hook step replaces it"
  else
    say hook MISSING "${VENV#$REPO/}/bin/activate does not load the tool environment"
  fi
  note "(without it: source verif/regress/autoisa_env.sh)"
  return 1
}
install_hook() {
  local a="$VENV/bin/activate"
  [ -f "$a" ] || { say hook MISSING "no $a: run the venv step"; return 1; }
  grep -qF "verif/regress/autoisa_env.sh" "$a" && return 0
  cp -p "$a" "$a.before-autoisa-hook"
  # Drop an earlier block (from its marker line to the end), then add the hook.
  sed -i "/^$(printf '%s' "$HOOK_MARK" | sed 's/[\/.*^$[]/\\&/g')/,\$d" "$a"
  { echo "$HOOK_MARK (verif/regress/autoisa_setup.sh hook) ----"
    echo ". \"$REPO/verif/regress/autoisa_env.sh\""
  } >> "$a"
  echo "  ${a#$REPO/}: hook added (previous file kept as activate.before-autoisa-hook)"
}

# ---------------------------------------------------------------------- main
check_host() {
  # What every run needs besides the steps' tools: the core's Verilator build,
  # cva6.py, and the host C compiler that stage 4 uses for the generated C reference.
  local rc=0
  need host make g++ cc git python3 dtc || rc=1
  [ $rc -ne 0 ] || say host ok "make, g++, cc, git, python3, dtc"
  return $rc
}

run_step() {  # run_step STEP: check; when not --check and missing, install and check again
  local s="$1"
  load_env
  if [ $CHECK -eq 1 ]; then "check_$s"; return; fi
  if [ "$s" = toolchain ] && [ -n "$RISCV_DIR" ]; then
    install_toolchain || return 1
    load_env
    if [ "${RISCV-}" != "$RISCV_DIR" ]; then
      note "RISCV=${RISCV-} is set in the environment, and wins over tools/env.local"
    fi
    check_toolchain; return
  fi
  if "check_$s" >/dev/null 2>&1; then "check_$s"; return 0; fi
  echo "--- $s ---"
  "install_$s" || { "check_$s"; return 1; }
  load_env
  "check_$s"
}

echo "AutoISA Direct-CI tools (repository $REPO, tools in ${TOOLS})"
rc=0 failed=""
check_host || rc=1
for s in $ALL_STEPS; do
  case " $STEPS " in *" $s "*) ;; *) continue ;; esac
  if ! run_step "$s"; then rc=1; failed="$failed $s"; fi
done
load_env
echo "  NUM_JOBS=$NUM_JOBS${RISCV:+ RISCV=$RISCV}"
if [ $rc -eq 0 ]; then
  if [ $CHECK -eq 1 ]; then echo "all in place."; else echo "done."; fi
  echo "Next: source ${VENV#$REPO/}/bin/activate (or verif/regress/autoisa_env.sh), then"
  echo "      bash verif/regress/run_autoisa_direct_ci_all.sh"
else
  if [ -n "$failed" ]; then
    if [ $CHECK -eq 1 ]; then
      echo "missing:$failed -- install with: bash verif/regress/autoisa_setup.sh$failed"
    else
      echo "not done:$failed (see above)"
    fi
  else
    echo "host commands missing (see above)."
  fi
fi
exit $rc
