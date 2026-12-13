# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# autoisa_env.sh -- the tool environment of the AutoISA Direct-CI flows.
# Source it from bash; do not run it:
#
#   source .venv/bin/activate              # after "autoisa_setup.sh hook": the venv,
#                                          # which then sources this file
#   source verif/regress/autoisa_env.sh    # the same without the hook
#
# It activates the repository's venv (.venv, or AUTOISA_VENV) unless a venv is
# already active, and exports RISCV, CV_SW_PREFIX, VERILATOR_INSTALL_DIR,
# SPIKE_INSTALL_DIR, YOSYS, LIBERTY, NUM_JOBS and the PATH, LD_LIBRARY_PATH and
# include paths the flows need. "deactivate" undoes all of it; autoisa_env_off
# undoes only this file's part and leaves the venv active. Activating the venv
# again, or sourcing this file again, in the same shell unloads and loads again.
#
# Nothing here names a machine. Each value comes from, in this order:
#   1. the environment, if the variable is already set;
#   2. tools/env.local, a git-ignored shell file for this checkout's own
#      choices ("autoisa_setup.sh --riscv DIR" writes RISCV there);
#   3. a default under AUTOISA_TOOLS_DIR (default <repo>/tools), where
#      verif/regress/autoisa_setup.sh installs each tool.
# The regression scripts source this file themselves when it is not loaded, so
# they also run from a shell where nothing was activated.
#
# Variables, defaults and setup: AUTOISA_DIRECT_CI_SETUP.md.

if [ -z "${BASH_VERSION-}" ]; then
    echo "autoisa_env.sh: source this file from bash" >&2
    return 1 2>/dev/null || exit 1
fi
# Loaded in the shell that started this one (AUTOISA_ENV_ROOT is exported, but
# autoisa_env_off is not defined here): keep that environment.
if [ -n "${AUTOISA_ENV_ROOT-}" ] && ! declare -F autoisa_env_off >/dev/null; then
    return 0
fi
# Sourced again by the venv's activate hook while the load below activates the
# venv: the outer load does the work.
[ -z "${_AUTOISA_ENV_LOADING-}" ] || return 0
# Loaded already in this shell: unload, then load again. This is what happens
# when the venv's activate runs a second time: before its hook sources this
# file, it has replaced "deactivate" and reset PATH, dropping the tools.
if declare -F autoisa_env_off >/dev/null; then autoisa_env_off; fi

