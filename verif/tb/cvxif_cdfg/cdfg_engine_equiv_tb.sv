// AutoISA Direct-CI Phase 2 -- lockstep equivalence of the refactored engine
// against the frozen Phase-1 engine.
//
//   dut   : core/cvxif_example/cdfg_engine.sv          (lifecycle + provider)
//   u_ref : verif/tb/cvxif_cdfg/cdfg_engine_phase1_ref.sv (Phase-1 engine, frozen)
//
// Both receive exactly the same inputs every cycle; every output is compared
// every cycle (EQUIV MISMATCH). When built with +define+CDFG_EVENT_TRACE both
// also print their event trace ("[cdfg]" / "[cdfg-ref]"); the runner script
// requires the two streams to be identical.
//
// cdfg_provider_checker watches the new engine <-> provider boundary, so an
// engine that breaks the provider contract fails with CONTRACT VIOLATION even
// if the outputs happen to agree. Further checkers are bound to every
// cdfg_prov_delay, cdfg_prov_demo and cdfg_prov_varmul instance behind its
// dispatcher. The stimulus issues only the two Phase-1 operations (the
// reference knows no others), so varmul stays idle here; its checker is what
// catches an ack or abort routed to it.
//
// Stimulus is random and deliberately harsher than the real core (which never
// kills and never applies result backpressure): commit or kill at any time and
// in any job state, commit paired with issue or delayed, result backpressure in
// phases, queue kept full. A fraction of the phases is "chaos": protocol-illegal
// input (issue into a full queue, duplicate live ids, kill after commit, commits
// for unknown ids) -- the engines must still agree.
//
// Plusargs: +NCYC=<cycles> (default 300000), +SEED=<n> (default 1).
// Ends with "[cdfg_equiv] PASS ..." or $fatal.

