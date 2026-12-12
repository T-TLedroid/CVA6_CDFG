// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// autoisa_direct_ci_table.c
//
// Randomized functional correctness of every CDFG in config/cdfg/cdfg_table.yaml
// through the full CVA6 core (AutoISA Direct-CI Phase 2, step 13b, decision 22),
// against the C reference generated from the same table. A new CDFG is covered
// here without editing this file: the table, the instruction encodings
// (cdfg_exec) and the reference (cdfg_ref_result) all come from the generated
// header cvxif_cdfg_ref.h (python3 util/gen_cdfg_cfg.py).
//
// For every CDFG and every legal parameter value:
//   * the corner operands 0, 1, all-ones and the top bit on each register the
//     CDFG reads, in every combination (the others get random values);
//   * 8 draws whose bit length is uniform over 0..32 on each register (a uniform
//     32-bit value almost always has 31 or 32 bits, which would hide a CDFG
//     whose latency or result depends on the bit length, like varmul).
// Per legal parameter combination 4^n + 8 jobs, n = the registers the CDFG reads
// (408 jobs with the three CDFGs of Phase 2). Values only: the latencies are checked
// by the directed tests (their CSVs against the table, util/test_gen_cdfg_cfg.py),
// the provider contract testbench and the engine unit testbench.
//
// 32-bit targets without the F extension only (cv32a65x, cv32a60x): the class
// opcode, NMADD, runs on the FPU where there is one (Phase-2 decision 12).
// Built/run on the bare-metal Verilator harness (crt.S + syscalls.c), as
// autoisa_direct_ci_varmul.c. Pass/fail is the tohost exit code: 0, or 100 plus
// the number of wrong results (at most 99 counted).

#include <stdint.h>
#include "cvxif_cdfg_ref.h"

static uint32_t lcg = 0x13579bdfu;

static uint32_t next(void) {
    lcg = lcg * 1664525u + 1013904223u;
    return lcg;
}

// A 32-bit value whose bit length is uniform over 0..32.
static cdfg_reg_t bl_draw(void) {
    uint32_t bl = (next() >> 8) % 33u;
    uint32_t r = next();
    if (bl == 0u)
        return 0u;
    if (bl == 32u)
        return r | 0x80000000u;
    return (r & ((1u << bl) - 1u)) | (1u << (bl - 1u));
}

static const cdfg_reg_t corner[4] = {0u, 1u, (cdfg_reg_t)~(cdfg_reg_t)0u,
                                     (cdfg_reg_t)1u << (CDFG_XLEN - 1)};

static uint32_t fails;

static void job(unsigned idx, unsigned k, cdfg_reg_t a, cdfg_reg_t b, cdfg_reg_t c) {
    cdfg_reg_t rd = cdfg_exec(idx, k, a, b, c);
    if (rd != cdfg_ref_result(idx, a, b, c, cdfg_param_val(idx, k)))
        fails++;
}

int main(void) {
    for (unsigned idx = 0; idx < CDFG_NB; idx++) {
        unsigned rr = cdfg_register_read(idx);
        for (unsigned k = 0; k < cdfg_nb_param_vals(idx); k++) {
            // corners: 4 values on each register read, 1 pass for the others
            for (unsigned i1 = 0; i1 < ((rr & 1u) ? 4u : 1u); i1++)
                for (unsigned i2 = 0; i2 < ((rr & 2u) ? 4u : 1u); i2++)
                    for (unsigned i3 = 0; i3 < ((rr & 4u) ? 4u : 1u); i3++)
                        job(idx, k, (rr & 1u) ? corner[i1] : next(),
                            (rr & 2u) ? corner[i2] : next(), (rr & 4u) ? corner[i3] : next());
            for (unsigned n = 0; n < 8u; n++)
                job(idx, k, bl_draw(), bl_draw(), bl_draw());
        }
    }
    return fails ? (int)(100u + (fails > 99u ? 99u : fails)) : 0;
}
