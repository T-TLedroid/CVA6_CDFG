// Copyright 2022 Thales DIS design services SAS
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/
//
// Original Author: Zineb EL KACIMI (zineb.el-kacimi@external.thalesgroup.com)
// Contributor : Guillaume Chauvon

# Add user macros, routines in this file

# Mappings of custom_* mnemonics to .insn pseudo-op of GAS


# CUS_ADD rd, rs1, rs2 -> .insn r CUSTOM_3, 0x1, 0x0, rd, rs1, rs2
.macro  cus_add rd, rs1, rs2
    .insn r CUSTOM_3, 0x1, 0x0, \rd, \rs1, \rs2
.endm

# CUS_NOP -> .insn r CUSTOM_3, 0x0, 0x0, x0, x0, x0
.macro  cus_nop
    .insn r CUSTOM_3, 0x0, 0x0, x0, x0, x0
.endm

# CUS_DOUBLE_RS1 rd, rs1, rs2 -> .insn r CUSTOM_3, 0x1, 0x1, rd, rs1, rs2
.macro  cus_double_rs1 rd, rs1, rs2
    .insn r CUSTOM_3, 0x1, 0x1, \rd, \rs1, \rs2
.endm

# CUS_DOUBLE_RS2 rd, rs1, rs2 -> .insn r CUSTOM_3, 0x1, 0x2, rd, rs1, rs2
.macro  cus_double_rs2 rd, rs1, rs2
    .insn r CUSTOM_3, 0x1, 0x2, \rd, \rs1, \rs2
.endm

# CUS_ADD_MULTI rd, rs1, rs2 -> .insn r CUSTOM_3, 0x1, 0x3, rd, rs1, rs2
.macro  cus_add_multi rd, rs1, rs2
    .insn r CUSTOM_3, 0x1, 0x3, \rd, \rs1, \rs2
.endm

# CUS_ADD_RS3_MADD rd, rs1, rs2, rs3 -> .insn r MADD, 0x0, 0x0, rd, rs1, rs2, rs3
.macro  cus_add_rs3_madd rd, rs1, rs2, rs3
    .insn r MADD, 0x0, 0x0, \rd, \rs1, \rs2, \rs3
.endm

# CUS_ADD_RS3_MSUB rd, rs1, rs2, rs3 -> .insn r MSUB, 0x0, 0x0, rd, rs1, rs2, rs3
.macro  cus_add_rs3_msub rd, rs1, rs2, rs3
    .insn r MSUB, 0x0, 0x0, \rd, \rs1, \rs2, \rs3
.endm

# CUS_ADD_RS3_NMADD rd, rs1, rs2, rs3 -> .insn r NMADD, 0x0, 0x0, rd, rs1, rs2, rs3
.macro  cus_add_rs3_nmadd rd, rs1, rs2, rs3
    .insn r NMADD, 0x0, 0x0, \rd, \rs1, \rs2, \rs3
.endm

# CUS_ADD_RS3_NMSUB rd, rs1, rs2, rs3 -> .insn r NMSUB, 0x0, 0x0, rd, rs1, rs2, rs3
.macro  cus_add_rs3_nmsub rd, rs1, rs2, rs3
    .insn r NMSUB, 0x0, 0x0, \rd, \rs1, \rs2, \rs3
.endm

# CUS_MAC rd, rs1, rs2, rs3 -> rd = (rs1 * rs2) + rs3
# Integer multiply-accumulate, low 32/64 bits. .insn r MADD, 0x1, 0x0, rd, rs1, rs2, rs3
.macro  cus_mac rd, rs1, rs2, rs3
    .insn r MADD, 0x1, 0x0, \rd, \rs1, \rs2, \rs3
.endm

# CUS_DELAY rd, rs1, lat -> rd = rs1 after (1<<lat) engine cycles (pure latency
# probe). lat in {0..4} -> 1,2,4,8,16 cycles, encoded in funct7[2:0]
# (funct7[6:3]=0 is the fixed base). lat 5 -> 32 cycles; lat 6 and 7 -> 1 cycle
# (the engine's 6-bit stage counter wraps). CUSTOM-3 opcode, funct3 = 0x2. rs2
# field is unused (x0); the coprocessor reads only rs1.
.macro  cus_delay rd, rs1, lat
    .insn r CUSTOM_3, 0x2, \lat, \rd, \rs1, x0
