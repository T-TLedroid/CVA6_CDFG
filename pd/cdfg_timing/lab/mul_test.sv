// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Exercise for yosys_synth_guide.md: the multiply alone, r = a*b, as the
// baseline for mac_test.sv. c_i is unused, so both modules have the same ports.
module mul_test (
  input  logic        clk_i,
  input  logic [31:0] a_i, b_i, c_i,
  output logic [31:0] r_o
);
  logic [31:0] a_q, b_q, c_q, r_q;
  always_ff @(posedge clk_i) begin
    a_q <= a_i;
    b_q <= b_i;
    c_q <= c_i;
    r_q <= a_q * b_q;         // multiply only
  end
  assign r_o = r_q;
endmodule
