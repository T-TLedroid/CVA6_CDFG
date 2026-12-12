// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// CDFG provider for cus_varmul (cdfg_id 3 in config/cdfg/cdfg_table.yaml): an
// early-terminating shift-add multiply, the first provider whose latency depends
// on operand data.
//
//   rd = (rs1 * rs2) mod 2^XLEN
//
// One bit of b = rs2 per cycle, least significant first: the partial product
// a << k is added when bit k of b is set. The job ends as soon as no set bit of b
// is left, so it takes bitlen(b) cycles, and one cycle for b = 0 or 1:
//
//   latency = max(1, bitlen(b))          1 .. XLEN cycles
//
// which is the table's "bitlen(b) if b != 0 else 1". rs3 and the parameters are
// not used.
//
// Follows the provider contract (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md): rs1 and
// rs2 are captured in the start cycle and not looked at again; done_o is a
// function of registers only, first high in the last compute cycle, and held with
// result_o until ack_i or abort_i. abort_i in any state returns to idle the next
// cycle and discards the computation.
//
//   a_q   a << k   (k = cycles since the start cycle, minus one)
//   b_q   b >> k
//   acc_q sum of the partial products of the bits already shifted out of b_q
//
// In the cycle where b_q has at most its bit 0 set, the last partial product is
// added combinationally: result_o = acc_q + (b_q[0] ? a_q : 0), done_o is high,
// and the registers stop, so result_o stays stable while done_o is held (C6).
// There is no cycle counter, so the provider works unchanged at any XLEN.

module cdfg_prov_varmul #(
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
  input  logic [2:0][XLEN-1:0]     operands_i,   // rs1 = a, rs2 = b; rs3 ignored
  input  logic [PARAM_W-1:0]       params_i,     // not used
  // provider -> engine
  output logic                     idle_o,
  output logic                     done_o,
  output logic [XLEN-1:0]          result_o,
  output logic [STATUS_W-1:0]      status_o
);

  logic            busy_q;
  logic [XLEN-1:0] a_q;     // multiplicand, shifted left one bit per cycle
  logic [XLEN-1:0] b_q;     // multiplier, shifted right one bit per cycle
  logic [XLEN-1:0] acc_q;   // partial products so far

  // acc_q plus the partial product of the current bit of b
  logic [XLEN-1:0] sum;
  assign sum = acc_q + (b_q[0] ? a_q : '0);

  // The job finishes in this cycle: no set bit of b is left above bit 0.
  logic stage_done;
  assign stage_done = (b_q[XLEN-1:1] == '0);

  assign idle_o   = !busy_q;
  assign done_o   = busy_q && stage_done;
  assign result_o = sum;
  assign status_o = '0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      busy_q <= 1'b0;
      a_q    <= '0;
      b_q    <= '0;
      acc_q  <= '0;
    end else if (abort_i || ack_i) begin
      busy_q <= 1'b0;                                // idle next cycle
    end else if (start_i && !busy_q) begin
      busy_q <= 1'b1;
      a_q    <= operands_i[0];
      b_q    <= operands_i[1];
      acc_q  <= '0;
    end else if (busy_q && !stage_done) begin
      acc_q  <= sum;                                 // then holds: done stays high
      a_q    <= a_q << 1;
      b_q    <= b_q >> 1;
    end
  end

endmodule
