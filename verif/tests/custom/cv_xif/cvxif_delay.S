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
# Directed self-check test for the configurable-latency delay instruction of
# the CDFG execution engine (Direct-CI substrate) in the cvxif_example
# coprocessor (AUTOISA_DIRECT_CI_TUTORIAL.md, Task 1):
#
#   CUS_DELAY rd, rs1, lat  ->  rd = rs1 after (1 << lat) engine cycles
#
# cus_delay is a pure latency probe: its result is just rs1, isolating protocol
# and scheduling behavior from datapath complexity. The cases below cover the
# five documented latencies (1,2,4,8,16 cycles), a data-dependency chain that
# forces the core's scoreboard to wait for a pending coprocessor result, and
# the three remaining lat values: 5 takes 32 cycles, 6 and 7 take one cycle
# (the stage counter is 6 bits wide; see config/cdfg/cdfg_table.yaml). Cases
# 7-9 come last so that the jobs of cases 1-6 run exactly as before.
#----------------------------------------------------------------------------------

#include "cvxif_macros.h"

  .globl main
main:

    # --- Case 1: lat=0 (1 cycle), rd = rs1 = 42 ---
    li a0, 42
    cus_delay a3, a0, 0
    li t0, 42
    bne a3, t0, fail

    # --- Case 2: lat=1 (2 cycles), rd = rs1 = -1 ---
    li a0, -1
    cus_delay a3, a0, 1
    li t0, -1
    bne a3, t0, fail

    # --- Case 3: lat=2 (4 cycles), rd = rs1 = 0 ---
    li a0, 0
    cus_delay a3, a0, 2
    beq a3, x0, 3f
    j fail
3:

    # --- Case 4: lat=3 (8 cycles), rd = rs1 = 0x12345678 ---
    li a0, 0x12345678
    cus_delay a3, a0, 3
    li t0, 0x12345678
    bne a3, t0, fail

    # --- Case 5: lat=4 (16 cycles), rd = rs1 = 7 ---
    li a0, 7
    cus_delay a3, a0, 4
    li t0, 7
    bne a3, t0, fail

    # --- Case 6: dependency chain. The second cus_delay consumes the pending
    #     result of the first (a3), so the core must wait for the coprocessor
    #     writeback before issuing the second operand read. a4 = a3 = 99 ---
    li a0, 99
    cus_delay a3, a0, 3          # a3 = 99 (8-cycle engine job)
    cus_delay a4, a3, 0          # a4 = 99, waits for a3
    li t0, 99
    bne a4, t0, fail

    # --- Case 7: lat=5 (32 cycles), rd = rs1 = 0x5a5a5a5a ---
    li a0, 0x5a5a5a5a
    cus_delay a3, a0, 5
    li t0, 0x5a5a5a5a
    bne a3, t0, fail

    # --- Case 8: lat=6 (1 << 6 wraps to 0 in the 6-bit counter: 1 cycle),
    #     rd = rs1 = 0x80000000 ---
    li a0, 0x80000000
    cus_delay a3, a0, 6
    li t0, 0x80000000
    bne a3, t0, fail

    # --- Case 9: lat=7 (1 << 7 wraps to 0: 1 cycle), rd = rs1 = 1 ---
    li a0, 1
    cus_delay a3, a0, 7
    li t0, 1
    bne a3, t0, fail

pass:
    li a0, 0x0
    jal exit

fail:
    li a0, 0x1
    jal exit
