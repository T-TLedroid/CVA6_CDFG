// Copyright 2024 Thales DIS France SAS
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/
//
// Original Author: Guillaume Chauvon
//
// CDFG execution engine for the CV-X-IF example coprocessor.
//
// This is the "Direct-CI substrate" described in AUTOISA_DIRECT_CI_TUTORIAL.md: a
// decoupled accept/execute/commit machine, deliberately separated from the
// 1-cycle combinational copro_alu (which keeps handling cus_add / cus_mac / ...).
//
// Since Phase 2 (AUTOISA_DIRECT_CI_PHASE2_PLAN.md, step 3) the engine contains no
// datapath. It owns the job lifecycle only and hands the computation to a
// provider through the contract in AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md:
//
//   request queue (depth 2) -> provider (start / done / ack / abort) -> result buffer
//   commit/kill job state keyed on {hartid, id}.
//
//   issue acceptance (queue_free_o) = request queue has a free entry
//                                     (NOT "provider idle")
//   result_valid_o = compute_done && commit_seen && !killed
//   A kill wins over done in the same cycle.
//   Kill handling by job state:
//     QUEUED  -> dropped (never dispatched)
//     RUNNING -> provider aborted (compute discarded)
//     DONE    -> buffered result deleted (never emitted)
//
// The engine never counts cycles: latency belongs to the provider. A job is
// dispatched (start) when the engine slot and the result buffer are both free,
// and its result is taken (ack) in the first cycle the provider reports done and
// the buffer is free -- for the Phase-1 datapaths that is the same cycle the
// old in-engine state machine finished, so timing is unchanged.
//
// A job is described by the CDFG table (config/cdfg/cdfg_table.yaml, generated
// into cdfg_cfg_pkg), not by a Phase-1 opcode: the coprocessor decodes the
// instruction with cdfg_cfg_pkg::cdfg_decode() and hands over
//   cdfg_idx   -- position in CdfgCfg; selects the provider
//   cdfg_id    -- stable CDFG id; names the job in the ACCEPT trace (op=) and
//                 travels with it for every trace event (cdfg_id=, step 10)
//   cdfg_param -- the instruction's parameter field, already masked by the
//                 decoder; passed to the provider untouched.
// The provider seen by the engine is cdfg_dispatch: it starts the provider of
// the job's cdfg_idx (one instance per table entry, generated into
// cdfg_prov_bank.sv) and routes ack / abort to the provider holding the job.
//
// In the real CVA6 core the CV-X-IF commit transaction is driven at issue time
// (commit_kill is always 0 there), so a job sees its commit the same cycle it is
// accepted and results simply emit once compute is done. The full commit/kill
// machinery (commit gating and all three kill states) is exercised by the
// standalone unit testbench, which drives the commit interface directly.

module cdfg_engine
  import cdfg_cfg_pkg::*;