_autoisa_env_load() {
    local root="$1" tools v g d n m missing=""

    # The venv. Its activate hook (if present) sources this file again, which
    # returns at once because of _AUTOISA_ENV_LOADING.
    local venv="${AUTOISA_VENV:-$root/.venv}"
    if [ -z "${VIRTUAL_ENV-}" ] && [ -f "$venv/bin/activate" ]; then
        _AUTOISA_ENV_LOADING=1
        . "$venv/bin/activate"
        unset _AUTOISA_ENV_LOADING
    fi

    # Remember what was set before, so that autoisa_env_off restores exactly it.
    _autoisa_set_vars=""
    for v in RISCV CV_SW_PREFIX VERILATOR_INSTALL_DIR SPIKE_INSTALL_DIR YOSYS LIBERTY NUM_JOBS; do
        [ -n "${!v+x}" ] || _autoisa_set_vars="$_autoisa_set_vars $v"
    done
    for v in PATH LD_LIBRARY_PATH CPLUS_INCLUDE_PATH C_INCLUDE_PATH; do
        if [ -n "${!v+x}" ]; then
            eval "_autoisa_old_$v=\"\${$v}\""
        else
            unset "_autoisa_old_$v"
        fi
    done

    # This checkout's own choices (git-ignored). Lines in the form
    # RISCV="${RISCV:-/opt/riscv}" keep a value set in the environment.
    if [ -f "$root/tools/env.local" ]; then
        . "$root/tools/env.local"
    fi
    tools="${AUTOISA_TOOLS_DIR:-$root/tools}"

    # RISC-V GCC: tools/riscv (autoisa_setup.sh builds it there), else the first
    # riscv*-elf-gcc on PATH.
    if [ -z "${RISCV-}" ]; then
        g=( "$tools"/riscv/bin/riscv*-gcc )
        if [ -e "${g[0]-}" ]; then
            RISCV="$tools/riscv"
        else
            for v in $(compgen -c riscv | grep -E '^riscv[0-9a-z_]*-[0-9a-z_]+-elf-gcc$' | sort -u || true); do
                d="$(command -v "$v")" && RISCV="$(cd "$(dirname "$d")/.." && pwd)" && break
            done
        fi
    fi
    # The tool-name prefix, from the toolchain's own gcc (riscv-none-elf-,
    # riscv64-unknown-elf-, ...).
    if [ -z "${CV_SW_PREFIX-}" ] && [ -n "${RISCV-}" ]; then
        g=( "$RISCV"/bin/riscv*-gcc )
        if [ -e "${g[0]-}" ]; then
            v="${g[0]##*/}"
            CV_SW_PREFIX="${v%gcc}"
        fi
    fi
    : "${VERILATOR_INSTALL_DIR:=$tools/verilator-v5.008}"
    : "${SPIKE_INSTALL_DIR:=$tools/spike}"
    : "${YOSYS:=$tools/oss-cad-suite/bin/yosys}"
    : "${LIBERTY:=$tools/nangate45/NangateOpenCellLibrary_typical.lib}"
    # Parallel jobs: one per GiB of memory, at most one per CPU. A Verilator
    # build of the core with more jobs than that can run out of memory.
    if [ -z "${NUM_JOBS-}" ]; then
        n="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
        m="$(awk '/^MemTotal:/ {print int(($2 + 1048575) / 1048576)}' /proc/meminfo 2>/dev/null || true)"
        if [ -n "$m" ] && [ "$m" -lt "$n" ]; then n="$m"; fi
        if [ "$n" -lt 1 ]; then n=1; fi
        NUM_JOBS="$n"
    fi
    export RISCV CV_SW_PREFIX VERILATOR_INSTALL_DIR SPIKE_INSTALL_DIR YOSYS LIBERTY NUM_JOBS
    [ -n "${RISCV-}" ] || unset RISCV
    [ -n "${CV_SW_PREFIX-}" ] || unset CV_SW_PREFIX

    # Boost: Spike is linked against it. tools/boost-local is the copy that
    # "autoisa_setup.sh boost" unpacks when the system has none.
    local boost=""
    for g in "$tools"/boost-local/usr/lib/*/libboost_regex.so* "$tools"/boost-local/usr/lib/libboost_regex.so*; do
        if [ -e "$g" ]; then boost="${g%/*}"; break; fi
    done

    PATH="$VERILATOR_INSTALL_DIR/bin:$SPIKE_INSTALL_DIR/bin${RISCV:+:$RISCV/bin}:$PATH"
    d="${boost:+$boost:}$SPIKE_INSTALL_DIR/lib"
    LD_LIBRARY_PATH="$d${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    # Verilator's DPI headers (svdpi.h, vpi_user.h), needed to build Spike.
    d="$VERILATOR_INSTALL_DIR/share/verilator/include/vltstd"
    CPLUS_INCLUDE_PATH="$d${CPLUS_INCLUDE_PATH:+:$CPLUS_INCLUDE_PATH}"
    C_INCLUDE_PATH="$d${C_INCLUDE_PATH:+:$C_INCLUDE_PATH}"
    export PATH LD_LIBRARY_PATH CPLUS_INCLUDE_PATH C_INCLUDE_PATH
    hash -r

    # "deactivate" undoes this file too. Wrap the venv's deactivate unless it is
    # wrapped already: each run of the venv's activate defines a new, unwrapped
    # one (and leaves an older copy below stale, so it is replaced).
    if declare -F deactivate >/dev/null; then
        v="$(declare -f deactivate)"
        case "$v" in
            *autoisa_env_off*) ;;
            *)
                eval "_autoisa_venv_deactivate${v#deactivate}"
                deactivate () {
                    if declare -F autoisa_env_off >/dev/null; then autoisa_env_off; fi
                    _autoisa_venv_deactivate "$@"
                    unset -f _autoisa_venv_deactivate
                }
                ;;
        esac
    fi

    if [ -z "${RISCV-}" ]; then
        missing="$missing RISC-V GCC (RISCV),"
    elif [ ! -x "$RISCV/bin/${CV_SW_PREFIX-}gcc" ]; then
        missing="$missing RISC-V GCC (RISCV=$RISCV has no bin/${CV_SW_PREFIX:-riscv*-}gcc),"
    fi
    [ -x "$VERILATOR_INSTALL_DIR/bin/verilator" ] || missing="$missing Verilator 5.008,"
    [ -x "$SPIKE_INSTALL_DIR/bin/spike" ] || missing="$missing Spike,"
    [ -x "$YOSYS" ] || missing="$missing Yosys,"
    [ -f "$LIBERTY" ] || missing="$missing Nangate45,"
    if [ -n "$missing" ]; then
        echo "autoisa_env.sh: not found:${missing%,}." >&2
        echo "  'bash verif/regress/autoisa_setup.sh --check' says what to install or set" >&2
    fi
    export AUTOISA_ENV_ROOT="$root"
    return 0
}

autoisa_env_off () {
    local v
    for v in PATH LD_LIBRARY_PATH CPLUS_INCLUDE_PATH C_INCLUDE_PATH; do
        if eval "[ -n \"\${_autoisa_old_$v+x}\" ]"; then
            eval "export $v=\"\${_autoisa_old_$v}\""
        else
            unset "$v"
        fi
        unset "_autoisa_old_$v"
    done
    # Only the variables this file set; a value set before it stays.
    for v in ${_autoisa_set_vars-}; do unset "$v"; done
    unset _autoisa_set_vars AUTOISA_ENV_ROOT
    hash -r
    unset -f autoisa_env_off
}

_autoisa_env_load "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
unset -f _autoisa_env_load
