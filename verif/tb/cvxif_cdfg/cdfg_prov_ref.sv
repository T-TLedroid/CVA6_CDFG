// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// AutoISA Direct-CI Phase 2 -- reference CDFG provider.
//
// Minimal provider that follows AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md. It is the
// template for real providers and the device-under-test for the contract
// checker self-test (cdfg_provider_contract_tb.sv).
//
// Behaviour (deliberately data-dependent latency):
//   latency  = operands_i[0][3:0] + 1                (1 .. 16 cycles)
//   result   = params_i[0] ? op0 + op1 : op0 ^ op1
//   status   = ^result                                (parity, 1 bit)
// Everything is captured in the start cycle; operands_i / params_i are not
// looked at again. done_o is a combinational function of registers only, and is
// high in the *last* compute cycle (latency L => done_o first high L cycles
// after the start cycle), then held until ack_i / abort_i.

module cdfg_prov_ref #(
  parameter int unsigned XLEN     = 32,
  parameter int unsigned PARAM_W  = 3,
  parameter int unsigned STATUS_W = 1
) (
  input  logic                     clk_i,
  input  logic                     rst_ni,
  input  logic                     start_i,
  input  logic                     abort_i,
  input  logic                     ack_i,
  input  logic [2:0][XLEN-1:0]     operands_i,
  input  logic [PARAM_W-1:0]       params_i,
  output logic                     idle_o,
  output logic                     done_o,
  output logic [XLEN-1:0]          result_o,
  output logic [STATUS_W-1:0]      status_o
);

  logic            busy_q;
  logic [4:0]      cnt_q;       // remaining compute cycles, 1 == last
  logic [XLEN-1:0] res_q;
  logic            st_q;

  logic [XLEN-1:0] res_d;
  assign res_d = params_i[0] ? (operands_i[0] + operands_i[1])
                             : (operands_i[0] ^ operands_i[1]);

  assign idle_o   = !busy_q;
  assign done_o   = busy_q && (cnt_q <= 5'd1);   // from registers only
  assign result_o = res_q;
  assign status_o = STATUS_W'(st_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      busy_q <= 1'b0;
      cnt_q  <= '0;
      res_q  <= '0;
      st_q   <= 1'b0;
    end else if (abort_i || ack_i) begin
      busy_q <= 1'b0;                              // idle next cycle
    end else if (start_i && !busy_q) begin
      busy_q <= 1'b1;
      cnt_q  <= 5'(operands_i[0][3:0]) + 5'd1;
      res_q  <= res_d;
      st_q   <= ^res_d;
    end else if (busy_q && cnt_q > 5'd1) begin
      cnt_q  <= cnt_q - 5'd1;                      // done level then holds at 1
    end
  end

endmodule
