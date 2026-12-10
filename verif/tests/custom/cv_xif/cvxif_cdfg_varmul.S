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
# Directed self-check test of cus_varmul (CDFG id 3 in config/cdfg/cdfg_table.yaml;
# AutoISA Direct-CI Phase 2, step 9): rd = rs1 * rs2 (low 32 bits), computed by
# cdfg_prov_varmul.sv one bit of rs2 per engine cycle, in max(1, bitlen(rs2))
# cycles. It is the first CDFG whose latency depends on operand data.
#
#   cases 1-8    b = 0 and b = 1 (one cycle)
#   cases 9-39   b = 2^k, k = 1..31 (latency 2..32)
#   cases 40-70  b = 2^k - 1, k = 2..32 (every bit of b set)
#   cases 71-78  mixed values, a = 0 and a = -1 with long b
#   case 79      rs1 written by a load just before (VEC_LDA)
#   case 80      rs2 written by a load just before (VEC_LDB)
#   case 81      rs1 is the pending result of a cus_delay_cls (VEC_DEPA)
#   case 82      rs2 is the pending result of a cus_delay_cls (VEC_DEPB)
#   case 83      dependent chain cus_delay_cls -> cus_varmul_cls -> cus_cdfg_demo_cls
#                (VEC_CHAIN); demo's rs3 is set by li well before, as the
#                coprocessor does not wait for rs3 on cv32a65x
#                (AUTOISA_DIRECT_CI_DESIGN.md §5)
#   case 84      cus_delay_cls, cus_varmul_cls and cus_cdfg_demo_cls queued back to
#                back, independent (VEC_QUEUE)
#
# Every cus_varmul_cls of this file is issued by exactly one VEC* line, in
# program order, and nowhere else. util/test_gen_cdfg_cfg.py relies on that: it
# pairs the i-th VARMUL job of results/autoisa_direct_ci/varmul_events.csv with
# the i-th VEC* line and checks the measured engine_lat against the table's
# latency expression for that line's b. Each VEC* line is
#   VEC* n, a, b, a*b [, further expected values]
# with the products written out (the assembler is not asked to multiply).
#
# A failing case exits with its number (s11) as the exit code. The default
# trap handler ends the test on any trap, so an instruction that is not
# accepted fails it too.
#----------------------------------------------------------------------------------

#include "cvxif_macros.h"

# VEC n, a, b, expect: a and b from li
.macro VEC n, a, b, expect
    li   s11, \n
    li   a0, \a
    li   a1, \b
    cus_varmul_cls a3, a0, a1
    li   t0, \expect
    bne  a3, t0, fail
.endm

# VEC_LDA n, a, b, expect: rs1 (a) written by a load just before
.macro VEC_LDA n, a, b, expect
    li   s11, \n
    la   t1, vec_word
    li   t2, \a
    sw   t2, 0(t1)
    li   a1, \b
    lw   a0, 0(t1)
    cus_varmul_cls a3, a0, a1
    li   t0, \expect
    bne  a3, t0, fail
.endm

# VEC_LDB n, a, b, expect: rs2 (b) written by a load just before
.macro VEC_LDB n, a, b, expect
    li   s11, \n
    la   t1, vec_word
    li   t2, \b
    sw   t2, 0(t1)
    li   a0, \a
    lw   a1, 0(t1)
    cus_varmul_cls a3, a0, a1
    li   t0, \expect
    bne  a3, t0, fail
.endm

# VEC_DEPA n, a, b, expect: rs1 is the pending result of a 4-cycle cus_delay_cls
.macro VEC_DEPA n, a, b, expect
    li   s11, \n
    li   t1, \a
    li   a1, \b
    cus_delay_cls a0, t1, 2
    cus_varmul_cls a3, a0, a1
    li   t0, \expect
    bne  a3, t0, fail
.endm

# VEC_DEPB n, a, b, expect: rs2 is the pending result of a 4-cycle cus_delay_cls
.macro VEC_DEPB n, a, b, expect
    li   s11, \n
    li   a0, \a
    li   t1, \b
    cus_delay_cls a1, t1, 2
    cus_varmul_cls a3, a0, a1
    li   t0, \expect
    bne  a3, t0, fail
.endm

