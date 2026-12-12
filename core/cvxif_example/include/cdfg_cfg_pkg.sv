// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// GENERATED FILE -- DO NOT EDIT.
// Source : config/cdfg/cdfg_table.yaml
// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)
//
// AutoISA Direct-CI CDFG configuration table (Phase 2). One entry per CDFG the
// Direct-CI engine can execute; decode, dispatch and tracing are driven by it.
//
// Class encoding: opcode NMADD (7'b1001111), cdfg_id = instr[14:12],
// parameters = instr[31:25] (only instr[26:25] when rs3 is an operand).
// Reserved ids: 0.
//
//   id  name        provider          operands       params
//   1   delay       cdfg_prov_delay   rs1            lat_sel[3]
//   2   cdfg_demo   cdfg_prov_demo    rs1,rs2,rs3    lat_sel[2]
//   3   varmul      cdfg_prov_varmul  rs1,rs2        -

package cdfg_cfg_pkg;

  localparam int unsigned CdfgIdWidth = 3;
  localparam int unsigned CdfgParamWidth = 7;
  localparam int unsigned CdfgStatusWidth = 1;
  localparam int unsigned NbCdfg = 3;
  localparam int unsigned CdfgIdxWidth = 2;
  localparam logic [6:0] CdfgClassOpcode = 7'b1001111;  // NMADD

  typedef logic [CdfgIdWidth-1:0] cdfg_id_t;
  typedef logic [CdfgIdxWidth-1:0] cdfg_idx_t;
  typedef logic [CdfgParamWidth-1:0] cdfg_param_t;

  // Stable identity of each CDFG (the value of the instruction's id field).
  localparam cdfg_id_t CDFG_ID_DELAY = 3'd1;
  localparam cdfg_id_t CDFG_ID_CDFG_DEMO = 3'd2;
  localparam cdfg_id_t CDFG_ID_VARMUL = 3'd3;

  // Position of each CDFG in CdfgCfg (dense; used to index the providers).
  localparam int unsigned CDFG_IDX_DELAY = 0;
  localparam int unsigned CDFG_IDX_CDFG_DEMO = 1;
  localparam int unsigned CDFG_IDX_VARMUL = 2;

  typedef struct packed {
    cdfg_id_t    id;
    logic [31:0] instr;          // class encoding: (instr_i & mask) == instr
    logic [31:0] mask;
    logic        has_alias;      // a Phase-1 encoding also decodes to this CDFG
    logic [31:0] alias_instr;
    logic [31:0] alias_mask;
    logic [2:0]  register_read;  // {rs3, rs2, rs1}
    logic        writeback;
    cdfg_param_t param_mask;     // valid bits of instr[31:25]
    logic [3:0]  param_width;
    logic [3:0]  status_width;
  } cdfg_cfg_t;

  localparam cdfg_cfg_t CdfgCfg[NbCdfg] = '{
      '{
          // [0] cus_delay -> cdfg_prov_delay
          //   Pure latency probe, rd = rs1 after (1 << lat_sel) engine cycles; lat_sel 6 and 7
          //   take one cycle.
          //   rd      = a
          //   latency = 1 << lat_sel if lat_sel <= 5 else 1
          //   .insn r NMADD, 0x1, lat_sel, rd, rs1, x0
          id: 3'd1,
          instr: 32'b00000_00_00000_00000_0_01_00000_1001111,
          mask: 32'b11110_00_00000_00000_1_11_00000_1111111,
          has_alias: 1'b1,
          alias_instr: 32'b00000_00_00000_00000_0_10_00000_1111011,
          alias_mask: 32'b11110_00_00000_00000_1_11_00000_1111111,
          register_read: 3'b001,
          writeback: 1'b1,
          param_mask: 7'b0000111,
          param_width: 4'd3,
          status_width: 4'd0
      },
      '{
          // [1] cus_cdfg_demo -> cdfg_prov_demo
          //   Three-stage demo graph, rd = ((rs1 * rs2) + rs3) ^ (rs1 + rs3); each stage takes (1
          //   << lat_sel) engine cycles.
          //   rd      = ((a * b) + c) ^ (a + c)
          //   latency = 3 * (1 << lat_sel)
          //   .insn r NMADD, 0x2, lat_sel, rd, rs1, rs2, rs3
          id: 3'd2,
          instr: 32'b00000_00_00000_00000_0_10_00000_1001111,
          mask: 32'b00000_00_00000_00000_1_11_00000_1111111,
          has_alias: 1'b1,
          alias_instr: 32'b00000_00_00000_00000_0_10_00000_1000011,
          alias_mask: 32'b00000_00_00000_00000_1_11_00000_1111111,
          register_read: 3'b111,
          writeback: 1'b1,
          param_mask: 7'b0000011,
          param_width: 4'd2,
          status_width: 4'd0
      },
      '{
          // [2] cus_varmul -> cdfg_prov_varmul
          //   Early-terminating shift-add multiply, rd = rs1 * rs2 (low XLEN bits); one bit of rs2
          //   per engine cycle, ending after its highest set bit. The first CDFG whose latency
          //   depends on operand data.
          //   rd      = a * b
          //   latency = bitlen(b) if b != 0 else 1
          //   .insn r NMADD, 0x3, 0, rd, rs1, rs2
          id: 3'd3,
          instr: 32'b00000_00_00000_00000_0_11_00000_1001111,
          mask: 32'b11111_11_00000_00000_1_11_00000_1111111,
          has_alias: 1'b0,
          alias_instr: 32'b00000_00_00000_00000_0_00_00000_0000000,
          alias_mask: 32'b00000_00_00000_00000_0_00_00000_0000000,
          register_read: 3'b011,
          writeback: 1'b1,
          param_mask: 7'b0000000,
          param_width: 4'd0,
          status_width: 4'd0
      }
  };

  typedef struct packed {
    logic        hit;       // the instruction is one of the configured CDFGs
    logic        is_alias;  // matched through a Phase-1 legacy encoding
    cdfg_idx_t   idx;       // index into CdfgCfg
    cdfg_id_t    id;
    cdfg_param_t param;     // instr[31:25] & param_mask
  } cdfg_dec_t;

  // Decode an instruction against the table. Encodings never overlap (checked
  // by the generator), so at most one entry matches.
  function automatic cdfg_dec_t cdfg_decode(input logic [31:0] instr);
    cdfg_dec_t d;
    d = '0;
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      if (((instr & CdfgCfg[i].mask) == CdfgCfg[i].instr) ||
          (CdfgCfg[i].has_alias &&
           ((instr & CdfgCfg[i].alias_mask) == CdfgCfg[i].alias_instr))) begin
        d.hit      = 1'b1;
        d.is_alias = ((instr & CdfgCfg[i].mask) != CdfgCfg[i].instr);
        d.idx      = cdfg_idx_t'(i);
        d.id       = CdfgCfg[i].id;
        d.param    = instr[31:25] & CdfgCfg[i].param_mask;
      end
    end
    return d;
  endfunction

`ifndef SYNTHESIS
  // Name printed by the event trace (matches the Phase-1 opcode names).
  function automatic string cdfg_name(input cdfg_id_t id);
    case (id)
      CDFG_ID_DELAY: return "DELAY";
      CDFG_ID_CDFG_DEMO: return "CDFG_DEMO";
      CDFG_ID_VARMUL: return "VARMUL";
      default: return "UNKNOWN";
    endcase
  endfunction
`endif

endpackage