.endm

# CUS_CDFG_DEMO rd, rs1, rs2, rs3, lat -> rd = ((rs1 * rs2) + rs3) ^ (rs1 + rs3)
# executed by the CDFG engine as three stages (stage 1 runs the two parallel
# paths), each (1<<lat) cycles. lat in {0..3} -> 1,2,4,8 cycles per stage,
# encoded in funct2[1:0]. MADD opcode (R4-type), funct3 = 0x2 (distinct from
# cus_mac's funct3 = 0x1). Requires NrRgprPorts = 3 so rs3 is forwarded.
.macro  cus_cdfg_demo rd, rs1, rs2, rs3, lat
    .insn r MADD, 0x2, \lat, \rd, \rs1, \rs2, \rs3
.endm

# Class-encoded forms of the CDFG instructions (AutoISA Direct-CI Phase 2,
# config/cdfg/cdfg_table.yaml): one opcode class, NMADD, with the CDFG id in
# funct3 and the parameters in instr[31:25]. Same operands and results as the
# legacy macros above, which stay valid (they are the table's legacy aliases).
# Named <mnemonic>_cls; their .insn lines are the templates printed by
# `python3 util/gen_cdfg_cfg.py --list`, and util/test_gen_cdfg_cfg.py checks
# that every CDFG in the table has one that assembles to its class encoding.
#
# CUS_DELAY_CLS rd, rs1, lat -> id 1; lat in funct7[2:0], funct7[6:3] = 0.
# The rs3 field (instr[31:27]) is x0 or, for lat >= 4, x1; the coprocessor
# reports it as not read, so the core does not wait for it.
.macro  cus_delay_cls rd, rs1, lat
    .insn r NMADD, 0x1, \lat, \rd, \rs1, x0
.endm

# CUS_CDFG_DEMO_CLS rd, rs1, rs2, rs3, lat -> id 2; lat in funct2 (R4 form).
.macro  cus_cdfg_demo_cls rd, rs1, rs2, rs3, lat
    .insn r NMADD, 0x2, \lat, \rd, \rs1, \rs2, \rs3
.endm

# CUS_VARMUL_CLS rd, rs1, rs2 -> id 3, rd = rs1 * rs2 in max(1, bitlen(rs2))
# engine cycles. No parameters: instr[31:25] must be 0, or it is illegal. Class
# encoding only (no legacy alias).
.macro  cus_varmul_cls rd, rs1, rs2
    .insn r NMADD, 0x3, 0x0, \rd, \rs1, \rs2
.endm

# CUS_ADD_RS3_RTYPE rs1, rs2, rs3 -> .insn r CUSTOM_3, 0x1, 0x4, rs3, rs1, rs2
# rs3 = rs1 + rs2 + rs3: rs3 sits in the rd field, which also receives the result
# (ADD_RS3_R in cvxif_instr_pkg.sv: CUSTOM-3, funct3 = 001, funct7 = 0000100). With
# rs3 = zero the result is dropped. Upstream wrote the result to a fixed x10 instead;
# Phase-2 decision 15 (step R.4) changed that. Until 2026-12 this macro emitted the
# MADD opcode (upstream #2756), which the coprocessor decodes as cus_mac with x1 as rs3.
.macro  cus_add_rs3_rtype rs1, rs2, rs3
    .insn r CUSTOM_3, 0x1, 0x4, \rs3, \rs1, \rs2
.endm

# CUS_CNOP -> .insn cr 0x0, 0xe, x0, x0
.macro  cus_cnop
    .insn cr 0x0, 0xe, x0, x0
.endm

# CUS_CADD rs1, rs2 -> .insn cr 0x0, 0xf, rs1, rs2
.macro  cus_cadd rs1, rs2
    .insn cr 0x0, 0xf, \rs1, \rs2
.endm