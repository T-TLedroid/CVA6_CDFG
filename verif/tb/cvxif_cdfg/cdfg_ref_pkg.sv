// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// GENERATED FILE -- DO NOT EDIT.
// Source : config/cdfg/cdfg_table.yaml
// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)
//
// AutoISA Direct-CI CDFG reference model for testbenches (Phase 2, decision 18):
// each CDFG's `reference` and `latency` expressions from the table as functions.
// They compute what the generator's eval_expr() computes, register arithmetic
// modulo 2^xlen (xlen 1..64; latency too, decision 19); a generator test checks
// them against it in Verilator. Never part of the core build.
//
//   idx  name        reference / latency
//   0    delay       rd = a
//                    latency = 1 << lat_sel if lat_sel <= 5 else 1
//   1    cdfg_demo   rd = ((a * b) + c) ^ (a + c)
//                    latency = 3 * (1 << lat_sel)
//   2    varmul      rd = a * b
//                    latency = bitlen(b) if b != 0 else 1

package cdfg_ref_pkg;

  // x modulo 2^xlen.
  function automatic logic [63:0] cdfg_w(input logic [63:0] x, input int unsigned xlen);
    return (xlen >= 64) ? x : (x & ((64'd1 << xlen) - 64'd1));
  endfunction

  // The number of bits needed to write x, 0 for 0 (the table's bitlen()).
  function automatic logic [63:0] cdfg_bitlen(input logic [63:0] x);
    for (int i = 63; i >= 0; i--) if (x[i]) return 64'(i + 1);
    return 64'd0;
  endfunction

  // The value a CDFG writes to rd, modulo 2^xlen. rs1..rs3 are the operand
  // registers, param the parameter field as the engine passes it to the provider.
  function automatic logic [63:0] cdfg_ref_result(
      input int unsigned idx, input logic [63:0] rs1, rs2, rs3,
      input cdfg_cfg_pkg::cdfg_param_t param, input int unsigned xlen);
    case (idx)
      cdfg_cfg_pkg::CDFG_IDX_DELAY:  // delay: a
        return cdfg_w(rs1, xlen);
      cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO:  // cdfg_demo: ((a * b) + c) ^ (a + c)
        return cdfg_w(cdfg_w(cdfg_w(cdfg_w(rs1, xlen) * cdfg_w(rs2, xlen), xlen) + cdfg_w(rs3, xlen), xlen) ^ cdfg_w(cdfg_w(rs1, xlen) + cdfg_w(rs3, xlen), xlen), xlen);
      cdfg_cfg_pkg::CDFG_IDX_VARMUL:  // varmul: a * b
        return cdfg_w(cdfg_w(rs1, xlen) * cdfg_w(rs2, xlen), xlen);
      default: return '0;
    endcase
  endfunction

  // Engine cycles from dispatch to done for one job; the same arguments.
  function automatic logic [63:0] cdfg_ref_latency(
      input int unsigned idx, input logic [63:0] rs1, rs2, rs3,
      input cdfg_cfg_pkg::cdfg_param_t param, input int unsigned xlen);
    case (idx)
      cdfg_cfg_pkg::CDFG_IDX_DELAY:  // delay: 1 << lat_sel if lat_sel <= 5 else 1
        return ((cdfg_w(64'(param[2:0]), xlen) <= cdfg_w(64'h5, xlen)) ? cdfg_w(cdfg_w(64'h1, xlen) << cdfg_w(64'(param[2:0]), xlen), xlen) : cdfg_w(64'h1, xlen));
      cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO:  // cdfg_demo: 3 * (1 << lat_sel)
        return cdfg_w(cdfg_w(64'h3, xlen) * cdfg_w(cdfg_w(64'h1, xlen) << cdfg_w(64'(param[1:0]), xlen), xlen), xlen);
      cdfg_cfg_pkg::CDFG_IDX_VARMUL:  // varmul: bitlen(b) if b != 0 else 1
        return ((cdfg_w(rs2, xlen) != cdfg_w(64'h0, xlen)) ? cdfg_w(cdfg_bitlen(cdfg_w(rs2, xlen)), xlen) : cdfg_w(64'h1, xlen));
      default: return '0;
    endcase
  endfunction

  // The legal parameter-field values of a CDFG: cdfg_param_val(idx, k) for
  // k < cdfg_nb_param_vals(idx) (the product of each parameter's values).
  function automatic int unsigned cdfg_nb_param_vals(input int unsigned idx);
    case (idx)
      cdfg_cfg_pkg::CDFG_IDX_DELAY: return 8;
      cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO: return 4;
      cdfg_cfg_pkg::CDFG_IDX_VARMUL: return 1;
      default: return 0;
    endcase
  endfunction

  function automatic cdfg_cfg_pkg::cdfg_param_t cdfg_param_val(input int unsigned idx,
                                                               input int unsigned k);
    case (idx)
      cdfg_cfg_pkg::CDFG_IDX_DELAY: begin
        cdfg_cfg_pkg::cdfg_param_t v[8];
        v = '{7'h0, 7'h1, 7'h2, 7'h3, 7'h4, 7'h5, 7'h6, 7'h7};
        return v[k];
      end
      cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO: begin
        cdfg_cfg_pkg::cdfg_param_t v[4];
        v = '{7'h0, 7'h1, 7'h2, 7'h3};
        return v[k];
      end
      cdfg_cfg_pkg::CDFG_IDX_VARMUL: begin
        cdfg_cfg_pkg::cdfg_param_t v[1];
        v = '{7'h0};
        return v[k];
      end
      default: return '0;
    endcase
  endfunction

endpackage
