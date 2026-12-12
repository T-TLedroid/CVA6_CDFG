// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// GENERATED FILE -- DO NOT EDIT.
// Source : config/cdfg/cdfg_table.yaml
// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)
//
// AutoISA Direct-CI provider bank (Phase 2): one instance of each CDFG's provider,
// at the CDFG's index in cdfg_cfg_pkg::CdfgCfg. Every provider follows the provider
// contract (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md); the bank only wires the
// contract signals of index i to provider i. Which index sees start, ack and
// abort is decided by cdfg_dispatch.sv. Operands and parameters go to all
// providers; a provider reads them only in its start cycle.
//
//   idx  id  name        provider
//   0    1   delay       cdfg_prov_delay
//   1    2   cdfg_demo   cdfg_prov_demo
//   2    3   varmul      cdfg_prov_varmul

module cdfg_prov_bank #(
  parameter int unsigned XLEN     = 32,
  parameter int unsigned PARAM_W  = cdfg_cfg_pkg::CdfgParamWidth,
  parameter int unsigned STATUS_W = cdfg_cfg_pkg::CdfgStatusWidth
) (
  input  logic                                          clk_i,
  input  logic                                          rst_ni,
  // engine side, one bit / entry per index
  input  logic [cdfg_cfg_pkg::NbCdfg-1:0]               start_i,
  input  logic [cdfg_cfg_pkg::NbCdfg-1:0]               abort_i,
  input  logic [cdfg_cfg_pkg::NbCdfg-1:0]               ack_i,
  input  logic [2:0][XLEN-1:0]                          operands_i,   // rs1, rs2, rs3
  input  logic [PARAM_W-1:0]                            params_i,
  output logic [cdfg_cfg_pkg::NbCdfg-1:0]               idle_o,
  output logic [cdfg_cfg_pkg::NbCdfg-1:0]               done_o,
  output logic [cdfg_cfg_pkg::NbCdfg-1:0][XLEN-1:0]     result_o,
  output logic [cdfg_cfg_pkg::NbCdfg-1:0][STATUS_W-1:0] status_o
);

  // [0] delay (id 1, cus_delay)
  cdfg_prov_delay #(
      .XLEN    (XLEN),
      .PARAM_W (PARAM_W),
      .STATUS_W(STATUS_W)
  ) i_delay (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .start_i   (start_i[0]),
      .abort_i   (abort_i[0]),
      .ack_i     (ack_i[0]),
      .operands_i(operands_i),
      .params_i  (params_i),
      .idle_o    (idle_o[0]),
      .done_o    (done_o[0]),
      .result_o  (result_o[0]),
      .status_o  (status_o[0])
  );

  // [1] cdfg_demo (id 2, cus_cdfg_demo)
  cdfg_prov_demo #(
      .XLEN    (XLEN),
      .PARAM_W (PARAM_W),
      .STATUS_W(STATUS_W)
  ) i_cdfg_demo (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .start_i   (start_i[1]),
      .abort_i   (abort_i[1]),
      .ack_i     (ack_i[1]),
      .operands_i(operands_i),
      .params_i  (params_i),
      .idle_o    (idle_o[1]),
      .done_o    (done_o[1]),
      .result_o  (result_o[1]),
      .status_o  (status_o[1])
  );

  // [2] varmul (id 3, cus_varmul)
  cdfg_prov_varmul #(
      .XLEN    (XLEN),
      .PARAM_W (PARAM_W),
      .STATUS_W(STATUS_W)
  ) i_varmul (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .start_i   (start_i[2]),
      .abort_i   (abort_i[2]),
      .ack_i     (ack_i[2]),
      .operands_i(operands_i),
      .params_i  (params_i),
      .idle_o    (idle_o[2]),
      .done_o    (done_o[2]),
      .result_o  (result_o[2]),
      .status_o  (status_o[2])
  );

endmodule