# VEC_CHAIN n, a, b, expect, demo_expect: cus_delay_cls -> cus_varmul_cls ->
# cus_cdfg_demo_cls, each reading the previous result as rs1;
# demo_expect = ((expect * 3) + 2) ^ (expect + 2)
.macro VEC_CHAIN n, a, b, expect, demo_expect
    li   s11, \n
    li   t2, 3                       # demo's rs2
    li   t3, 2                       # demo's rs3, long before the demo issues
    li   t1, \a
    li   a1, \b
    cus_delay_cls a0, t1, 2
    cus_varmul_cls a3, a0, a1
    cus_cdfg_demo_cls a4, a3, t2, t3, 0
    li   t0, \expect
    bne  a3, t0, fail
    li   t0, \demo_expect
    bne  a4, t0, fail
.endm

# VEC_QUEUE n, a, b, expect: a delay, the varmul and a demo issued back to back,
# with no dependence between them; delay: 6 (4 cycles), demo: ((6*5)+2)^(6+2) = 40
.macro VEC_QUEUE n, a, b, expect
    li   s11, \n
    li   t1, 6
    li   t2, 5
    li   t3, 2
    li   a0, \a
    li   a1, \b
    cus_delay_cls a5, t1, 2
    cus_varmul_cls a3, a0, a1
    cus_cdfg_demo_cls a4, t1, t2, t3, 0
    li   t0, \expect
    bne  a3, t0, fail
    li   t0, 6
    bne  a5, t0, fail
    li   t0, 40
    bne  a4, t0, fail
.endm

  .globl main