#(
  parameter int unsigned NrRgprPorts = 2,
  parameter int unsigned XLEN        = 32,
  parameter type         hartid_t    = logic,
  parameter type         id_t        = logic,
  parameter type         registers_t = logic,
  parameter type         x_commit_t  = logic
) (
  input  logic             clk_i,
  input  logic             rst_ni,

  // Accepted CDFG job: the host's issue/register handshake has succeeded for a
  // CDFG instruction this cycle. Captured into the request queue.
  input  logic             issue_valid_i,
  input  cdfg_idx_t        cdfg_idx_i,     // from cdfg_decode(): selects the provider
  input  cdfg_id_t         cdfg_id_i,      // from cdfg_decode(): trace name, kept with the job
  input  cdfg_param_t      cdfg_param_i,   // from cdfg_decode(): to the provider
  input  hartid_t          hartid_i,
  input  id_t              id_i,
  input  logic [4:0]       rd_i,
  input  registers_t       registers_i,

  // Commit / kill interface (forwarded from cvxif_req_i.commit).
  input  logic             commit_valid_i,
  input  x_commit_t        commit_i,

  // Host result backpressure (forwarded from cvxif_req_i.result_ready).
  input  logic             result_ready_i,

  // There is room in the request queue for another job (drives issue_ready for
  // CDFG instructions).
  output logic             queue_free_o,

  // Result interface (single source; arbitration with copro_alu happens in the
  // coprocessor shell).
  output logic             result_valid_o,
  output hartid_t          result_hartid_o,
  output id_t              result_id_o,
  output logic [XLEN-1:0]  result_data_o,
  output logic [4:0]       result_rd_o,
  output logic             result_we_o
);

  // rs3 operand: only meaningful with 3 register read ports.
  logic [XLEN-1:0] rs3_operand;
  generate
    if (NrRgprPorts >= 3) begin : g_rs3
      assign rs3_operand = registers_i[2];
    end else begin : g_no_rs3
      assign rs3_operand = '0;
    end
  endgenerate

  // --------------------------------------------------------------------------
  // Job descriptor held in the request queue until dispatch
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic             valid;
    logic             killed;       // a kill has been received for this {hartid,id}
    logic             commit_seen;  // a (non-kill) commit has been received
    cdfg_idx_t        cdfg_idx;     // provider of the job
    cdfg_id_t         cdfg_id;      // stable CDFG id (read only by the event trace)
    cdfg_param_t      cdfg_param;   // its parameter field
    hartid_t          hartid;
    id_t              id;
    logic [4:0]       rd;
    logic [XLEN-1:0]  op_a;         // rs1
    logic [XLEN-1:0]  op_b;         // rs2
    logic [XLEN-1:0]  op_c;         // rs3 (zero unless NrRgprPorts >= 3)
`ifdef CDFG_EVENT_TRACE
    logic [31:0]      job_seq;      // trace only: the number of the job's ACCEPT line
`endif
  } job_t;

  // Commit/kill match helpers against a job.
  function automatic logic kill_for(input job_t j);
    return commit_valid_i &&  commit_i.commit_kill && j.valid &&
           (j.hartid == commit_i.hartid) && (j.id == commit_i.id);
  endfunction
  function automatic logic commit_for(input job_t j);
    return commit_valid_i && !commit_i.commit_kill && j.valid &&
           (j.hartid == commit_i.hartid) && (j.id == commit_i.id);
  endfunction

  // --------------------------------------------------------------------------
  // Request queue (depth 2). q0 is the head (oldest), q1 the next.
  // --------------------------------------------------------------------------
  job_t q0_q, q0_d, q1_q, q1_d;
  // Commit-updated view of the queue entries (flags folded in this cycle).
  job_t q0_cu, q1_cu;
  always_comb begin
    q0_cu = q0_q;
    q1_cu = q1_q;
    if (kill_for(q0_q))   q0_cu.killed      = 1'b1;
    if (commit_for(q0_q)) q0_cu.commit_seen = 1'b1;
    if (kill_for(q1_q))   q1_cu.killed      = 1'b1;
    if (commit_for(q1_q)) q1_cu.commit_seen = 1'b1;
  end

  logic q0_v, q1_v;
  assign q0_v = q0_q.valid;
  assign q1_v = q1_q.valid;
  // Free while the second slot is empty (q1_v => q0_v, so !q1_v means <2 used).
  assign queue_free_o = !q1_v;

  // --------------------------------------------------------------------------
  // Engine slot: identity of the job that is inside the provider. The operands
  // and parameters are handed to the provider in the start cycle and are not
  // kept here.
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic             valid;        // a job is inside the provider
    logic             commit_seen;  // a (non-kill) commit has been received
    hartid_t          hartid;
    id_t              id;
    logic [4:0]       rd;
