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
# Regression test for the ADD_RS3_R destination (AUTOISA_DIRECT_CI_PHASE2_PLAN.md
# §4.4 step R.4, §6 risk 6, decision 15). cus_add_rs3_rtype rs1, rs2, rs3 is
# R-type with rs3 in the rd field: rs3 = rs1 + rs2 + rs3. Upstream wrote the
# result to a fixed x10 while the core tracked the rd field as the destination,
# so an instruction close behind that read either register could see a stale or
# a wrong value, depending on timing. The coprocessor now writes the rd field.
#
#   case 1  spaced: result in rs3, x10 (a0) holds a sentinel that must survive
#   case 2  three back to back, each reading the previous result as rs3
#           (0x666666, 0x999999, 0xcccccc)
#   case 3  a plain instruction reading the result right after it
#   case 4  rs3 written by a long divide just before
#   case 5  rd = x0: the result is dropped, x10 keeps its sentinel, read both
#           right after the instruction and a few instructions later
#
# With the upstream destination (x10), cases 1-5 fail (checked on cv32a65x,
# 2026-12-10). A read of x10 right after the instruction is not enough to see
# that: the core does not know the instruction writes x10, so such a read can get
# the old value.
#
# Every case runs twice (the second run with a warm instruction cache) and is
# checked in both runs. The test does not stop at a failing case: case n sets
# bit n of s10, and the test exits with s10 (0 = pass). It uses only registers,
# so it links on 64-bit targets as well (CUSTOM-3 is offloaded there too).
#----------------------------------------------------------------------------------

#include "cvxif_macros.h"

# CHECK n, got, want: set bit n of s10 if got != want
.macro CHECK n, got, want
    beq  \got, \want, 1f
    ori  s10, s10, (1 << \n)
1:
.endm

# SET_OPS: a4 = 0x111111, a5 = 0x222222, a6 = 0x333333, a0 = sentinel
.macro SET_OPS
    li   a4, 0x111111
    li   a5, 0x222222
    li   a6, 0x333333
    li   a0, 0x5a5a5a
.endm

  .globl main
main:
    li   s10, 0
    li   s3, 0x7fffffff          # dividend / divisor chosen for a long divide
    li   s4, 3
    li   s5, 0x5a5a5a            # the sentinel, to compare a0 against

    # --- case 1: spaced
    li   s0, 2
2:
    SET_OPS
    nop
    nop
    nop
    cus_add_rs3_rtype a4, a5, a6
    nop
    nop
    nop
    li   t0, 0x666666
    CHECK 1, a6, t0
    CHECK 1, a0, s5
    li   t0, 0x111111            # rs1 and rs2 unchanged
    CHECK 1, a4, t0
    li   t0, 0x222222
    CHECK 1, a5, t0
    addi s0, s0, -1
    bnez s0, 2b

    # --- case 2: three back to back, rd = rs3
    li   s0, 2
3:
    SET_OPS
    cus_add_rs3_rtype a4, a5, a6
    cus_add_rs3_rtype a4, a5, a6
    cus_add_rs3_rtype a4, a5, a6
    li   t0, 0xcccccc
    CHECK 2, a6, t0
    CHECK 2, a0, s5
    addi s0, s0, -1
    bnez s0, 3b

    # --- case 3: a plain instruction reads the result right after it
    li   s0, 2
4:
    SET_OPS
    cus_add_rs3_rtype a4, a5, a6
    addi t1, a6, 1
    li   t0, 0x666667
    CHECK 3, t1, t0
    CHECK 3, a0, s5
    addi s0, s0, -1
    bnez s0, 4b

    # --- case 4: rs3 written by a long divide just before
    li   s0, 2
5:
    SET_OPS
    div  a6, s3, s4              # 0x2aaaaaaa
    cus_add_rs3_rtype a4, a5, a6
    li   t0, 0x2adddddd
    CHECK 4, a6, t0
    CHECK 4, a0, s5
    addi s0, s0, -1
    bnez s0, 5b

    # --- case 5: rd = x0, the result is dropped
    li   s0, 2
6:
    SET_OPS
    cus_add_rs3_rtype a4, a5, zero
    addi t1, a0, 0               # x10 read right after it
    nop
    nop
    nop
    CHECK 5, t1, s5
    CHECK 5, a0, s5              # and once its result has returned
    li   t0, 0x333333            # rs3 of the other cases unchanged
    CHECK 5, a6, t0
    addi s0, s0, -1
    bnez s0, 6b

    mv   a0, s10
    jal  exit
