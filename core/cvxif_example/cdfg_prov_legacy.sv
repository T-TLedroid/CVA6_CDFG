// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Transitional selection between the two Phase-1 providers, presented to the
// engine as one provider behind the contract
// (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md):
//
//   DELAY     -> cdfg_prov_delay  (rd = rs1 after (1 << lat_sel) cycles)
//   CDFG_DEMO -> cdfg_prov_demo   (rd = ((rs1 * rs2) + rs3) ^ (rs1 + rs3),
//                                  three stages of (1 << lat_sel) cycles)
//
// History: in Phase 2 step 3 both datapaths moved here from cdfg_engine.sv
// unchanged; steps 4 and 5 moved them into their own providers. What is left is
// a hand-written dispatcher: step 6 replaces it with the generated, table-driven
// one (cdfg_dispatch) and deletes this file. Do not add new CDFGs here.
//
// Selection: beyond the contract's ports this module takes idx_i, the job's
// position in the CDFG table (cdfg_cfg_pkg::CdfgCfg), which picks the provider
// in the start cycle (CDFG_IDX_DELAY -> delay, any other -> demo). After that
// the provider holding the job is the one that is not idle: ack_i and abort_i go
// to it alone (an ack sent to an idle provider would break rule C3 for it), and
// done_o / result_o come from it. Only one provider is ever busy, because a start
// is taken only while both are idle.
//
// Timing is the providers' own, unchanged from Phase 1: done_o is first high
// (1 << lat_sel) cycles after the start cycle for DELAY and 3 * (1 << lat_sel)
// for CDFG_DEMO, with lat_sel 6 and 7 giving one cycle per stage (decision 5).

module cdfg_prov_legacy #(
  parameter int unsigned XLEN     = 32,
  parameter int unsigned PARAM_W  = 3,
  parameter int unsigned STATUS_W = 1
) (
  input  logic                     clk_i,
  input  logic                     rst_ni,
  // engine -> provider
  input  logic                     start_i,
  input  logic                     abort_i,
  input  logic                     ack_i,
  input  cdfg_cfg_pkg::cdfg_idx_t  idx_i,        // which CDFG (table position)
  input  logic [2:0][XLEN-1:0]     operands_i,   // rs1, rs2, rs3
  input  logic [PARAM_W-1:0]       params_i,     // lat_sel
  // provider -> engine
  output logic                     idle_o,
  output logic                     done_o,
  output logic [XLEN-1:0]          result_o,
  output logic [STATUS_W-1:0]      status_o
);

  // Same priority as Phase 1: a start is taken only while idle, and ack/abort
  // win over it (rule C2 makes them exclusive anyway).
  logic start_ok, sel_delay;
  assign start_ok  = start_i && idle_o && !abort_i && !ack_i;
  assign sel_delay = (idx_i == cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_DELAY));

  // Per-provider contract signals: d_* = cdfg_prov_delay, m_* = cdfg_prov_demo.
  logic                d_start, d_abort, d_ack, d_idle, d_done;
  logic [XLEN-1:0]     d_result;
  logic [STATUS_W-1:0] d_status;
  logic                m_start, m_abort, m_ack, m_idle, m_done;
  logic [XLEN-1:0]     m_result;
  logic [STATUS_W-1:0] m_status;

  assign d_start = start_ok &&  sel_delay;
  assign m_start = start_ok && !sel_delay;
  assign d_ack   = ack_i   && !d_idle;
  assign m_ack   = ack_i   && !m_idle;
  assign d_abort = abort_i && !d_idle;
  assign m_abort = abort_i && !m_idle;

  assign idle_o   = d_idle && m_idle;
  assign done_o   = d_done || m_done;
  assign result_o = d_idle ? m_result : d_result;
  assign status_o = d_idle ? m_status : d_status;

  cdfg_prov_delay #(
      .XLEN    (XLEN),
      .PARAM_W (PARAM_W),
      .STATUS_W(STATUS_W)
  ) i_delay (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .start_i   (d_start),
      .abort_i   (d_abort),
      .ack_i     (d_ack),
      .operands_i(operands_i),
      .params_i  (params_i),
      .idle_o    (d_idle),
      .done_o    (d_done),
      .result_o  (d_result),
      .status_o  (d_status)
  );

  cdfg_prov_demo #(
      .XLEN    (XLEN),
      .PARAM_W (PARAM_W),
      .STATUS_W(STATUS_W)
  ) i_demo (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .start_i   (m_start),
      .abort_i   (m_abort),
      .ack_i     (m_ack),
      .operands_i(operands_i),
      .params_i  (params_i),
      .idle_o    (m_idle),
      .done_o    (m_done),
      .result_o  (m_result),
      .status_o  (m_status)
  );

endmodule
