// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// GENERATED FILE -- DO NOT EDIT.
// Source : config/cdfg/cdfg_table.yaml
// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)
//
// AutoISA Direct-CI CDFG reference model in C for the full-core tests (Phase 2,
// decision 22): the table's `reference` and `latency` expressions as functions,
// with the API of the testbench package cdfg_ref_pkg.sv (without its xlen
// argument), and cdfg_exec(), which issues a CDFG through the core. Register
// arithmetic modulo 2^CDFG_XLEN (default __riscv_xlen), latency too (decision 19);
// util/test_gen_cdfg_cfg.py compares it with the generator's eval_expr() at XLEN
// 32 and 64, and the encodings of cdfg_exec() with the table.
//
//   idx  name        reference / latency
//   0    delay       rd = a
//                    latency = 1 << lat_sel if lat_sel <= 5 else 1
//   1    cdfg_demo   rd = ((a * b) + c) ^ (a + c)
//                    latency = 3 * (1 << lat_sel)
//   2    varmul      rd = a * b
//                    latency = bitlen(b) if b != 0 else 1

#ifndef CVXIF_CDFG_REF_H
#define CVXIF_CDFG_REF_H

#include <stdint.h>

#ifndef CDFG_XLEN
#  ifdef __riscv_xlen
#    define CDFG_XLEN __riscv_xlen
#  else
#    error "define CDFG_XLEN (32 or 64)"
#  endif
#endif
#if CDFG_XLEN == 64
typedef uint64_t cdfg_reg_t;
#elif CDFG_XLEN == 32
typedef uint32_t cdfg_reg_t;
#else
#  error "CDFG_XLEN must be 32 or 64"
#endif

#define CDFG_NB 3
#define CDFG_IDX_DELAY 0
#define CDFG_IDX_CDFG_DEMO 1
#define CDFG_IDX_VARMUL 2

// x << s and x >> s, 0 for a shift by CDFG_XLEN or more (as eval_expr and SV).
static inline cdfg_reg_t cdfg_shl(cdfg_reg_t x, cdfg_reg_t s) {
    return s >= CDFG_XLEN ? 0 : (cdfg_reg_t)(x << s);
}
static inline cdfg_reg_t cdfg_shr(cdfg_reg_t x, cdfg_reg_t s) {
    return s >= CDFG_XLEN ? 0 : (cdfg_reg_t)(x >> s);
}
// The number of bits needed to write x, 0 for 0 (the table's bitlen()).
static inline cdfg_reg_t cdfg_bitlen(cdfg_reg_t x) {
    cdfg_reg_t n = 0;
    while (x) { n++; x >>= 1; }
    return n;
}

// The trace name of a CDFG (what the [cdfg] event lines print).
static inline const char *cdfg_name(unsigned idx) {
    switch (idx) {
    case CDFG_IDX_DELAY: return "DELAY";
    case CDFG_IDX_CDFG_DEMO: return "CDFG_DEMO";
    case CDFG_IDX_VARMUL: return "VARMUL";
    default: return "UNKNOWN";
    }
}

// The registers a CDFG reads, {rs3, rs2, rs1} (bit 0 = rs1).
static inline unsigned cdfg_register_read(unsigned idx) {
    switch (idx) {
    case CDFG_IDX_DELAY: return 0x1u;
    case CDFG_IDX_CDFG_DEMO: return 0x7u;
    case CDFG_IDX_VARMUL: return 0x3u;
    default: return 0u;
    }
}

// The legal parameter-field values of a CDFG: cdfg_param_val(idx, k) for
// k < cdfg_nb_param_vals(idx) (the product of each parameter's values).
static inline unsigned cdfg_nb_param_vals(unsigned idx) {
    switch (idx) {
    case CDFG_IDX_DELAY: return 8u;
    case CDFG_IDX_CDFG_DEMO: return 4u;
    case CDFG_IDX_VARMUL: return 1u;
    default: return 0u;
    }
}
static inline unsigned cdfg_param_val(unsigned idx, unsigned k) {
    switch (idx) {
    case CDFG_IDX_DELAY: {
        static const unsigned v[8] = {0x0u, 0x1u, 0x2u, 0x3u, 0x4u, 0x5u, 0x6u, 0x7u};
        return k < 8u ? v[k] : 0u;
    }
    case CDFG_IDX_CDFG_DEMO: {
        static const unsigned v[4] = {0x0u, 0x1u, 0x2u, 0x3u};
        return k < 4u ? v[k] : 0u;
    }
    case CDFG_IDX_VARMUL: {
        static const unsigned v[1] = {0x0u};
        return k < 1u ? v[k] : 0u;
    }
    default: return 0u;
    }
}