module cdfg_engine_equiv_tb;
  import cvxif_instr_pkg::*;

  typedef logic [0:0]        hartid_t;
  typedef logic [4:0]        id_t;
  typedef logic [2:0][31:0]  registers_t;
  typedef struct packed {
    hartid_t hartid;
    id_t     id;
    logic    commit_kill;
  } x_commit_t;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  int unsigned NCYC = 300000;
  int unsigned SEED = 1;

  // ---- shared inputs ---------------------------------------------------------
  logic       issue_valid;
  opcode_t    opcode;
  logic [2:0] latency_sel;
  hartid_t    hartid;
  id_t        id;
  logic [4:0] rd;
  registers_t registers;
  logic       commit_valid;
  x_commit_t  commit;
  logic       result_ready;

  // ---- outputs ---------------------------------------------------------------
  typedef struct packed {
    logic        queue_free;
    logic        result_valid;
    hartid_t     result_hartid;
    id_t         result_id;
    logic [31:0] result_data;
    logic [4:0]  result_rd;
    logic        result_we;
  } outs_t;
  outs_t o_dut, o_ref;

  // The refactored engine describes a job by its CDFG table entry
  // {idx, id, param} (Phase-2 decision 6); the frozen Phase-1 engine takes the
  // opcode and lat_sel. Both are driven from the same stimulus. param is lat_sel
  // zero-extended and deliberately not masked: CDFG_DEMO is driven with lat_sel
  // 4..7 here, which its 2-bit instruction field cannot carry, and the
  // coverage floors below require those jobs.
  cdfg_cfg_pkg::cdfg_idx_t   cdfg_idx;
  cdfg_cfg_pkg::cdfg_id_t    cdfg_id;
  cdfg_cfg_pkg::cdfg_param_t cdfg_param;
  assign cdfg_idx   = (opcode == DELAY) ? cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_DELAY)
                                        : cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO);
  assign cdfg_id    = (opcode == DELAY) ? cdfg_cfg_pkg::CDFG_ID_DELAY : cdfg_cfg_pkg::CDFG_ID_CDFG_DEMO;
  assign cdfg_param = cdfg_cfg_pkg::cdfg_param_t'(latency_sel);

  cdfg_engine #(
      .NrRgprPorts(3), .XLEN(32), .hartid_t(hartid_t), .id_t(id_t),
      .registers_t(registers_t), .x_commit_t(x_commit_t)
  ) dut (
      .clk_i(clk), .rst_ni(rst_n),
      .issue_valid_i(issue_valid),
      .cdfg_idx_i(cdfg_idx), .cdfg_id_i(cdfg_id), .cdfg_param_i(cdfg_param),
      .hartid_i(hartid), .id_i(id), .rd_i(rd), .registers_i(registers),
      .commit_valid_i(commit_valid), .commit_i(commit), .result_ready_i(result_ready),
      .queue_free_o(o_dut.queue_free), .result_valid_o(o_dut.result_valid),
      .result_hartid_o(o_dut.result_hartid), .result_id_o(o_dut.result_id),
      .result_data_o(o_dut.result_data), .result_rd_o(o_dut.result_rd),
      .result_we_o(o_dut.result_we)
  );

  cdfg_engine_phase1_ref #(
      .NrRgprPorts(3), .XLEN(32), .hartid_t(hartid_t), .id_t(id_t),
      .registers_t(registers_t), .x_commit_t(x_commit_t)
  ) u_ref (
      .clk_i(clk), .rst_ni(rst_n),
      .issue_valid_i(issue_valid), .opcode_i(opcode), .latency_sel_i(latency_sel),
      .hartid_i(hartid), .id_i(id), .rd_i(rd), .registers_i(registers),
      .commit_valid_i(commit_valid), .commit_i(commit), .result_ready_i(result_ready),
      .queue_free_o(o_ref.queue_free), .result_valid_o(o_ref.result_valid),
      .result_hartid_o(o_ref.result_hartid), .result_id_o(o_ref.result_id),
      .result_data_o(o_ref.result_data), .result_rd_o(o_ref.result_rd),
      .result_we_o(o_ref.result_we)
  );

  // Provider contract on the new engine's provider boundary.
  cdfg_provider_checker #(
      .XLEN(32), .STATUS_W(1), .NAME("cdfg_engine.i_provider")
  ) chk (
      .clk_i(clk), .rst_ni(rst_n),
      .start_i(dut.prov_start), .abort_i(dut.prov_abort), .ack_i(dut.prov_ack),
      .idle_i(dut.prov_idle), .done_i(dut.prov_done),
      .result_i(dut.prov_result), .status_i(dut.prov_status)
  );

  // Provider contract on every inner provider as well: an ack or abort that the
  // dispatcher (cdfg_dispatch) sends to the wrong provider is invisible at the boundary
  // above, but breaks the contract of the provider that receives it. bind
  // follows the module wherever it is instantiated.
  bind cdfg_prov_delay cdfg_provider_checker #(
      .XLEN(XLEN), .STATUS_W(STATUS_W), .NAME("cdfg_prov_delay")
  ) i_contract_chk (
      .clk_i(clk_i), .rst_ni(rst_ni),
      .start_i(start_i), .abort_i(abort_i), .ack_i(ack_i),
      .idle_i(idle_o), .done_i(done_o), .result_i(result_o), .status_i(status_o)
  );
  bind cdfg_prov_demo cdfg_provider_checker #(
      .XLEN(XLEN), .STATUS_W(STATUS_W), .NAME("cdfg_prov_demo")
  ) i_contract_chk (
      .clk_i(clk_i), .rst_ni(rst_ni),
      .start_i(start_i), .abort_i(abort_i), .ack_i(ack_i),
      .idle_i(idle_o), .done_i(done_o), .result_i(result_o), .status_i(status_o)
  );
  bind cdfg_prov_varmul cdfg_provider_checker #(
      .XLEN(XLEN), .STATUS_W(STATUS_W), .NAME("cdfg_prov_varmul")
  ) i_contract_chk (
      .clk_i(clk_i), .rst_ni(rst_ni),
      .start_i(start_i), .abort_i(abort_i), .ack_i(ack_i),
      .idle_i(idle_o), .done_i(done_o), .result_i(result_o), .status_i(status_o)
  );

  // ---- bookkeeping of live jobs (indexed by {hartid, id}) ---------------------
  logic        live      [64];
  logic        committed [64];
  int unsigned age       [64];

  function automatic int unsigned key(input hartid_t h, input id_t i);
    return {26'b0, h, i};
  endfunction

  function automatic int unsigned pct();
    return $urandom_range(0, 99);
  endfunction

  // A live job, preferring one that still waits for its commit. Returns -1 if none.
  function automatic int pick_live(input logic want_uncommitted);
    int unsigned start;
    start = $urandom_range(0, 63);
    for (int unsigned n = 0; n < 64; n++) begin
      int unsigned k;
      k = (start + n) % 64;
      if (live[k] && (!want_uncommitted || !committed[k])) return int'(k);
    end
    return -1;
  endfunction

  // ---- stimulus phases ---------------------------------------------------------
  int unsigned ph_issue, ph_ready, ph_commit_at_issue, ph_commit;
  logic        ph_chaos;

  task automatic new_phase();
    case ($urandom_range(0, 3))
      0: ph_issue = 95;
      1: ph_issue = 70;
      2: ph_issue = 35;
      default: ph_issue = 10;
    endcase
    case ($urandom_range(0, 4))
      0, 1: ph_ready = 100;
      2: ph_ready = 80;
      3: ph_ready = 40;
      default: ph_ready = 8;
    endcase
    case ($urandom_range(0, 3))
      0, 1: ph_commit_at_issue = 100;   // what the real core does
      2: ph_commit_at_issue = 60;
      default: ph_commit_at_issue = 10;
    endcase
    ph_commit = $urandom_range(10, 60);
    ph_chaos  = ($urandom_range(0, 5) == 0);
  endtask

  int unsigned cyc;
  int unsigned n_chaos_push;

  always @(negedge clk) begin
    issue_valid  = 1'b0;
    commit_valid = 1'b0;
    result_ready = 1'b0;
    if (rst_n) begin
      if (cyc % 1024 == 0) new_phase();
      result_ready = (pct() < ph_ready);

      // ---- issue ----
      if ((pct() < ph_issue) && (o_dut.queue_free || (ph_chaos && pct() < 15))) begin
        logic found;
        found = 1'b0;
        for (int unsigned t = 0; t < 8 && !found; t++) begin
          hartid = hartid_t'($urandom);
          id     = id_t'($urandom);
          found  = !live[key(hartid, id)] || (ph_chaos && pct() < 40);
        end
        if (found) begin
          int unsigned r;
          issue_valid = 1'b1;
          if (!o_dut.queue_free) n_chaos_push++;
          opcode = (pct() < 50) ? DELAY : CDFG_DEMO;
          r      = pct();
          if (r < 35) latency_sel = 3'd0;
          else if (r < 60) latency_sel = 3'd1;
          else if (r < 80) latency_sel = 3'd2;
          else if (r < 90) latency_sel = 3'd3;
          else if (r < 96) latency_sel = 3'd4;
          else latency_sel = 3'($urandom_range(5, 7));
          rd        = 5'($urandom);
          registers = {$urandom, $urandom, $urandom};
          if (pct() < ph_commit_at_issue) begin
            commit_valid = 1'b1;
            commit       = '{hartid: hartid, id: id, commit_kill: 1'b0};
          end
        end
      end

      // ---- commit interface: commit or kill a job at a random time ----
      if (!commit_valid && (pct() < ph_commit)) begin
        int k;
        k = pick_live(1'b1);
        if (k < 0 || (ph_chaos && pct() < 30)) k = pick_live(1'b0);
        if (ph_chaos && pct() < 10) k = int'($urandom_range(0, 63));   // maybe unknown id
        if (k >= 0) begin
          commit_valid       = 1'b1;
          commit.hartid      = hartid_t'(k >> 5);
          commit.id          = id_t'(k);
          // Kill a job that is not committed yet (legal), or anything in chaos.
          commit.commit_kill = (!committed[k] || ph_chaos) && (pct() < 30);
        end
      end
    end
  end

  // ---- checking and coverage (sampled at the clock edge) ------------------------
  int unsigned n_mismatch, n_accept, n_result;
  int unsigned n_kill_q0, n_kill_q1, n_kill_run, n_kill_race, n_kill_buf, n_drop;
  int unsigned n_commit_queue, n_commit_run, n_commit_at_done, n_commit_buf;
  int unsigned n_bp_cycles, n_gate_cycles, n_full_cycles, n_dup_live;
  int unsigned n_op_lat [2][8];
  logic        accepted;

  function automatic logic hit(input logic v, input hartid_t h, input id_t i);
    return commit_valid && v && (h == commit.hartid) && (i == commit.id);
  endfunction

  always @(posedge clk) begin
    if (!rst_n) begin
      cyc = 0;
    end else begin
      cyc = cyc + 1;

      if (o_dut !== o_ref) begin
        n_mismatch++;
        if (n_mismatch <= 5)
          $display("EQUIV MISMATCH cyc=%0d  dut: qfree=%0b valid=%0b hart=%0d id=%0d data=%h rd=%0d we=%0b   ref: qfree=%0b valid=%0b hart=%0d id=%0d data=%h rd=%0d we=%0b",
                   cyc, o_dut.queue_free, o_dut.result_valid, o_dut.result_hartid,
                   o_dut.result_id, o_dut.result_data, o_dut.result_rd, o_dut.result_we,
                   o_ref.queue_free, o_ref.result_valid, o_ref.result_hartid, o_ref.result_id,
                   o_ref.result_data, o_ref.result_rd, o_ref.result_we);
        if (n_mismatch == 5) $fatal(1, "[cdfg_equiv] FAIL: outputs differ (first 5 shown)");
      end

      // ---- coverage, from the new engine's state before the edge ----
      if (commit_valid && commit.commit_kill) begin
        if (hit(dut.q0_q.valid, dut.q0_q.hartid, dut.q0_q.id)) n_kill_q0++;
        if (hit(dut.q1_q.valid, dut.q1_q.hartid, dut.q1_q.id)) n_kill_q1++;
        if (dut.eng_kill && !dut.prov_done) n_kill_run++;
        if (dut.eng_kill && dut.prov_done) n_kill_race++;
        if (dut.rbuf_kill) n_kill_buf++;
      end
      if (commit_valid && !commit.commit_kill) begin
        if (hit(dut.q0_q.valid, dut.q0_q.hartid, dut.q0_q.id) ||
            hit(dut.q1_q.valid, dut.q1_q.hartid, dut.q1_q.id)) n_commit_queue++;
        if (dut.eng_commit && !dut.prov_ack) n_commit_run++;
        if (dut.eng_commit && dut.prov_ack) n_commit_at_done++;
        if (dut.rbuf_commit) n_commit_buf++;
      end
      if (dut.eng_take_drop) n_drop++;
      if (o_dut.result_valid && !result_ready) n_bp_cycles++;
      if (dut.rbuf_q.valid && !dut.rbuf_q.commit_seen && !dut.rbuf_q.killed) n_gate_cycles++;
      if (!o_dut.queue_free) n_full_cycles++;

      // ---- live-job bookkeeping ----
      for (int unsigned k = 0; k < 64; k++) begin
        if (live[k]) begin
          age[k]++;
          if (age[k] > 20000)
            $fatal(1, "[cdfg_equiv] FAIL: job hart=%0d id=%0d live for 20000 cycles (hang)",
                   k >> 5, k & 31);
        end
      end
      if (o_dut.result_valid && result_ready) begin
        n_result++;
        live[key(o_dut.result_hartid, o_dut.result_id)] = 1'b0;
      end
      if (commit_valid) begin
        if (commit.commit_kill) live[key(commit.hartid, commit.id)] = 1'b0;
        else committed[key(commit.hartid, commit.id)] = 1'b1;
      end
      // A job is captured if a queue slot is free after this cycle's pop.
      accepted = issue_valid && (o_dut.queue_free || dut.eng_take_run || dut.eng_take_drop);
      if (accepted) begin
        n_accept++;
        n_op_lat[opcode == DELAY ? 0 : 1][latency_sel]++;
        if (live[key(hartid, id)]) n_dup_live++;
        live[key(hartid, id)]      = 1'b1;
        age[key(hartid, id)]       = 0;
        committed[key(hartid, id)] = commit_valid && !commit.commit_kill &&
                                     (commit.hartid == hartid) && (commit.id == id);
      end
    end
  end

  // ---- run control ---------------------------------------------------------------
  int unsigned n_cov_fail;
  task automatic floor(input int unsigned got, input int unsigned want, input string what);
    if (got < want) begin
      $display("[cdfg_equiv] COVERAGE: %s = %0d, need >= %0d", what, got, want);
      n_cov_fail++;
    end
  endtask

  initial begin
    void'($value$plusargs("NCYC=%d", NCYC));
    void'($value$plusargs("SEED=%d", SEED));
    void'($urandom(SEED));
    issue_valid = 0; commit_valid = 0; result_ready = 0;
    opcode = DELAY; latency_sel = '0; hartid = '0; id = '0; rd = '0; registers = '0; commit = '0;
    n_mismatch = 0; n_accept = 0; n_result = 0; n_chaos_push = 0; n_cov_fail = 0;
    for (int unsigned k = 0; k < 64; k++) begin
      live[k] = 1'b0; committed[k] = 1'b0; age[k] = 0;
    end
    new_phase();
    repeat (4) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    repeat (NCYC) @(posedge clk);

    if (n_mismatch != 0) $fatal(1, "[cdfg_equiv] FAIL: %0d output mismatches", n_mismatch);

    // The run must actually have exercised the lifecycle corners.
    floor(n_accept, NCYC / 40, "jobs accepted");
    floor(n_result, NCYC / 80, "results delivered");
    floor(n_kill_q0, 50, "kill of the queue head");
    floor(n_kill_q1, 50, "kill of the second queue entry");
    floor(n_drop, 50, "killed head dropped without running");
    floor(n_kill_run, 50, "kill while the provider is running");
    floor(n_kill_race, 20, "kill in the cycle the provider is done (kill wins)");
    floor(n_kill_buf, 50, "kill of a buffered result");
    floor(n_commit_queue, 50, "commit while queued");
    floor(n_commit_run, 50, "commit while running");
    floor(n_commit_at_done, 20, "commit in the cycle the result is deposited");
    floor(n_commit_buf, 50, "commit of a buffered result (commit gate)");
    floor(n_bp_cycles, 500, "result backpressure cycles");
    floor(n_gate_cycles, 500, "cycles a result waited for its commit");
    floor(n_full_cycles, 500, "queue-full cycles");
    floor(n_chaos_push, 20, "issue into a full queue (illegal)");
    floor(n_dup_live, 5, "duplicate live id (illegal)");
    for (int unsigned o = 0; o < 2; o++)
      for (int unsigned l = 0; l < 8; l++)
        floor(n_op_lat[o][l], 20, $sformatf("%s lat_sel=%0d jobs", o == 0 ? "DELAY" : "CDFG_DEMO", l));
    if (n_cov_fail != 0) $fatal(1, "[cdfg_equiv] FAIL: %0d coverage floors missed", n_cov_fail);

    $display("[cdfg_equiv] seed=%0d accepted=%0d results=%0d | kill q0/q1/run/race/buffered=%0d/%0d/%0d/%0d/%0d dropped=%0d | commit queued/run/at-done/buffered=%0d/%0d/%0d/%0d | backpressure=%0d gate-wait=%0d queue-full=%0d cycles | illegal: push-when-full=%0d dup-id=%0d",
             SEED, n_accept, n_result, n_kill_q0, n_kill_q1, n_kill_run, n_kill_race, n_kill_buf,
             n_drop, n_commit_queue, n_commit_run, n_commit_at_done, n_commit_buf, n_bp_cycles,
             n_gate_cycles, n_full_cycles, n_chaos_push, n_dup_live);
    $display("[cdfg_equiv] PASS: %0d cycles, outputs identical every cycle, provider contract clean",
             NCYC);
    $finish;
  end

endmodule
