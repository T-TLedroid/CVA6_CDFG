// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// GENERATED FILE -- DO NOT EDIT.
// Source : config/cdfg/cdfg_table.yaml
// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)
//
// AutoISA Direct-CI class-encoded CDFG instructions for assembly tests (Phase 2).
// Included by cvxif_macros.h. One macro per CDFG, <mnemonic>_cls with the
// arguments rd, the operand registers, the parameters; its .insn line is the
// template `python3 util/gen_cdfg_cfg.py --list` prints, and
// util/test_gen_cdfg_cfg.py checks that it assembles to the class encoding:
// opcode NMADD, the CDFG id in instr[14:12], the parameters in instr[31:25]
// (instr[26:25] when rs3 is an operand). For a CDFG that does not read rs3,
// instr[31:27] holds parameter bits or zero; the coprocessor reports rs3 as not
// read, so the core does not wait for that register.
//
//   id  macro                arguments
//   1   cus_delay_cls        rd, rs1, lat_sel
//   2   cus_cdfg_demo_cls    rd, rs1, rs2, rs3, lat_sel
//   3   cus_varmul_cls       rd, rs1, rs2

#ifndef CVXIF_CDFG_MACROS_H
#define CVXIF_CDFG_MACROS_H

// cus_delay_cls rd, rs1, lat_sel -> CDFG 1 (delay)
//   Pure latency probe, rd = rs1 after (1 << lat_sel) engine cycles; lat_sel 6 and 7
//   take one cycle.
//   rd      = a
//   latency = 1 << lat_sel if lat_sel <= 5 else 1
.macro cus_delay_cls rd, rs1, lat_sel
    .insn r NMADD, 0x1, \lat_sel, \rd, \rs1, x0
.endm

// cus_cdfg_demo_cls rd, rs1, rs2, rs3, lat_sel -> CDFG 2 (cdfg_demo)
//   Three-stage demo graph, rd = ((rs1 * rs2) + rs3) ^ (rs1 + rs3); each stage takes
//   (1 << lat_sel) engine cycles.
//   rd      = ((a * b) + c) ^ (a + c)
//   latency = 3 * (1 << lat_sel)
.macro cus_cdfg_demo_cls rd, rs1, rs2, rs3, lat_sel
    .insn r NMADD, 0x2, \lat_sel, \rd, \rs1, \rs2, \rs3
.endm

// cus_varmul_cls rd, rs1, rs2 -> CDFG 3 (varmul)
//   Early-terminating shift-add multiply, rd = rs1 * rs2 (low XLEN bits); one bit of
//   rs2 per engine cycle, ending after its highest set bit. The first CDFG whose
//   latency depends on operand data.
//   rd      = a * b
//   latency = bitlen(b) if b != 0 else 1
.macro cus_varmul_cls rd, rs1, rs2
    .insn r NMADD, 0x3, 0, \rd, \rs1, \rs2
.endm

// Class ids that no CDFG uses (neither reserved nor in the table): an instruction
// with one of them is illegal (cvxif_cdfg_class_illegal.S checks each).
#define CDFG_NB_FREE_IDS 4
#define CDFG_FREE_IDS 0x4, 0x5, 0x6, 0x7

#endif  // CVXIF_CDFG_MACROS_H