`ifdef CDFG_EVENT_TRACE
    cdfg_id_t         cdfg_id;      // trace only: carried for the DONE line
    logic [31:0]      job_seq;      // trace only
`endif
  } run_t;
  run_t eng_q, eng_d;

  // Commit match on the running job.
  logic eng_kill, eng_commit;
  assign eng_kill   = commit_valid_i &&  commit_i.commit_kill && eng_q.valid &&
                      (eng_q.hartid == commit_i.hartid) && (eng_q.id == commit_i.id);
  assign eng_commit = commit_valid_i && !commit_i.commit_kill && eng_q.valid &&
                      (eng_q.hartid == commit_i.hartid) && (eng_q.id == commit_i.id);

  // --------------------------------------------------------------------------
  // Optional event instrumentation (Task 6). Enable at build time by passing
  //   +define+CDFG_EVENT_TRACE  to the simulator
  // (e.g. cva6.py --isscomp_opts="+define+CDFG_EVENT_TRACE"). Off by default:
  // no counter, no $display, nothing in a non-instrumented/synthesis build.
  // Prints one line per event, tagged by job id, so latencies are read directly
  // off the event stream. Every line ends with "cdfg_id=<n> job_seq=<n>": the
  // CDFG's table id and the job's number, which counts ACCEPT lines from 0 and,
  // unlike the transaction id, is never reused (Phase-2 step 10):
  //   ACCEPT  -> job captured into the request queue
  //   DISPAT  -> provider started on the job          (queue wait = DISPAT-ACCEPT)
  //   DONE    -> compute finished (engine_lat inline) (engine_lat = DONE-DISPAT)
  //   RESULT  -> result handed to the host            (end-to-end = RESULT-ACCEPT)
  // --------------------------------------------------------------------------
`ifdef CDFG_EVENT_TRACE
  logic [31:0] cyc_q;            // free-running cycle counter
  logic [31:0] eng_disp_cyc_q;   // dispatch cycle of the currently running job
  logic        done_traced_q;    // DONE already printed for the running job
  logic [31:0] seq_q;            // job_seq of the next ACCEPT line
`endif

  // Result buffer (depth 1).
  typedef struct packed {
    logic             valid;
    logic             killed;
    logic             commit_seen;
    hartid_t          hartid;
    id_t              id;
    logic [4:0]       rd;
    logic [XLEN-1:0]  data;
`ifdef CDFG_EVENT_TRACE
    cdfg_id_t         cdfg_id;      // trace only: carried for the RESULT line
    logic [31:0]      job_seq;      // trace only
`endif
  } result_t;
  result_t rbuf_q, rbuf_d;

  // Commit match on the buffered result (result_t, not job_t).
  logic rbuf_kill, rbuf_commit;
  assign rbuf_kill   = commit_valid_i &&  commit_i.commit_kill && rbuf_q.valid &&
                       (rbuf_q.hartid == commit_i.hartid) && (rbuf_q.id == commit_i.id);
  assign rbuf_commit = commit_valid_i && !commit_i.commit_kill && rbuf_q.valid &&
                       (rbuf_q.hartid == commit_i.hartid) && (rbuf_q.id == commit_i.id);

  // --------------------------------------------------------------------------
  // Dispatch: queue head -> provider
  // --------------------------------------------------------------------------
  logic bbuf_free;       // result buffer can accept a fresh compute
  assign bbuf_free = !rbuf_q.valid;

  // The head leaves the queue when the engine slot and the result buffer are
  // free: a live head is started on the provider, a killed head is dropped.
  logic eng_take_run;    // pop a live head and start the provider on it
  logic eng_take_drop;   // drop a killed head without running it
  always_comb begin
    eng_take_run  = !eng_q.valid && q0_v && bbuf_free && !q0_cu.killed;
    eng_take_drop = !eng_q.valid && q0_v && bbuf_free &&  q0_cu.killed;
  end

  // --------------------------------------------------------------------------
  // Provider (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md)
  //
  //   start : the cycle a live head is dispatched. Operands, the parameter
  //           field and cdfg_idx are valid in this cycle only (the job is still
  //           at the queue head).
  //   abort : the running job is killed. eng_kill includes eng_q.valid, so
  //           abort can never coincide with start (contract rule C2).
  //   ack   : the provider reports done, the job is not being killed this cycle
  //           (kill wins over done) and the result buffer is free; the result is
  //           deposited in the buffer on this edge. Until then the provider
  //           holds done and the result.
  // --------------------------------------------------------------------------
  logic            prov_start, prov_abort, prov_ack;
  logic            prov_idle, prov_done;
  logic [XLEN-1:0] prov_result;
  logic [0:0]      prov_status;

  assign prov_start = eng_take_run;
  assign prov_abort = eng_kill;
  assign prov_ack   = eng_q.valid && prov_done && !eng_kill && bbuf_free;

  cdfg_dispatch #(
      .XLEN    (XLEN),
      .PARAM_W (CdfgParamWidth),
      .STATUS_W(1)
  ) i_provider (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .start_i   (prov_start),
      .abort_i   (prov_abort),
      .ack_i     (prov_ack),
      .idx_i     (q0_q.cdfg_idx),
      .operands_i({q0_q.op_c, q0_q.op_b, q0_q.op_a}),
      .params_i  (q0_q.cdfg_param),
      .idle_o    (prov_idle),
      .done_o    (prov_done),
      .result_o  (prov_result),
      .status_o  (prov_status)
  );

  // --------------------------------------------------------------------------
  // Combinational next-state
  // --------------------------------------------------------------------------
  always_comb begin
    // ---- defaults: hold ----
    q0_d   = q0_cu;
    q1_d   = q1_cu;
    eng_d  = eng_q;
    rbuf_d = rbuf_q;

    // ---- commit/kill flag updates on engine slot and buffered result ----
    if (eng_commit)  eng_d.commit_seen  = 1'b1;
    if (rbuf_kill)   rbuf_d.killed      = 1'b1;
    if (rbuf_commit) rbuf_d.commit_seen = 1'b1;

    // ---- queue pop (head consumed: run or dropped-as-killed) ----
    if (eng_take_run || eng_take_drop) begin
      q0_d = q1_cu;
      q1_d.valid = 1'b0;
    end

    // ---- engine slot ----
    if (eng_take_run) begin
      // Dispatch: the provider starts this cycle (flags already folded).
      eng_d.valid       = 1'b1;
      eng_d.commit_seen = q0_cu.commit_seen;
      eng_d.hartid      = q0_cu.hartid;
      eng_d.id          = q0_cu.id;
      eng_d.rd          = q0_cu.rd;
