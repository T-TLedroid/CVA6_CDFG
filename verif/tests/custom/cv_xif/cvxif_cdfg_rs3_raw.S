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
# Regression test for the rs3 fault (AUTOISA_DIRECT_CI_DESIGN.md §5, "rs3 gating";
# AUTOISA_DIRECT_CI_PHASE2_PLAN.md §6 risk 3 and §4.4), fixed in Phase 2 step R.
# On cv32a65x the coprocessor gets NrRgprPorts = 6 (3 registers x 2 issue
# ports). Its guards tested "NrRgprPorts == 3", which was false there: it never
# waited for rs_valid[2], and its ALU dropped rs3. An instruction that reads rs3
# while rs3 still waits for a long divide was then accepted before rs3 was valid.
# The guards now test ">= 3". Every case must pass on cv32a65x and cv32a60x.
#
# It uses the Phase-1 encodings (cus_cdfg_demo, cus_delay, cus_mac, cus_add), so
# the Phase-1 RTL runs it as well.
#
#   case 1  cus_cdfg_demo, no dependency: the divide writes t5      (control)
#   case 2  cus_cdfg_demo, rs1 written by the divide just before     (control)
#   case 3  cus_mac (ALU path), rs3 written by the divide just before
#   case 4  checked follow-on instructions after case 3
#   case 5  cus_cdfg_demo lat 0, rs3 written by the divide just before
#   case 6  checked follow-on instructions after case 5
#   case 7  cus_cdfg_demo lat 3, rs3 written by the divide just before
#   case 8  checked follow-on instructions after case 7
#
# The follow-on checks catch a second effect of an early accept: the core
# presents the stalled instruction again and the coprocessor accepts it again,
# so extra results with the same transaction id can reach a later instruction.
# Observed on cv32a65x before the fix (2026-12-10), identically on the Phase-1
# RTL (2d1b07e68) and the Phase-2 RTL: case 3 fails (the ALU drops rs3); in case 5 one
# instruction is accepted nine times, rd gets the value computed with the old
# rs3, and the core stops committing in the second run (the testbench ends the
# test at its cycle limit, tohost = 2147483647). The MAC case runs first because
# it does not hang. On cv32a60x every case passes.
#
# Every case runs twice (the second run with a warm instruction cache) and is
# checked in both runs. The test does not stop at a failing case: case n sets
# bit n of s10, and the test exits with s10 (0 = pass; e.g. 40 = cases 3 and 5).
# For cases 3, 5 and 7 the observed result, the result expected with the
# divide's value in rs3 (B) and the one expected with the old value (A) are
# stored to rs3_obs (12 bytes per case, in case order), so they appear in the
# commit trace.
#----------------------------------------------------------------------------------

#include "cvxif_macros.h"

# CHECK n, got, want: set bit n of s10 if got != want
.macro CHECK n, got, want
    beq  \got, \want, 1f
    ori  s10, s10, (1 << \n)
1:
.endm

# DEMO_EXPECT out, x, y, z: out = ((x * y) + z) ^ (x + z); uses t6
.macro DEMO_EXPECT out, x, y, z
    mul  \out, \x, \y
    add  \out, \out, \z
    add  t6, \x, \z
    xor  \out, \out, t6
.endm

# FOLLOW_ON n: single-cycle, engine and ALU instructions, each checked
.macro FOLLOW_ON n
    li   a4, 0x100
    li   a5, 0x023
    cus_add a6, a4, a5
    li   t0, 0x123
    CHECK \n, a6, t0
    cus_delay a7, a5, 0
    li   t0, 0x023
    CHECK \n, a7, t0
    cus_add a6, a5, a5
    li   t0, 0x046
    CHECK \n, a6, t0
    cus_delay a7, a4, 1
    li   t0, 0x100
    CHECK \n, a7, t0
    li   a0, 0x5
    li   a1, 0x7
    li   a2, 0x9
    cus_cdfg_demo a3, a0, a1, a2, 0
    DEMO_EXPECT t0, a0, a1, a2
    CHECK \n, a3, t0
.endm

# RS3_DEMO_CASE n, lat, slot: cus_cdfg_demo whose rs3 (a2) is written by the
# divide just before it; results stored to rs3_obs + slot
.macro RS3_DEMO_CASE n, lat, slot
    li   s0, 2
2:
    li   a0, 0x1111
    li   a1, 0x0303
    li   a2, 0x2222              # A: rs3 before the divide
    div  a2, s3, s4              # B = 0x2aaaaaaa, a long divide
    cus_cdfg_demo a3, a0, a1, a2, \lat
    la   t1, rs3_obs + \slot
    sw   a3, 0(t1)               # observed
    DEMO_EXPECT t0, a0, a1, a2   # expected with B
    sw   t0, 4(t1)
    li   t2, 0x2222
    DEMO_EXPECT t3, a0, a1, t2   # expected with A
    sw   t3, 8(t1)
    CHECK \n, a3, t0
    addi s0, s0, -1
    bnez s0, 2b
.endm

  .globl main
main:
    li   s10, 0
    li   s3, 0x7fffffff          # dividend / divisor chosen for a long divide
    li   s4, 3

    # --- case 1: no dependency (control)
    li   s0, 2
3:
    li   a0, 0x1111
    li   a1, 0x0303
    li   a2, 0x2222
    div  t5, s3, s4
    cus_cdfg_demo a3, a0, a1, a2, 0
    DEMO_EXPECT t0, a0, a1, a2
    CHECK 1, a3, t0
    addi s0, s0, -1
    bnez s0, 3b

    # --- case 2: rs1 written by the divide (control)
    li   s0, 2
4:
    li   a0, 0x1111
    li   a1, 0x0303
    li   a2, 0x2222
    div  a0, s3, s4
    cus_cdfg_demo a3, a0, a1, a2, 0
    DEMO_EXPECT t0, a0, a1, a2
    CHECK 2, a3, t0
    addi s0, s0, -1
    bnez s0, 4b

    # --- cases 3-4: cus_mac (ALU path), rs3 written by the divide
    li   s0, 2
5:
    li   a0, 0x1111
    li   a1, 0x0303
    li   a2, 0x2222              # A
    div  a2, s3, s4              # B
    cus_mac a3, a0, a1, a2
    la   t1, rs3_obs + 0
    sw   a3, 0(t1)
    mul  t0, a0, a1
    add  t0, t0, a2              # expected with B
    sw   t0, 4(t1)
    li   t2, 0x2222
    mul  t3, a0, a1
    add  t3, t3, t2              # expected with A
    sw   t3, 8(t1)
    CHECK 3, a3, t0
    addi s0, s0, -1
    bnez s0, 5b
    FOLLOW_ON 4

    # --- cases 5-8: cus_cdfg_demo, rs3 written by the divide
    RS3_DEMO_CASE 5, 0, 12
    FOLLOW_ON 6
    RS3_DEMO_CASE 7, 3, 24
    FOLLOW_ON 8

    la   t1, rs3_mask
    sw   s10, 0(t1)
    mv   a0, s10
    jal  exit

  .data
  .align 2
rs3_obs:
  .word 0, 0, 0                  # case 3 (cus_mac): observed, expected (B), expected (A)
  .word 0, 0, 0                  # case 5 (cus_cdfg_demo lat 0)
  .word 0, 0, 0                  # case 7 (cus_cdfg_demo lat 3)
rs3_mask:
  .word 0
