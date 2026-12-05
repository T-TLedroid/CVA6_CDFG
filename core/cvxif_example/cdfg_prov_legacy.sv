// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Transitional CDFG provider for the two Phase-1 operations, behind the provider
// contract (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md):
//
//   DELAY     : rd = rs1 after (1 << lat_sel) cycles  -> cdfg_prov_delay
//   CDFG_DEMO : rd = ((rs1 * rs2) + rs3) ^ (rs1 + rs3), three stages of
//               (1 << lat_sel) cycles each (still inline below until step 5):
//                 stage 1 (parallel): n_mul = rs1*rs2  ||  n_addB = rs1+rs3
//                 stage 2           : n_addA = n_mul + rs3
//                 stage 3           : rd     = n_addA ^ n_addB
//
// History: in Phase 2 step 3 both datapaths moved here from cdfg_engine.sv
// unchanged. Step 4 moved DELAY into its own provider, cdfg_prov_delay; step 5
// moves CDFG_DEMO into cdfg_prov_demo, after which this module only selects
// between the two. It is a hand-written dispatcher: step 6 replaces it with the
// generated, table-driven one (cdfg_dispatch) and deletes this file. Do not add
// new CDFGs here.
//
// Selection: beyond the contract's ports this module takes opcode_i, which picks
// the datapath in the start cycle (DELAY -> delay, any other -> demo). After that
// the datapath holding the job is the one that is not idle: ack_i and abort_i go
// to it alone (an ack sent to an idle provider would break rule C3 for it), and
// done_o / result_o come from it. Only one datapath is ever busy, because a start
// is taken only while both are idle.
//
// Timing (unchanged from Phase 1): done_o is a function of registers only and is
// first high in the last compute cycle, i.e. (1 << lat_sel) cycles after the
// start cycle for DELAY and 3 * (1 << lat_sel) for CDFG_DEMO. The stage counters
// are 6 bits wide: lat_sel 6 and 7 give one cycle per stage (decision 5).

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

  // --------------------------------------------------------------------------
  // Selection
  // --------------------------------------------------------------------------
  // Same priority as Phase 1: a start is taken only while idle, and ack/abort
  // win over it (rule C2 makes them exclusive anyway).
  logic start_ok, sel_delay;
  assign start_ok  = start_i && idle_o && !abort_i && !ack_i;
  assign sel_delay = (opcode_i == cvxif_instr_pkg::DELAY);

  // Per-datapath contract signals: d_* = DELAY, m_* = CDFG_DEMO.
  logic                d_start, d_abort, d_ack, d_idle, d_done;
  logic [XLEN-1:0]     d_result;
  logic [STATUS_W-1:0] d_status;
  logic                m_start, m_abort, m_ack, m_idle, m_done;
  logic [XLEN-1:0]     m_result;

  assign d_start = start_ok &&  sel_delay;
  assign m_start = start_ok && !sel_delay;
  assign d_ack   = ack_i   && !d_idle;
  assign m_ack   = ack_i   && !m_idle;
  assign d_abort = abort_i && !d_idle;
  assign m_abort = abort_i && !m_idle;

  assign idle_o   = d_idle && m_idle;
  assign done_o   = d_done || m_done;
  assign result_o = d_idle ? m_result : d_result;
  assign status_o = '0;

  // --------------------------------------------------------------------------
  // DELAY
  // --------------------------------------------------------------------------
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

  // --------------------------------------------------------------------------
  // CDFG_DEMO (moves to cdfg_prov_demo in step 5)
  // --------------------------------------------------------------------------
  // (1 << lat_sel) cycles per stage, in 6 bits: lat_sel 0..5 -> 1..32 cycles,
  // 6 and 7 -> 1 cycle.
  function automatic logic [5:0] lat_cycles(input logic [2:0] sel);
    return 6'd1 << sel;
  endfunction

  typedef enum logic [1:0] {P_IDLE, P_RUN1, P_RUN2, P_RUN3} state_t;
  state_t          state_q, state_d;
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

  // The result is ready in the last cycle of stage 3. The FSM stays there
  // (cnt_q no longer changes) until m_ack/m_abort, so m_done and m_result hold.
  assign m_done   = stage_done && (state_q == P_RUN3);
  assign m_result = adda_q ^ addb_q;
  assign m_idle   = (state_q == P_IDLE);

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

    if (m_abort || m_ack) begin
      // Job discarded or result taken: idle next cycle.
      state_d = P_IDLE;
    end else begin
      unique case (state_q)
        P_IDLE: begin
          if (m_start) begin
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