`ifdef CDFG_EVENT_TRACE
      eng_d.cdfg_id     = q0_cu.cdfg_id;
      eng_d.job_seq     = q0_cu.job_seq;
`endif
    end else if (prov_abort || prov_ack) begin
      // RUNNING kill -> provider aborted, compute discarded; or result taken.
      eng_d.valid = 1'b0;
    end

    // ---- deposit the computed result into the buffer ----
    if (prov_ack) begin
      rbuf_d.valid       = 1'b1;
      rbuf_d.killed      = 1'b0;
      rbuf_d.commit_seen = eng_d.commit_seen;   // carries this-cycle commit too
      rbuf_d.hartid      = eng_q.hartid;
      rbuf_d.id          = eng_q.id;
      rbuf_d.rd          = eng_q.rd;
      rbuf_d.data        = prov_result;
`ifdef CDFG_EVENT_TRACE
      rbuf_d.cdfg_id     = eng_q.cdfg_id;
      rbuf_d.job_seq     = eng_q.job_seq;
`endif
    end

    // ---- drain the buffer ----
    if (rbuf_q.valid && rbuf_q.killed) begin
      // DONE kill -> delete buffered result, never emit.
      rbuf_d.valid = 1'b0;
    end else if (result_valid_o && result_ready_i) begin
      // Emitted to the host.
      rbuf_d.valid = 1'b0;
    end

    // ---- push a freshly accepted job into the tail of the queue ----
    if (issue_valid_i) begin
      job_t nj;
      nj.valid       = 1'b1;
      nj.killed      = 1'b0;
      // Same-cycle commit-at-issue (real core commits with the issue handshake):
      // a non-kill commit for this id this cycle marks the job committed up
      // front. A same-cycle kill would simply never have been accepted (the
      // shell gates issue on queue_free only; kill arrives via the commit
      // interface and is applied next cycle if it targets this job).
      nj.commit_seen = commit_valid_i && !commit_i.commit_kill &&
                       (commit_i.hartid == hartid_i) && (commit_i.id == id_i);
      nj.cdfg_idx    = cdfg_idx_i;
      nj.cdfg_id     = cdfg_id_i;
      nj.cdfg_param  = cdfg_param_i;
      nj.hartid      = hartid_i;
      nj.id          = id_i;
      nj.rd          = rd_i;
      nj.op_a        = registers_i[0];
      nj.op_b        = registers_i[1];
      nj.op_c        = rs3_operand;
