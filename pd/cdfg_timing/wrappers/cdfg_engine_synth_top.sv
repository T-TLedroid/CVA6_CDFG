// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Synthesis top for pd/cdfg_timing: the whole Direct-CI CDFG engine
// (cdfg_engine.sv -> cdfg_dispatch.sv -> cdfg_prov_bank.sv -> every provider),
// fed the way core/cvxif_example/cvxif_example_coprocessor.sv feeds it:
// the job's table index, id and parameter field come from
// cdfg_cfg_pkg::cdfg_decode() of the offloaded instruction word.
//
// Type parameters are those of the engine testbenches
// (verif/tb/cvxif_cdfg/cdfg_engine_equiv_tb.sv), with three register operands.
// In the coprocessor, issue_valid_i is cdfg_push (an AND of the CV-X-IF
// handshake and the Phase-1 decoder) and instr_i, registers_i, commit_* and
// result_ready_i arrive from the core in the same cycle, so paths that start at
// an input of this wrapper are only the coprocessor's part of a longer path.
// Synthesis only; not part of any simulation build.

module cdfg_engine_synth_top #(
    parameter int unsigned XLEN = 32
) (
    input  logic                 clk_i,
    input  logic                 rst_ni,
    // issue
    input  logic                 issue_valid_i,
    input  logic [31:0]          instr_i,
    input  logic [0:0]           hartid_i,
    input  logic [4:0]           id_i,
    input  logic [4:0]           rd_i,
    input  logic [2:0][XLEN-1:0] registers_i,
    // commit
    input  logic                 commit_valid_i,
    input  logic [0:0]           commit_hartid_i,
    input  logic [4:0]           commit_id_i,
    input  logic                 commit_kill_i,
    // result
    input  logic                 result_ready_i,
    output logic                 queue_free_o,
    output logic                 result_valid_o,
    output logic [0:0]           result_hartid_o,
    output logic [4:0]           result_id_o,
    output logic [XLEN-1:0]      result_data_o,
    output logic [4:0]           result_rd_o,
    output logic                 result_we_o
);

  typedef logic [0:0] hartid_t;
  typedef logic [4:0] id_t;
  typedef logic [2:0][XLEN-1:0] registers_t;
  typedef struct packed {
    hartid_t hartid;
    id_t     id;
    logic    commit_kill;
  } x_commit_t;

  cdfg_cfg_pkg::cdfg_dec_t cdfg_dec;
  assign cdfg_dec = cdfg_cfg_pkg::cdfg_decode(instr_i);

  x_commit_t commit;
  assign commit = '{hartid: commit_hartid_i, id: commit_id_i, commit_kill: commit_kill_i};

  cdfg_engine #(
      .NrRgprPorts(3),
      .XLEN       (XLEN),
      .hartid_t   (hartid_t),
      .id_t       (id_t),
      .registers_t(registers_t),
      .x_commit_t (x_commit_t)
  ) i_cdfg_engine (
      .clk_i          (clk_i),
      .rst_ni         (rst_ni),
      .issue_valid_i  (issue_valid_i),
      .cdfg_idx_i     (cdfg_dec.idx),
      .cdfg_id_i      (cdfg_dec.id),
      .cdfg_param_i   (cdfg_dec.param),
      .hartid_i       (hartid_i),
      .id_i           (id_i),
      .rd_i           (rd_i),
      .registers_i    (registers_i),
      .commit_valid_i (commit_valid_i),
      .commit_i       (commit),
      .result_ready_i (result_ready_i),
      .queue_free_o   (queue_free_o),
      .result_valid_o (result_valid_o),
      .result_hartid_o(result_hartid_o),
      .result_id_o    (result_id_o),
      .result_data_o  (result_data_o),
      .result_rd_o    (result_rd_o),
      .result_we_o    (result_we_o)
  );

endmodule