// The value a CDFG writes to rd, modulo 2^CDFG_XLEN. rs1..rs3 are the operand
// registers, param the parameter field as the engine passes it to the provider.
static inline cdfg_reg_t cdfg_ref_result(unsigned idx, cdfg_reg_t rs1, cdfg_reg_t rs2,
                                         cdfg_reg_t rs3, unsigned param) {
    (void)rs1; (void)rs2; (void)rs3; (void)param;
    switch (idx) {
    case CDFG_IDX_DELAY:  /* delay: a */
        return rs1;
    case CDFG_IDX_CDFG_DEMO:  /* cdfg_demo: ((a * b) + c) ^ (a + c) */
        return ((cdfg_reg_t)(((cdfg_reg_t)(((cdfg_reg_t)(rs1 * rs2)) + rs3)) ^ ((cdfg_reg_t)(rs1 + rs3))));
    case CDFG_IDX_VARMUL:  /* varmul: a * b */
        return ((cdfg_reg_t)(rs1 * rs2));
    default: return 0;
    }
}

// Engine cycles from dispatch to done for one job; the same arguments.
static inline cdfg_reg_t cdfg_ref_latency(unsigned idx, cdfg_reg_t rs1, cdfg_reg_t rs2,
                                          cdfg_reg_t rs3, unsigned param) {
    (void)rs1; (void)rs2; (void)rs3; (void)param;
    switch (idx) {
    case CDFG_IDX_DELAY:  /* delay: 1 << lat_sel if lat_sel <= 5 else 1 */
        return ((((cdfg_reg_t)((param >> 0) & 0x7u)) <= ((cdfg_reg_t)0x5ULL)) ? cdfg_shl(((cdfg_reg_t)0x1ULL), ((cdfg_reg_t)((param >> 0) & 0x7u))) : ((cdfg_reg_t)0x1ULL));
    case CDFG_IDX_CDFG_DEMO:  /* cdfg_demo: 3 * (1 << lat_sel) */
        return ((cdfg_reg_t)(((cdfg_reg_t)0x3ULL) * cdfg_shl(((cdfg_reg_t)0x1ULL), ((cdfg_reg_t)((param >> 0) & 0x3u)))));
    case CDFG_IDX_VARMUL:  /* varmul: bitlen(b) if b != 0 else 1 */
        return ((rs2 != ((cdfg_reg_t)0x0ULL)) ? cdfg_bitlen(rs2) : ((cdfg_reg_t)0x1ULL));
    default: return 0;
    }
}

#ifdef __riscv
// Issue CDFG idx with its k-th legal parameter value (cdfg_param_val(idx, k))
// through the core and return rd (0 for an unknown idx or k). Registers the
// CDFG does not read are not used. Opcode NMADD: the class runs on targets
// without the F extension (Phase-2 decision 12).
static inline cdfg_reg_t cdfg_exec(unsigned idx, unsigned k, cdfg_reg_t rs1,
                                   cdfg_reg_t rs2, cdfg_reg_t rs3) {
    cdfg_reg_t rd = 0;
    (void)rs1; (void)rs2; (void)rs3;
    switch (idx) {
    case CDFG_IDX_DELAY:
        switch (k) {
        case 0: __asm__ volatile(".insn r NMADD, 0x1, 0x0, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        case 1: __asm__ volatile(".insn r NMADD, 0x1, 0x1, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        case 2: __asm__ volatile(".insn r NMADD, 0x1, 0x2, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        case 3: __asm__ volatile(".insn r NMADD, 0x1, 0x3, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        case 4: __asm__ volatile(".insn r NMADD, 0x1, 0x4, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        case 5: __asm__ volatile(".insn r NMADD, 0x1, 0x5, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        case 6: __asm__ volatile(".insn r NMADD, 0x1, 0x6, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        case 7: __asm__ volatile(".insn r NMADD, 0x1, 0x7, %0, %1, x0" : "=r"(rd) : "r"(rs1) : "memory"); break;
        default: break;
        }
        break;
    case CDFG_IDX_CDFG_DEMO:
        switch (k) {
        case 0: __asm__ volatile(".insn r NMADD, 0x2, 0x0, %0, %1, %2, %3" : "=r"(rd) : "r"(rs1), "r"(rs2), "r"(rs3) : "memory"); break;
        case 1: __asm__ volatile(".insn r NMADD, 0x2, 0x1, %0, %1, %2, %3" : "=r"(rd) : "r"(rs1), "r"(rs2), "r"(rs3) : "memory"); break;
        case 2: __asm__ volatile(".insn r NMADD, 0x2, 0x2, %0, %1, %2, %3" : "=r"(rd) : "r"(rs1), "r"(rs2), "r"(rs3) : "memory"); break;
        case 3: __asm__ volatile(".insn r NMADD, 0x2, 0x3, %0, %1, %2, %3" : "=r"(rd) : "r"(rs1), "r"(rs2), "r"(rs3) : "memory"); break;
        default: break;
        }
        break;
    case CDFG_IDX_VARMUL:
        switch (k) {
        case 0: __asm__ volatile(".insn r NMADD, 0x3, 0x0, %0, %1, %2" : "=r"(rd) : "r"(rs1), "r"(rs2) : "memory"); break;
        default: break;
        }
        break;
    default: break;
    }
    return rd;
}
#endif  // __riscv

#endif  // CVXIF_CDFG_REF_H