`ifdef CDFG_EVENT_TRACE
      nj.job_seq     = seq_q;
`endif
      // Fill the lowest empty slot (q0 first, then q1). After a pop above q0_d
      // already holds the old q1, so this lands at the true tail. If both slots
      // are full, drop the offer: a protocol-compliant host never asserts
      // issue_valid_i while queue_free_o is low (the coprocessor shell gates
      // cdfg_push on queue_free), so this guard is purely defensive.
      if (!q0_d.valid)        q0_d = nj;
      else if (!q1_d.valid)   q1_d = nj;
    end
  end

  // --------------------------------------------------------------------------
  // Result interface
  // --------------------------------------------------------------------------
  assign result_valid_o  = rbuf_q.valid && rbuf_q.commit_seen && !rbuf_q.killed;
  assign result_hartid_o = rbuf_q.hartid;
  assign result_id_o     = rbuf_q.id;
  assign result_data_o   = rbuf_q.data;
  assign result_rd_o     = rbuf_q.rd;
  assign result_we_o     = result_valid_o;

  // --------------------------------------------------------------------------
  // Sequential state
  // --------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (~rst_ni) begin
      q0_q   <= '{default: '0};
      q1_q   <= '{default: '0};
      eng_q  <= '{default: '0};
      rbuf_q <= '{default: '0};
    end else begin
      q0_q   <= q0_d;
      q1_q   <= q1_d;
      eng_q  <= eng_d;
      rbuf_q <= rbuf_d;
    end
  end

`ifdef CDFG_EVENT_TRACE
  // Free-running cycle counter, per-job dispatch stamp, and the event trace.
  // engine_lat at DONE is the pure compute latency (isolated from
  // fetch/issue/scoreboard overhead): the cycles from dispatch to the first
  // cycle the provider reports done.
  logic trace_done;
  assign trace_done = eng_q.valid && prov_done && !eng_kill && !done_traced_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (~rst_ni) begin
      cyc_q          <= '0;
      eng_disp_cyc_q <= '0;
      done_traced_q  <= 1'b0;
      seq_q          <= '0;
    end else begin
      cyc_q <= cyc_q + 1'b1;
      if (issue_valid_i) seq_q <= seq_q + 1'b1;   // one number per ACCEPT line
      if (eng_take_run) eng_disp_cyc_q <= cyc_q;   // stamp dispatch of the job
      // done is a level: print DONE once per job, in its first done cycle.
      if (prov_start || prov_abort || prov_ack) done_traced_q <= 1'b0;
      else if (trace_done)                      done_traced_q <= 1'b1;
      // op= is the table name of the CDFG; the generator keeps the names of the
      // Phase-1 operations (DELAY, CDFG_DEMO), so the CSV reports are unchanged.
      if (issue_valid_i)
        $display("[cdfg] ACCEPT  cyc=%0d id=%0d rd=%0d op=%s lat=%0d cdfg_id=%0d job_seq=%0d",
                 cyc_q, id_i, rd_i, cdfg_name(cdfg_id_i), cdfg_param_i, cdfg_id_i, seq_q);
      if (eng_take_run)
        $display("[cdfg] DISPAT  cyc=%0d id=%0d cdfg_id=%0d job_seq=%0d",
                 cyc_q, q0_cu.id, q0_cu.cdfg_id, q0_cu.job_seq);
      if (trace_done)
        $display("[cdfg] DONE    cyc=%0d id=%0d engine_lat=%0d cdfg_id=%0d job_seq=%0d",
                 cyc_q, eng_q.id, cyc_q - eng_disp_cyc_q, eng_q.cdfg_id, eng_q.job_seq);
      if (result_valid_o && result_ready_i)
        $display("[cdfg] RESULT  cyc=%0d id=%0d cdfg_id=%0d job_seq=%0d",
                 cyc_q, rbuf_q.id, rbuf_q.cdfg_id, rbuf_q.job_seq);
    end
  end
`endif

endmodule
