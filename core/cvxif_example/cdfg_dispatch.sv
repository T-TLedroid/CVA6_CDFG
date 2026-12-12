// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Table-driven provider dispatcher of the Direct-CI engine (Phase 2, step 6).
//
// Presents all CDFG providers to the engine as one provider behind the contract
// (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md), plus one input: idx_i, the job's
// position in the CDFG table (cdfg_cfg_pkg::CdfgCfg, from cdfg_decode()).
//
//   engine --start/abort/ack, idx--> cdfg_dispatch --per index--> cdfg_prov_bank
//                                                                 (generated: one
//                                                                  provider per CDFG)
//
// Selection, the same scheme as the Phase-1 wrapper it replaces:
//   start  goes to provider idx_i. It is taken only while every provider is
//          idle, so at most one provider ever holds a job.
//   ack, abort go only to the provider that holds the job (the one that is not
//          idle). An ack sent to an idle provider breaks rule C3 for it; an abort
//          sent to an idle provider would be a no-op (C4), but is not sent either.
//   done, result, status come from the provider that holds the job.
// No state of its own: which provider holds the job is read from idle_o of the
// providers, which rule C4 makes exact.
//
// Timing is the providers' own: the dispatcher adds no cycle anywhere.
// params_i is passed through untouched; masking it is the decoder's job.

module cdfg_dispatch
  import cdfg_cfg_pkg::*;
#(
  parameter int unsigned XLEN     = 32,
  parameter int unsigned PARAM_W  = CdfgParamWidth,
  parameter int unsigned STATUS_W = CdfgStatusWidth
) (
  input  logic                     clk_i,
  input  logic                     rst_ni,
  // engine -> dispatcher
  input  logic                     start_i,
  input  logic                     abort_i,
  input  logic                     ack_i,
  input  cdfg_idx_t                idx_i,        // which CDFG; valid with start_i
  input  logic [2:0][XLEN-1:0]     operands_i,   // rs1, rs2, rs3
  input  logic [PARAM_W-1:0]       params_i,
  // dispatcher -> engine
  output logic                     idle_o,
  output logic                     done_o,
  output logic [XLEN-1:0]          result_o,
  output logic [STATUS_W-1:0]      status_o
);

  // Contract signals of provider i (index into CdfgCfg).
  logic [NbCdfg-1:0]                p_start, p_abort, p_ack, p_idle, p_done;
  logic [NbCdfg-1:0][XLEN-1:0]      p_result;
  logic [NbCdfg-1:0][STATUS_W-1:0]  p_status;

  // Same priority as Phase 1: a start is taken only while idle, and ack/abort
  // win over it (rule C2 makes them exclusive anyway).
  logic start_ok;
  assign start_ok = start_i && idle_o && !abort_i && !ack_i;

  for (genvar i = 0; i < NbCdfg; i++) begin : g_route
    assign p_start[i] = start_ok && (idx_i == cdfg_idx_t'(i));
    assign p_ack[i]   = ack_i   && !p_idle[i];
    assign p_abort[i] = abort_i && !p_idle[i];
  end

  assign idle_o = &p_idle;
  assign done_o = |p_done;   // only the provider holding the job can be done (C5)

  // Result and status of the provider holding the job; zero while all are idle.
  always_comb begin
    result_o = '0;
    status_o = '0;
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      if (!p_idle[i]) begin
        result_o = p_result[i];
        status_o = p_status[i];
      end
    end
  end

  cdfg_prov_bank #(
      .XLEN    (XLEN),
      .PARAM_W (PARAM_W),
      .STATUS_W(STATUS_W)
  ) i_bank (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .start_i   (p_start),
      .abort_i   (p_abort),
      .ack_i     (p_ack),
      .operands_i(operands_i),
      .params_i  (params_i),
      .idle_o    (p_idle),
      .done_o    (p_done),
      .result_o  (p_result),
      .status_o  (p_status)
  );

`ifndef SYNTHESIS
  // Simulation-only checks (if/$fatal: the core is built without assertions).
  always_ff @(posedge clk_i) begin
    if (rst_ni) begin
      // A start must name a configured CDFG; cdfg_decode() only produces those.
      if (start_ok && (int'(idx_i) >= NbCdfg))
        $fatal(1, "[cdfg_dispatch] start for idx %0d, but the table has %0d CDFGs",
               idx_i, NbCdfg);
      // At most one provider holds a job.
      if (!$onehot0(~p_idle))
        $fatal(1, "[cdfg_dispatch] more than one provider busy: idle=%b", p_idle);
    end
  end
`endif

endmodule
