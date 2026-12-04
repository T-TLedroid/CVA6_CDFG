// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Transitional CDFG provider: the two Phase-1 datapaths (cus_delay and
// cus_cdfg_demo) exactly as they were inside cdfg_engine.sv, moved behind the
// provider contract (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md).
//
//   DELAY     : rd = rs1 after (1 << lat_sel) cycles
//   CDFG_DEMO : rd = ((rs1 * rs2) + rs3) ^ (rs1 + rs3), three stages of
//               (1 << lat_sel) cycles each:
//                 stage 1 (parallel): n_mul = rs1*rs2  ||  n_addB = rs1+rs3
//                 stage 2           : n_addA = n_mul + rs3
//                 stage 3           : rd     = n_addA ^ n_addB
//
// This module exists so that the engine refactor (Phase 2, step 3) changes only
// the engine. It is replaced by one provider per CDFG (cdfg_prov_delay,
// cdfg_prov_demo) and the dispatcher in the following steps; do not add new
// CDFGs here.
//
// Beyond the contract's ports it takes opcode_i, which selects the datapath. Like
// operands_i and params_i it is only looked at in the start cycle.
//
// Timing (unchanged from Phase 1): done_o is a function of registers only and is
// first high in the last compute cycle, i.e. (1 << lat_sel) cycles after the
// start cycle for DELAY and 3 * (1 << lat_sel) for CDFG_DEMO.

module cdfg_prov_legacy
  import cvxif_instr_pkg::*;
#(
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
  input  opcode_t                  opcode_i,     // DELAY or CDFG_DEMO
  input  logic [2:0][XLEN-1:0]     operands_i,   // rs1, rs2, rs3
  input  logic [PARAM_W-1:0]       params_i,     // lat_sel
  // provider -> engine
  output logic                     idle_o,
  output logic                     done_o,
  output logic [XLEN-1:0]          result_o,
  output logic [STATUS_W-1:0]      status_o
);

  // (1 << lat_sel) cycles per delay / per CDFG stage. lat_sel 0..4 ->
  // 1,2,4,8,16 (DELAY); 0..3 -> 1,2,4,8 per stage (CDFG_DEMO).
  function automatic logic [5:0] lat_cycles(input logic [2:0] sel);
    return 6'd1 << sel;
  endfunction

  typedef enum logic [1:0] {P_IDLE, P_RUN1, P_RUN2, P_RUN3} state_t;
  state_t          state_q, state_d;
  logic            is_delay_q, is_delay_d;
  logic [2:0]      lat_q, lat_d;
  logic [XLEN-1:0] a_q, a_d;         // rs1
  logic [XLEN-1:0] b_q, b_d;         // rs2
  logic [XLEN-1:0] c_q, c_d;         // rs3
  logic [5:0]      cnt_q, cnt_d;
  logic [XLEN-1:0] mul_q, mul_d;     // stage 1: n_mul  = rs1 * rs2
  logic [XLEN-1:0] addb_q, addb_d;   // stage 1: n_addB = rs1 + rs3
  logic [XLEN-1:0] adda_q, adda_d;   // stage 2: n_addA = n_mul + rs3

  // The current stage finishes this cycle.
  logic stage_done;
  assign stage_done = (cnt_q <= 6'd1);

  // Result ready: DELAY finishes at the end of stage 1, CDFG_DEMO at stage 3.
  // The FSM stays in that state (cnt_q no longer changes) until ack_i/abort_i,
  // so done_o and result_o are held.
  assign done_o   = stage_done && (((state_q == P_RUN1) && is_delay_q) || (state_q == P_RUN3));
  assign result_o = is_delay_q ? a_q : (adda_q ^ addb_q);
  assign idle_o   = (state_q == P_IDLE);
  assign status_o = '0;

  always_comb begin
    state_d    = state_q;
    is_delay_d = is_delay_q;
    lat_d      = lat_q;
    a_d        = a_q;
    b_d        = b_q;
    c_d        = c_q;
    cnt_d      = cnt_q;
    mul_d      = mul_q;
    addb_d     = addb_q;
    adda_d     = adda_q;

    if (abort_i || ack_i) begin
      // Job discarded or result taken: idle next cycle.
      state_d = P_IDLE;
    end else begin
      unique case (state_q)
        P_IDLE: begin
          if (start_i) begin
            is_delay_d = (opcode_i == cvxif_instr_pkg::DELAY);
            lat_d      = params_i[2:0];
            a_d        = operands_i[0];
            b_d        = operands_i[1];
            c_d        = operands_i[2];
            cnt_d      = lat_cycles(params_i[2:0]);
            state_d    = P_RUN1;
          end
        end
        P_RUN1: begin
          if (!stage_done) begin
            cnt_d = cnt_q - 6'd1;
          end else if (!is_delay_q) begin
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
      state_q    <= P_IDLE;
      is_delay_q <= 1'b0;
      lat_q      <= '0;
      a_q        <= '0;
      b_q        <= '0;
      c_q        <= '0;
      cnt_q      <= '0;
      mul_q      <= '0;
      addb_q     <= '0;
      adda_q     <= '0;
    end else begin
      state_q    <= state_d;
      is_delay_q <= is_delay_d;
      lat_q      <= lat_d;
      a_q        <= a_d;
      b_q        <= b_d;
      c_q        <= c_d;
      cnt_q      <= cnt_d;
      mul_q      <= mul_d;
      addb_q     <= addb_d;
      adda_q     <= adda_d;
    end
  end

endmodule
