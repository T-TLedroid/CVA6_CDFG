// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// CDFG provider for cus_delay (cdfg_id 1 in config/cdfg/cdfg_table.yaml): a
// pure latency probe.
//
//   rd = rs1 after (1 << lat_sel) cycles
//
// Follows the provider contract (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md):
// rs1 and lat_sel are captured in the start cycle and not looked at again;
// done_o is a function of registers only, first high in the last compute cycle,
// i.e. (1 << lat_sel) cycles after the start cycle, and held with result_o until
// ack_i or abort_i. abort_i in any state returns to idle the next cycle.
//
// The cycle count lives in a 6-bit counter, as in Phase 1: lat_sel 0..5 take
// 1, 2, 4, 8, 16, 32 cycles; for 6 and 7, (1 << lat_sel) truncates to 0 and the
// job is done in its first cycle. This is the specified behaviour (Phase-2 plan,
// decision 5; the table's latency expression says the same).
//
// Only params_i[2:0] (lat_sel) is used; PARAM_W must be at least 3.

module cdfg_prov_delay #(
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
  input  logic [2:0][XLEN-1:0]     operands_i,   // rs1 used; rs2, rs3 ignored
  input  logic [PARAM_W-1:0]       params_i,     // [2:0] = lat_sel
  // provider -> engine
  output logic                     idle_o,
  output logic                     done_o,
  output logic [XLEN-1:0]          result_o,
  output logic [STATUS_W-1:0]      status_o
);

  logic            busy_q;
  logic [5:0]      cnt_q;   // cycles left, including the current one; <= 1: last
  logic [XLEN-1:0] a_q;     // rs1

  // The job finishes in this cycle.
  logic stage_done;
  assign stage_done = (cnt_q <= 6'd1);

  assign idle_o   = !busy_q;
  assign done_o   = busy_q && stage_done;
  assign result_o = a_q;
  assign status_o = '0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      busy_q <= 1'b0;
      cnt_q  <= '0;
      a_q    <= '0;
    end else if (abort_i || ack_i) begin
      busy_q <= 1'b0;                                // idle next cycle
    end else if (start_i && !busy_q) begin
      busy_q <= 1'b1;
      cnt_q  <= 6'd1 << params_i[2:0];               // 6 bits: 6 and 7 give 0
      a_q    <= operands_i[0];
    end else if (busy_q && !stage_done) begin
      cnt_q  <= cnt_q - 6'd1;                        // then holds: done stays high
    end
  end

endmodule
