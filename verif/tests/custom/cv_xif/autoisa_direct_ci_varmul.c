// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// autoisa_direct_ci_varmul.c
//
// Randomized functional correctness of cus_varmul (CDFG id 3 in
// config/cdfg/cdfg_table.yaml; AutoISA Direct-CI Phase 2, step 9) through the
// full CVA6 core, against the C reference a * b (low 32 bits).
//
//   cus_varmul_cls rd, rs1, rs2 -> rd = rs1 * rs2, in max(1, bitlen(rs2)) cycles
//
// The latency depends on rs2's bit length, and a uniform random 32-bit rs2
// almost always has 31 or 32 bits. So rs2 is drawn per bit length: every length
// 0..32, five vectors each (165), with random bits below the top one; rs1 is
// uniform. This test checks values only. The cycle counts are checked by the
// directed test cvxif_cdfg_varmul.S (its latency against the table, in
// util/test_gen_cdfg_cfg.py), the provider contract testbench and the engine
// unit testbench.
//
// Built/run on the bare-metal Verilator harness (crt.S + syscalls.c), as
// autoisa_direct_ci_correctness.c. Pass/fail is the tohost exit code: 0, or the
// number of wrong results plus 100 (1 and 2: the directed checks).

#include <stdint.h>

// cus_varmul_cls: .insn r NMADD (0x4f), funct3 = 0x3 (CDFG id 3), funct7 = 0
// (varmul has no parameters; any other funct7 is illegal).
#define CUS_VARMUL(rd, rs1, rs2)                                      \
    asm volatile(".insn r 0x4f, 0x3, 0x0, %0, %1, %2"                 \
                 : "=r"(rd) : "r"(rs1), "r"(rs2) : "memory")

static uint32_t lcg = 0x2468ace1u;

static uint32_t next(void) {
    lcg = lcg * 1664525u + 1013904223u;
    return lcg;
}

int main(void) {
    uint32_t a, b, r, rd;
    uint32_t fails = 0;

    // ---- directed sanity ----
    CUS_VARMUL(rd, 6u, 7u);
    if (rd != 42u) return 1;
    CUS_VARMUL(rd, 0xffffffffu, 0xffffffffu);
    if (rd != 1u) return 2;

    // ---- randomized: 33 bit lengths x 5 vectors = 165 ----
    for (uint32_t bl = 0; bl <= 32; bl++) {
        for (int i = 0; i < 5; i++) {
            a = next();
            r = next();
            if (bl == 0)
                b = 0u;
            else if (bl == 32)
                b = r | 0x80000000u;
            else
                b = (r & ((1u << bl) - 1u)) | (1u << (bl - 1u));
            CUS_VARMUL(rd, a, b);
            if (rd != a * b) fails++;
        }
    }

    return fails ? (int)(100u + fails) : 0;
}