main:

    # --- b = 0 and 1: one cycle ---
    VEC       1, 0x00000000, 0x00000000, 0x00000000
    VEC       2, 0x00000001, 0x00000000, 0x00000000
    VEC       3, 0xffffffff, 0x00000000, 0x00000000
    VEC       4, 0x12345678, 0x00000000, 0x00000000
    VEC       5, 0x00000000, 0x00000001, 0x00000000
    VEC       6, 0x00000001, 0x00000001, 0x00000001
    VEC       7, 0xffffffff, 0x00000001, 0xffffffff
    VEC       8, 0x9e3779b9, 0x00000001, 0x9e3779b9
    # --- b = 2^k, k = 1..31: bitlen k+1, latency 2..32 ---
    VEC       9, 0x12345678, 0x00000002, 0x2468acf0
    VEC       10, 0xdeadbeef, 0x00000004, 0x7ab6fbbc
    VEC       11, 0x00000007, 0x00000008, 0x00000038
    VEC       12, 0xffffffff, 0x00000010, 0xfffffff0
    VEC       13, 0xc0ffee11, 0x00000020, 0x1ffdc220
    VEC       14, 0x0f0f0f0f, 0x00000040, 0xc3c3c3c0
    VEC       15, 0x80000001, 0x00000080, 0x00000080
    VEC       16, 0x00000001, 0x00000100, 0x00000100
    VEC       17, 0x12345678, 0x00000200, 0x68acf000
    VEC       18, 0xdeadbeef, 0x00000400, 0xb6fbbc00
    VEC       19, 0x00000007, 0x00000800, 0x00003800
    VEC       20, 0xffffffff, 0x00001000, 0xfffff000
    VEC       21, 0xc0ffee11, 0x00002000, 0xfdc22000
    VEC       22, 0x0f0f0f0f, 0x00004000, 0xc3c3c000
    VEC       23, 0x80000001, 0x00008000, 0x00008000
    VEC       24, 0x00000001, 0x00010000, 0x00010000
    VEC       25, 0x12345678, 0x00020000, 0xacf00000
    VEC       26, 0xdeadbeef, 0x00040000, 0xfbbc0000
    VEC       27, 0x00000007, 0x00080000, 0x00380000
    VEC       28, 0xffffffff, 0x00100000, 0xfff00000
    VEC       29, 0xc0ffee11, 0x00200000, 0xc2200000
    VEC       30, 0x0f0f0f0f, 0x00400000, 0xc3c00000
    VEC       31, 0x80000001, 0x00800000, 0x00800000
    VEC       32, 0x00000001, 0x01000000, 0x01000000
    VEC       33, 0x12345678, 0x02000000, 0xf0000000
    VEC       34, 0xdeadbeef, 0x04000000, 0xbc000000
    VEC       35, 0x00000007, 0x08000000, 0x38000000
    VEC       36, 0xffffffff, 0x10000000, 0xf0000000
    VEC       37, 0xc0ffee11, 0x20000000, 0x20000000
    VEC       38, 0x0f0f0f0f, 0x40000000, 0xc0000000
    VEC       39, 0x80000001, 0x80000000, 0x80000000
    # --- b = 2^k - 1, k = 2..32: every bit set, latency k ---
    VEC       40, 0x0f0f0f0f, 0x00000003, 0x2d2d2d2d
    VEC       41, 0x12345678, 0x00000007, 0x7f6e5d48
    VEC       42, 0x7fffffff, 0x0000000f, 0x7ffffff1
    VEC       43, 0x00000000, 0x0000001f, 0x00000000
    VEC       44, 0xdeadbeef, 0x0000003f, 0xccc1fcd1
    VEC       45, 0xc0ffee11, 0x0000007f, 0xbef71a6f
    VEC       46, 0x9e3779b9, 0x000000ff, 0x99423f47
    VEC       47, 0x00000007, 0x000001ff, 0x00000df9
    VEC       48, 0xffffffff, 0x000003ff, 0xfffffc01
    VEC       49, 0x12345678, 0x000007ff, 0x907f6988
    VEC       50, 0x7fffffff, 0x00000fff, 0x7ffff001
    VEC       51, 0x80000001, 0x00001fff, 0x80001fff
    VEC       52, 0xdeadbeef, 0x00003fff, 0x910e0111
    VEC       53, 0x00000000, 0x00007fff, 0x00000000
    VEC       54, 0x9e3779b9, 0x0000ffff, 0xdb818647
    VEC       55, 0x00000007, 0x0001ffff, 0x000dfff9
    VEC       56, 0x0f0f0f0f, 0x0003ffff, 0x2d2cf0f1
    VEC       57, 0x12345678, 0x0007ffff, 0xa18ba988
    VEC       58, 0xffffffff, 0x000fffff, 0xfff00001
    VEC       59, 0x80000001, 0x001fffff, 0x801fffff
    VEC       60, 0xdeadbeef, 0x003fffff, 0xdd124111
    VEC       61, 0xc0ffee11, 0x007fffff, 0x478011ef
    VEC       62, 0x9e3779b9, 0x00ffffff, 0x1ac88647
    VEC       63, 0x00000000, 0x01ffffff, 0x00000000
    VEC       64, 0x0f0f0f0f, 0x03ffffff, 0x2cf0f0f1
    VEC       65, 0x12345678, 0x07ffffff, 0xadcba988
    VEC       66, 0x7fffffff, 0x0fffffff, 0x70000001
    VEC       67, 0x80000001, 0x1fffffff, 0x9fffffff
    VEC       68, 0xffffffff, 0x3fffffff, 0xc0000001
    VEC       69, 0xc0ffee11, 0x7fffffff, 0xbf0011ef
    VEC       70, 0x9e3779b9, 0xffffffff, 0x61c88647
    # --- b = 3, mixed values; a = 0 and -1 with long b ---
    VEC       71, 0x00000005, 0x00000003, 0x0000000f
    VEC       72, 0xffffffff, 0x00000003, 0xfffffffd
    VEC       73, 0x00000000, 0xffffffff, 0x00000000
    VEC       74, 0xffffffff, 0xffffffff, 0x00000001
    VEC       75, 0x00000003, 0x80000000, 0x80000000
    VEC       76, 0x13579bdf, 0x2468ace0, 0x77fa3720
    VEC       77, 0xffff0000, 0x0000ffff, 0x00010000
    VEC       78, 0x00010001, 0x00010001, 0x00020001

    # --- cases 79-84: operands from loads and pending CDFG results; queues ---
    VEC_LDA   79, 0x0badf00d, 0x00001234, 0x9a35aca4
    VEC_LDB   80, 0x00001234, 0x0badf00d, 0x9a35aca4
    VEC_DEPA  81, 0x00000321, 0x00f00f00, 0xef1eef00
    VEC_DEPB  82, 0x00f00f00, 0x00000321, 0xef1eef00
    VEC_CHAIN 83, 0x00000123, 0x00008001, 0x00918123, 0x0125024e
    VEC_QUEUE 84, 0x76543210, 0x00abcdef, 0x55618cf0

pass:
    li   a0, 0x0
    jal  exit

fail:
    mv   a0, s11
    jal  exit

  .data
  .align 2
vec_word:
  .word 0
