# See LICENSE for license details.

#*****************************************************************************
# Copyright 2022 Thales DIS design services SAS
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https:#solderpad.org/licenses/
#
# Modified 2026 by Man To Tam: uses the cus_* assembler macros of cvxif_macros.h.
#
#----------------------------------------------------------------------------------

#include "cvxif_macros.h"

  #-------------------------------------------------------------
  # Custom tests
  #-------------------------------------------------------------

  .globl main
main:

# core of the test

start0:
    li   a0, 0x332211
    li   a1, 0xDEADBEEF
    li   a2, 0xDEADBEEF
    cus_nop
    cus_add a1, a0, a0
    cus_add a1, a1, a0
    cus_add a1, a0, a1
    lw a0, num1;
    cus_double_rs1 a1, s0, a0
    lw a1, num2;
    cus_add zero, a0, a1

#    R4-Type RS3 Instructions
    li   a0, 0x111111
    li   a1, 0x222222
    li   a2, 0x333333
    cus_add_rs3_madd a3, a0, a1, a2
    cus_add_rs3_msub a3, a0, a1, a2
    cus_add_rs3_nmadd a3, a0, a1, a2
    cus_add_rs3_nmsub a3, a0, a1, a2

#   R-type RS3 Instruction
    li   a0, 0x111111
    li   a1, 0x222222
    li   a2, 0x333333
    # rs3 = a2 sits in the rd field, which also receives the result: a2 becomes 0x666666,
    # 0x999999, 0xcccccc. Upstream wrote a fixed x10 instead (Phase-2 decision 15, step
    # R.4); cvxif_add_rs3_rtype.S checks the values, this test does not.
    cus_add_rs3_rtype a0, a1, a2
    cus_add_rs3_rtype a0, a1, a2
    cus_add_rs3_rtype a0, a1, a2

# Take branch to check for instruction kill
    li a0, 0xCAFE;
    li a1, 0xCAFE;
    xor a2, a0, a1;
    beqz a2, branch2;

branch1:
    cus_add a1, zero, zero
    cus_nop
    cus_nop

branch2:
    cus_add a1, a0, a0
    lw a0, num1;
    cus_double_rs1 a1, s0, a0
    lw a1, num2;
    cus_add zero, a0, a1

#   Compressed instruction leads to error in spike
    li   a0, 0x111111
    li   a1, 0x222222
    li   a2, 0x333333
    cus_cnop
    cus_cadd a1, a0
    xor a1, a0, a2;
    beqz a2, pass;

#    Should raise an exception
#    .half 0x0000;
#    .word 0xFFFFFFFF;

# (example of) final self-check test
#  li a0, 0xCAFE;
#  li a1, 0xCAFE;
#  xor a2, a0, a1;
#  beqz a2, pass;

fail:
  # Failure post-processing (messages, ecall setup etc.)
  li a0, 0x0;
  jal exit;

pass:
  # Success post-processing (messages, ecall setup etc.)
  li a0, 0x0;
  jal exit;

.data
    num1:   .word 5      // First number
    num2:   .word 7      // Second number
    result: .word 12      // Result
