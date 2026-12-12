# See LICENSE for license details.

#*****************************************************************************
# Copyright 2026 Thales DIS France SAS
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https:#solderpad.org/licenses/
#
#----------------------------------------------------------------------------------
#
# Directed self-check test: instructions in the CDFG class encoding that the
# CDFG table does not configure are rejected (AutoISA Direct-CI Phase 2, step
# 7d; plan §7.1, decision 7). The coprocessor does not accept them, so the core
# raises an illegal-instruction exception.
#
#   cases 1-N  every class id the table does not configure, numbered from 1:
#              the N = CDFG_NB_FREE_IDS ids of CDFG_FREE_IDS, generated with the
#              macros (cvxif_cdfg_macros.h, which lists today's). A new CDFG
#              takes its id out of the list and needs no edit here.
#   case 5     cus_varmul's id (3) with parameter bit 25 set; varmul declares no
#              parameters, so all of instr[31:25] must be 0. Bit 25 is the bit
#              the other CDFGs use for lat_sel.
#   case 6     cus_delay's id with a parameter bit it does not declare (bit 28)
#   case 7     positive control: id 0 is still the ALU's NMADD example
#              (cus_add_rs3_nmadd, rd = ~(rs1 + rs2 + rs3)) and does not trap.
#              rs3 is x0, so the expected value does not depend on whether the
#              ALU reads rs3 (before Phase-2 step R it did not on cv32a65x,
#              whose 6 register ports failed its NrRgprPorts == 3 guard)
#   case 8     every rejected case trapped exactly once: CDFG_NB_FREE_IDS + 2
#              traps (cases 1-N, 5 and 6)
#
# Per rejected case: rd holds a marker and rs1 a different value; the
# instruction must trap exactly once, at its own address, with mcause 2
# (illegal instruction), and leave rd holding the marker. handle_trap below
# replaces the default one (which ends the test): it records the trap and
# resumes after the 4-byte instruction. A failing case exits with its number
# (s11) as the exit code; an unexpected kind of trap exits with 99.
#----------------------------------------------------------------------------------

#include "cvxif_macros.h"

#define MARKER 0x0badc0de

# REJECT n, id, params: .insn r NMADD, id, params, a3, a0, x0 must be rejected.
.macro REJECT n, id, params
    li   s11, \n
    li   a3, MARKER                 # rd
    li   a0, 0x12345678             # rs1
    la   t0, trap_count
    lw   s1, 0(t0)                  # traps so far
    la   s2, 1f                     # address of the instruction under test
1:
    .insn r NMADD, \id, \params, a3, a0, x0
    la   t0, trap_count
    lw   t1, 0(t0)
    addi s1, s1, 1
    bne  t1, s1, fail               # exactly one trap ...
    la   t0, trap_epc
    lw   t1, 0(t0)
    bne  t1, s2, fail               # ... at this instruction ...
    la   t0, trap_cause
    lw   t1, 0(t0)
    li   t2, 2
    bne  t1, t2, fail               # ... as an illegal instruction ...
    li   t2, MARKER
    bne  a3, t2, fail               # ... and rd untouched
.endm

  .text
  # handle_trap(mcause, mepc, saved registers) -> new mepc; called by crt.S's
  # trap_entry, which saves and restores every register around it.
  .globl handle_trap
handle_trap:
    la   t0, trap_count
    lw   t1, 0(t0)
    addi t1, t1, 1
    sw   t1, 0(t0)
    la   t0, trap_cause
    sw   a0, 0(t0)
    la   t0, trap_epc
    sw   a1, 0(t0)
    li   t0, 2
    bne  a0, t0, 3f                 # only illegal instructions are expected
    addi a0, a1, 4                  # resume after the 4-byte instruction
    ret
3:
    li   a0, 99
    j    exit

  .globl main
main:

    # --- Cases 1-N: ids the table does not configure (CDFG_FREE_IDS) ---
#if CDFG_NB_FREE_IDS > 0
    .set free_case, 0
    .irp id, CDFG_FREE_IDS
    .set free_case, free_case + 1
    REJECT free_case, \id, 0x0
    .endr
#endif

    # --- Case 5: cus_varmul's id (3) with parameter bit 25 set; varmul
    #     declares no parameters ---
    REJECT 5, 0x3, 0x1

    # --- Case 6: cus_delay's id (1) with parameter bit 28 set; delay declares
    #     only bits 27:25 (lat_sel) ---
    REJECT 6, 0x1, 0x8

    # --- Case 7: positive control, id 0 = cus_add_rs3_nmadd (the ALU) ---
    li   s11, 7
    la   t0, trap_count
    lw   s1, 0(t0)
    li   a0, 5
    li   a1, 6
    cus_add_rs3_nmadd a3, a0, a1, x0
    li   t0, ~(5 + 6)
    bne  a3, t0, fail
    la   t0, trap_count
    lw   t1, 0(t0)
    bne  t1, s1, fail               # no trap

    # --- Case 8: every rejected case trapped once (cases 1-N, 5 and 6) ---
    li   s11, 8
    la   t0, trap_count
    lw   t1, 0(t0)
    li   t2, CDFG_NB_FREE_IDS + 2
    bne  t1, t2, fail

pass:
    li   a0, 0x0
    jal  exit

fail:
    mv   a0, s11
    jal  exit

  .data
  .align 2
trap_count:
  .word 0
trap_cause:
  .word 0
trap_epc:
  .word 0
