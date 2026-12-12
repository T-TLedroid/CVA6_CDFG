// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// CDFG provider for cus_cdfg_demo (cdfg_id 2 in config/cdfg/cdfg_table.yaml): a
// fixed three-stage graph.
//
//   rd = ((rs1 * rs2) + rs3) ^ (rs1 + rs3)
//
//   stage 1 (parallel): n_mul  = rs1 * rs2   ||   n_addB = rs1 + rs3
//   stage 2           : n_addA = n_mul + rs3
//   stage 3           : rd     = n_addA ^ n_addB
//
// Each stage takes (1 << lat_sel) cycles. Follows the provider contract
// (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md): operands and lat_sel are captured in
// the start cycle and not looked at again; done_o is a function of registers
// only, first high in the last cycle of stage 3, i.e. 3 * (1 << lat_sel) cycles
// after the start cycle, and held with result_o until ack_i or abort_i. abort_i
// in any state returns to idle the next cycle and discards the computation.
//
// lat_sel is read as 3 bits and counted in a 6-bit counter, exactly as in
// Phase 1. The decoder can only deliver 0..3 for this instruction (2-bit field,
// 3, 6, 12, 24 cycles), but the engine-level equivalence check drives 0..7 and
// compares against the frozen Phase-1 engine, which handles all eight: 4 and 5
// give 16 and 32 cycles per stage, 6 and 7 truncate to 0 and give one cycle per
// stage (Phase-2 plan, decision 5).
//
// Only params_i[2:0] (lat_sel) is used; PARAM_W must be at least 3.

module cdfg_prov_demo #(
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
  input  logic [2:0][XLEN-1:0]     operands_i,   // rs1, rs2, rs3
  input  logic [PARAM_W-1:0]       params_i,     // [2:0] = lat_sel
  // provider -> engine
  output logic                     idle_o,
  output logic                     done_o,
  output logic [XLEN-1:0]          result_o,
  output logic [STATUS_W-1:0]      status_o
);

  // (1 << lat_sel) cycles per stage, in 6 bits: 0..5 -> 1..32, 6 and 7 -> 0,
  // which ends the stage in its first cycle.
  function automatic logic [5:0] lat_cycles(input logic [2:0] sel);
    return 6'd1 << sel;
  endfunction

  typedef enum logic [1:0] {P_IDLE, P_RUN1, P_RUN2, P_RUN3} state_t;
  state_t          state_q, state_d;
  logic [2:0]      lat_q, lat_d;
  logic [XLEN-1:0] a_q, a_d;         // rs1
  logic [XLEN-1:0] b_q, b_d;         // rs2
  logic [XLEN-1:0] c_q, c_d;         // rs3
  logic [5:0]      cnt_q, cnt_d;     // cycles left in the stage; <= 1: last
  logic [XLEN-1:0] mul_q, mul_d;     // stage 1: n_mul  = rs1 * rs2
  logic [XLEN-1:0] addb_q, addb_d;   // stage 1: n_addB = rs1 + rs3
  logic [XLEN-1:0] adda_q, adda_d;   // stage 2: n_addA = n_mul + rs3

  // The current stage finishes this cycle.
  logic stage_done;
  assign stage_done = (cnt_q <= 6'd1);

  // The result is ready in the last cycle of stage 3. The FSM stays there
  // (cnt_q no longer changes) until ack_i/abort_i, so done_o and result_o hold.
  assign idle_o   = (state_q == P_IDLE);
  assign done_o   = stage_done && (state_q == P_RUN3);
  assign result_o = adda_q ^ addb_q;
  assign status_o = '0;

  always_comb begin
    state_d = state_q;
    lat_d   = lat_q;
    a_d     = a_q;
    b_d     = b_q;
    c_d     = c_q;
    cnt_d   = cnt_q;
    mul_d   = mul_q;
    addb_d  = addb_q;
    adda_d  = adda_q;

    if (abort_i || ack_i) begin
      // Job discarded or result taken: idle next cycle.
      state_d = P_IDLE;
    end else begin
      unique case (state_q)
        P_IDLE: begin
          if (start_i) begin
            lat_d   = params_i[2:0];
            a_d     = operands_i[0];
            b_d     = operands_i[1];
            c_d     = operands_i[2];
            cnt_d   = lat_cycles(params_i[2:0]);
            state_d = P_RUN1;
          end
        end
        P_RUN1: begin
          if (!stage_done) begin
            cnt_d = cnt_q - 6'd1;
          end else begin
            mul_d   = a_q * b_q;   // n_mul  = rs1 * rs2
            addb_d  = a_q + c_q;   // n_addB = rs1 + rs3
            cnt_d   = lat_cycles(lat_q);
            state_d = P_RUN2;
          end
        end
        P_RUN2: begin
          if (!stage_done) begin
            cnt_d = cnt_q - 6'd1;
          end else begin
            adda_d  = mul_q + c_q;  // n_addA = n_mul + rs3
            cnt_d   = lat_cycles(lat_q);
            state_d = P_RUN3;
          end
        end
        P_RUN3: begin
          if (!stage_done) cnt_d = cnt_q - 6'd1;
        end
        default: state_d = P_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (~rst_ni) begin
      state_q <= P_IDLE;
      lat_q   <= '0;
      a_q     <= '0;
      b_q     <= '0;
      c_q     <= '0;
      cnt_q   <= '0;
      mul_q   <= '0;
      addb_q  <= '0;
      adda_q  <= '0;
    end else begin
      state_q <= state_d;
      lat_q   <= lat_d;
      a_q     <= a_d;
      b_q     <= b_d;
      c_q     <= c_d;
      cnt_q   <= cnt_d;
      mul_q   <= mul_d;
      addb_q  <= addb_d;
      adda_q  <= adda_d;
    end
  end

endmodule
