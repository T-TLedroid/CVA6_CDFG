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
# Directed self-check test of the class encoding of the CDFG instructions
# (AutoISA Direct-CI Phase 2, step 7d): one opcode class, NMADD, with the CDFG
# id in funct3 and the parameters in instr[31:25] (config/cdfg/cdfg_table.yaml,
# AUTOISA_DIRECT_CI_PHASE2_PLAN.md §7.1). The coprocessor decodes these with
# cdfg_decode() and answers them from the table.
#
#   cases 1-8    cus_delay_cls, every lat_sel (1, 2, 4, 8, 16, 32, 1, 1 cycles)
#   cases 9-12   cus_cdfg_demo_cls, lat_sel 0-3; as in cvxif_cdfg_demo.S, the
#                operands are set by three li just before (rs3 by the last one),
#                single-cycle producers. No case gives rs3 a long-latency
#                producer: on cv32a65x the coprocessor does not wait for rs3
#                to be valid (AUTOISA_DIRECT_CI_DESIGN.md §5, "rs3 gating")
#   case 13      rs1 written by a load just before the instruction
#   case 14      rs1 is the pending result of an earlier class instruction
#   case 15      legacy and class encodings queued together
#   cases 16-18  the unused rs3 field: cus_delay_cls with lat_sel 5 has x1 in
#                instr[31:27]. The coprocessor reports rs3 as not read, so the
#                core must not wait for x1. Timed right after a long divide
#                into x1, and after the same divide into t5; the two must agree
#                within 4 cycles. If the core waited for x1, the delay could not
#                overlap the divide and the first would take about 30 cycles
#                longer.
#
# A failing case exits with its number (s11) as the exit code. The default
# trap handler ends the test on any trap, so an instruction that is not
# accepted fails it too.
#----------------------------------------------------------------------------------

#include "cvxif_macros.h"

# DELAY_CASE n, value, lat: rd = rs1 = value
.macro DELAY_CASE n, val, lat
    li   s11, \n
    li   a0, \val
    cus_delay_cls a3, a0, \lat
    li   t0, \val
    bne  a3, t0, fail
.endm

# DEMO_CASE n, a, b, c, lat, expected: rd = ((a * b) + c) ^ (a + c)
.macro DEMO_CASE n, a, b, c, lat, expect
    li   s11, \n
    li   a0, \a
    li   a1, \b
    li   a2, \c
    cus_cdfg_demo_cls a3, a0, a1, a2, \lat
    li   t0, \expect
    bne  a3, t0, fail
.endm

# TIMED_DIV_DELAY dst, out: out = cycles taken by "div dst; cus_delay_cls (lat 5);
# use its result". The sequence runs twice and the second, warm run is timed.
.macro TIMED_DIV_DELAY dst, out
    li   s0, 2
1:
    li   s3, 0x7fffffff          # dividend / divisor chosen for a long divide
    li   s4, 3
    li   s5, 0x2468ace0
    csrr s1, mcycle
    div  \dst, s3, s4
    cus_delay_cls t3, s5, 5      # rs3 field = x1; 32-cycle job
    add  t4, t3, x0              # wait for the delay's result
    csrr s2, mcycle
    addi s0, s0, -1
    bnez s0, 1b
    sub  \out, s2, s1
    li   t0, 0x2468ace0
    bne  t3, t0, fail
.endm

  .globl main
main:

    # --- Cases 1-8: cus_delay_cls, every lat_sel ---
    DELAY_CASE 1, 42, 0
    DELAY_CASE 2, -1, 1
    DELAY_CASE 3, 0, 2
    DELAY_CASE 4, 0x12345678, 3
    DELAY_CASE 5, 7, 4
    DELAY_CASE 6, 0x5a5a5a5a, 5
    DELAY_CASE 7, 0x80000000, 6
    DELAY_CASE 8, 1, 7

    # --- Cases 9-12: cus_cdfg_demo_cls, lat_sel 0-3 ---
    DEMO_CASE 9,  3, 7, 2, 0, 18      # (21 + 2) ^ 5   = 18
    DEMO_CASE 10, 6, 5, 2, 1, 40      # (30 + 2) ^ 8   = 40
    DEMO_CASE 11, -2, 4, 3, 2, -6     # (-8 + 3) ^ 1   = -6
    DEMO_CASE 12, 2, 3, 4, 3, 12      # (6 + 4) ^ 6    = 12

    # --- Case 13: rs1 written by a load just before ---
    li   s11, 13
    la   t1, class_data
    lw   a0, 0(t1)                   # a0 = 0x13579bdf
    cus_delay_cls a3, a0, 1
    li   t0, 0x13579bdf
    bne  a3, t0, fail

    # --- Case 14: rs1 is the pending result of an earlier class instruction ---
    li   s11, 14
    li   a0, 99
    cus_delay_cls a3, a0, 3          # a3 = 99 (8-cycle job)
    cus_delay_cls a4, a3, 0          # a4 = 99, waits for a3
    li   t0, 99
    bne  a4, t0, fail

    # --- Case 15: legacy and class encodings queued together.
    #     rd = ((30 * 3) + 2) ^ (30 + 2) = 92 ^ 32 = 124 ---
    li   s11, 15
    li   a0, 30
    cus_delay a3, a0, 2              # legacy alias; a3 = 30 (pending)
    li   a1, 3
    li   a2, 2
    cus_cdfg_demo_cls a4, a3, a1, a2, 0
    li   t0, 124
    bne  a4, t0, fail

    # --- Cases 16-18: the unused rs3 field ---
    li   s11, 16
    TIMED_DIV_DELAY ra, s6           # the divide writes x1, the delay's rs3 field
    li   s11, 17
    TIMED_DIV_DELAY t5, s7           # control: the divide writes t5
    la   t1, class_timing
    sw   s6, 0(t1)                   # both times land in the commit trace
    sw   s7, 4(t1)
    li   s11, 18
    li   t0, 32
    bltu s7, t0, fail                # the window covers the 32-cycle delay
    sub  t1, s6, s7
    bgez t1, 2f
    neg  t1, t1
2:
    li   t0, 4
    bgtu t1, t0, fail                # ... and x1 added no wait

pass:
    li   a0, 0x0
    jal  exit

fail:
    mv   a0, s11
    jal  exit

  .data
  .align 2
class_data:
  .word 0x13579bdf
class_timing:
  .word 0, 0
