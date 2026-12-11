`timescale 1ns/1ps
//
// cdfg_tb — module-level testbench for cdfg_engine (WS1b).
//
// Drives the engine's CV-X-IF-facing interface directly so it can exercise the
// protocol behaviors the full CVA6 core cannot reach (the real core holds
// commit_kill=0 and result_ready=1 always): the commit/kill matrix (§11.7),
// result backpressure (§11.6), queue-full (§11.5), the kill/done race (§8.4),
// and the commit gate / private-until-commit (§8.1).
//
// Sections 1-11 issue the two Phase-1 operations by opcode (do_issue). Since
// Phase-2 step 9e, sections 12-17 issue by CDFG table index (do_issue_idx) and
// run cus_varmul, whose latency depends on rs2, through the same engine: its
// result and its engine latency (measured below) against a reference, kill while
// running and in the done cycle, result backpressure, a mixed queue and 132
// randomized vectors.
//
// clk and rst_n are driven from C++ (cdfg_tb_main.cpp); stimulus runs in this
// initial block via @(posedge clk) under Verilator --timing.
//
// PASS/FAIL: every check uses the `check()` task, which increments n_fail on a
// mismatch and prints a diagnostic. The final summary is printed before
// $finish; cdfg_tb_main returns nonzero if the sim hangs instead of finishing.
//
module cdfg_tb (
  input logic clk,
  input logic rst_n
);
  import cvxif_instr_pkg::*;

  // ---- concrete type bindings for the parameterized engine ----
  // id_t is wide enough that next_id never wraps within a run, so a job id is
  // never reused while its monitor entries are still live; take_id() stops the
  // run with $fatal if it would wrap.
  typedef logic [0:0]        hartid_t;
  typedef logic [11:0]       id_t;
  localparam int unsigned    NID = 1 << $bits(id_t);  // monitor array entries
  typedef logic [2:0][31:0]  registers_t;            // NrRgprPorts == 3
  typedef struct packed {
    hartid_t hartid;
    id_t     id;
    logic    commit_kill;
  } x_commit_t;

  // ---- DUT I/O ----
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
  // result_ready comes from the test sequence (set_rdy) or, with rdy_rand_en,
  // from a pseudo-random source that is low about a quarter of the cycles.
  logic        rdy_man, rdy_rand_en, rnd_rdy_q;
  logic [31:0] rdy_lcg_q;
  always_ff @(posedge clk) begin
    if (!rst_n) rdy_lcg_q <= 32'h2468_ACE1;
    else        rdy_lcg_q <= rdy_lcg_q * 32'd1664525 + 32'd1013904223;
  end
  assign rnd_rdy_q    = (rdy_lcg_q[31:30] != 2'b00);
  assign result_ready = rdy_rand_en ? rnd_rdy_q : rdy_man;
  logic        queue_free;
  logic        result_valid;
  hartid_t     result_hartid;
  id_t         result_id;
  logic [31:0] result_data;
  logic [4:0]  result_rd;
  logic        result_we;

  // The engine describes a job by its CDFG table entry {idx, id, param}
  // (Phase-2 decision 6); the tests below are written with the Phase-1
  // opcode and lat_sel, converted here. param is lat_sel zero-extended and not
  // masked: the engine and providers pass it through untouched.
  cdfg_cfg_pkg::cdfg_idx_t   cdfg_idx;
  cdfg_cfg_pkg::cdfg_id_t    cdfg_id;
  cdfg_cfg_pkg::cdfg_param_t cdfg_param;
  // do_issue_idx (step 9e) names the table entry directly: by_idx selects it.
  logic                      by_idx;
  cdfg_cfg_pkg::cdfg_idx_t   idx_ov;
  cdfg_cfg_pkg::cdfg_param_t param_ov;
  assign cdfg_idx   = by_idx ? idx_ov
                    : (opcode == DELAY) ? cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_DELAY)
                                        : cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO);
  assign cdfg_id    = by_idx ? cdfg_cfg_pkg::CdfgCfg[idx_ov].id
                    : (opcode == DELAY) ? cdfg_cfg_pkg::CDFG_ID_DELAY : cdfg_cfg_pkg::CDFG_ID_CDFG_DEMO;
  assign cdfg_param = by_idx ? param_ov : cdfg_cfg_pkg::cdfg_param_t'(latency_sel);

  cdfg_engine #(
      .NrRgprPorts (3),
      .XLEN        (32),
      .hartid_t    (hartid_t),
      .id_t        (id_t),
      .registers_t (registers_t),
      .x_commit_t  (x_commit_t)
  ) dut (
      .clk_i(clk), .rst_ni(rst_n),
      .issue_valid_i(issue_valid),
      .cdfg_idx_i(cdfg_idx), .cdfg_id_i(cdfg_id), .cdfg_param_i(cdfg_param),
      .hartid_i(hartid), .id_i(id), .rd_i(rd), .registers_i(registers),
      .commit_valid_i(commit_valid), .commit_i(commit), .result_ready_i(result_ready),
      .queue_free_o(queue_free), .result_valid_o(result_valid),
      .result_hartid_o(result_hartid), .result_id_o(result_id),
      .result_data_o(result_data), .result_rd_o(result_rd), .result_we_o(result_we)
  );

  // Provider contract (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md) on the boundary
  // between the engine and its provider. Passive; $fatal on a violation.
  cdfg_provider_checker #(
      .XLEN(32), .STATUS_W(1), .NAME("cdfg_engine.i_provider")
  ) i_contract_chk (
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

  // ---- result monitor + expected-value storage ----
  // seen[jid]==1 once a result for jid has transferred (result_valid && result_ready).
  // The monitors below are the only writers of their variables (IEEE 1800
  // 9.2.2.4): cleared at reset and, per job, when the engine captures it.
  id_t         next_id;
  logic        seen [NID];
  logic [31:0] seen_data [NID];
  int          transfer_count;
  logic [31:0] exp_data [NID];
  logic        captured;            // the engine takes the offered job this cycle
  assign captured = issue_valid && queue_free;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      transfer_count <= 0;
      seen      <= '{default: 1'b0};   // whole arrays: Verilator 5.008 has no
      seen_data <= '{default: '0};     // non-blocking array writes in a for loop
    end else begin
      if (captured) seen[id] <= 1'b0;
      if (result_valid && result_ready) begin
        seen[result_id]      <= 1'b1;
        seen_data[result_id] <= result_data;
        transfer_count       <= transfer_count + 1;
      end
    end
  end

  // ---- engine latency monitor (step 9e) ----
  // meas_lat[jid]: cycles from the provider's start (the job's dispatch) to the
  // first cycle with done high, as the event trace's engine_lat; -1 until then.
  // n_kill_on_done counts kills sampled in a cycle where the running job's done
  // is high. xfer_seq[jid]: position of jid's result among all result transfers.
  int unsigned mon_cyc, mon_start, n_kill_on_done, n_xfer;
  logic        mon_done_seen;
  int          meas_lat [NID];
  int unsigned xfer_seq [NID];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      mon_cyc <= 0; mon_start <= 0; mon_done_seen <= 1'b0; n_kill_on_done <= 0; n_xfer <= 0;
      meas_lat <= '{default: -1};
      xfer_seq <= '{default: 0};
    end else begin
      mon_cyc <= mon_cyc + 1;
      if (captured) meas_lat[id] <= -1;
      if (dut.prov_start) begin
        mon_start     <= mon_cyc;
        mon_done_seen <= 1'b0;
      end else if (dut.eng_q.valid && dut.prov_done && !mon_done_seen) begin
        meas_lat[dut.eng_q.id] <= int'(mon_cyc - mon_start);
        mon_done_seen          <= 1'b1;
      end
      if (commit_valid && commit.commit_kill && dut.eng_q.valid && dut.prov_done &&
          commit.id == dut.eng_q.id)
        n_kill_on_done <= n_kill_on_done + 1;
      if (result_valid && result_ready) begin
        xfer_seq[result_id] <= n_xfer;
        n_xfer              <= n_xfer + 1;
      end
    end
  end

  // ---- accounting ----
  int n_pass, n_fail;
  string cur_test;

  task check(input cond, input string msg);
    begin
      if (cond) n_pass = n_pass + 1;
      else begin
        n_fail = n_fail + 1;
        $display("[cdfg_tb] FAIL [%s] %s", cur_test, msg);
      end
    end
  endtask

  // The next job id. A wrap would reuse ids whose monitor entries are live.
  function automatic id_t take_id();
    id_t jid = next_id;
    next_id = next_id + 1;
    if (next_id == '0) $fatal(1, "[cdfg_tb] job ids wrapped: widen id_t");
    return jid;
  endfunction

  // ---- primitive driver tasks ----
  // Advance n posedges.
  task tick(input int n);
    int k;
    begin
      for (k = 0; k < n; k = k + 1) @(posedge clk);
    end
  endtask

  // Issue one job, captured on exactly one posedge. with_commit drives the
  // same-cycle non-kill commit that the real core pairs with the issue.
  task do_issue(input opcode_t op, input logic [2:0] lat,
                input logic [31:0] a, b, c, input logic [4:0] rdd,
                input logic with_commit, output id_t jid);
    begin
      @(negedge clk);
      while (!queue_free) @(negedge clk);   // never issue into a full queue
      jid            = take_id();
      issue_valid    = 1'b1;
      opcode         = op;
      latency_sel    = lat;
      hartid         = '0;
      id             = jid;
      rd             = rdd;
      registers[0]   = a; registers[1] = b; registers[2] = c;
      commit_valid   = with_commit;
      commit.hartid  = '0;
      commit.id      = jid;
      commit.commit_kill = 1'b0;
      @(posedge clk);                       // engine captures the job here
      @(negedge clk);
      issue_valid  = 1'b0;
      commit_valid = 1'b0;
    end
  endtask

  // Issue one job but do NOT pair a commit (for the commit-gate test). Refuses
  // to wait on queue_free so the caller controls timing; asserts into a free slot.
  task do_issue_nocommit(input opcode_t op, input logic [2:0] lat,
                         input logic [31:0] a, b, c, input logic [4:0] rdd,
                         output id_t jid);
    begin
      @(negedge clk);
      jid            = take_id();
      issue_valid    = 1'b1;
      opcode         = op;
      latency_sel    = lat;
      hartid         = '0;
      id             = jid;
      rd             = rdd;
      registers[0]   = a; registers[1] = b; registers[2] = c;
      commit_valid   = 1'b0;
      @(posedge clk);
      @(negedge clk);
      issue_valid = 1'b0;
    end
  endtask

  // Issue one job by its CDFG table index (step 9e): any CDFG in the table, with
  // its parameter field as is. Otherwise as do_issue, with the paired commit.
  task do_issue_idx(input int unsigned idx, input cdfg_cfg_pkg::cdfg_param_t prm,
                    input logic [31:0] a, b, c, input logic [4:0] rdd,
                    output id_t jid);
    begin
      @(negedge clk);
      while (!queue_free) @(negedge clk);
      jid            = take_id();
      issue_valid    = 1'b1;
      by_idx         = 1'b1;
      idx_ov         = cdfg_cfg_pkg::cdfg_idx_t'(idx);
      param_ov       = prm;
      hartid         = '0;
      id             = jid;
      rd             = rdd;
      registers[0]   = a; registers[1] = b; registers[2] = c;
      commit_valid   = 1'b1;
      commit.hartid  = '0;
      commit.id      = jid;
      commit.commit_kill = 1'b0;
      @(posedge clk);
      @(negedge clk);
      issue_valid  = 1'b0;
      commit_valid = 1'b0;
      by_idx       = 1'b0;
    end
  endtask

  task do_commit(input id_t jid);
    begin
      @(negedge clk);
      commit_valid = 1'b1; commit.hartid = '0; commit.id = jid; commit.commit_kill = 1'b0;
      @(posedge clk);
      @(negedge clk);
      commit_valid = 1'b0;
    end
  endtask

  task do_kill(input id_t jid);
    begin
      @(negedge clk);
      commit_valid = 1'b1; commit.hartid = '0; commit.id = jid; commit.commit_kill = 1'b1;
      @(posedge clk);
      @(negedge clk);
      commit_valid = 1'b0;
    end
  endtask

  task set_rdy(input logic r);
    begin rdy_man = r; end
  endtask

  // Wait for jid's result, then check it equals expected.
  task expect_result(input id_t jid, input logic [31:0] expected);
    begin
      wait (seen[jid] == 1'b1);
      // settle one cycle so seen_data is visible
      @(posedge clk);
      check(seen_data[jid] == expected,
            $sformatf("jid=%0d result=0x%0h expected=0x%0h", jid, seen_data[jid], expected));
    end
  endtask

  // Assert no result for jid arrives within ncyc cycles.
  task expect_no_result(input id_t jid, input int ncyc);
    begin
      tick(ncyc);
      check(seen[jid] == 1'b0, $sformatf("jid=%0d unexpectedly produced a result", jid));
    end
  endtask

  // Reference for cus_cdfg_demo: rd = ((a*b)+c) ^ (a+c), low 32 bits.
  function [31:0] cdfg_ref(input [31:0] a, b, c);
    cdfg_ref = ((a * b) + c) ^ (a + c);
  endfunction

  // Reference latency of cus_varmul: max(1, bitlen(b)), as the table's
  // "bitlen(b) if b != 0 else 1".
  function automatic int vm_lat(input logic [31:0] b);
    for (int i = 31; i >= 0; i--) if (b[i]) return i + 1;
    return 1;
  endfunction

  // Issue a varmul and check its result and engine latency.
  task varmul_case(input logic [31:0] a, b, input string what);
    id_t j;
    begin
      do_issue_idx(cdfg_cfg_pkg::CDFG_IDX_VARMUL, '0, a, b, 32'h0, 5'd12, j);
      expect_result(j, a * b);
      check(meas_lat[j] == vm_lat(b),
            $sformatf("%s: a=0x%0h b=0x%0h engine_lat %0d, expected %0d",
                      what, a, b, meas_lat[j], vm_lat(b)));
    end
  endtask

  // ---- test sequencer ----
  initial begin
    // init
    issue_valid = 0; opcode = ILLEGAL; latency_sel = 0; hartid = 0; id = 0;
    rd = 0; registers = '0; commit_valid = 0; commit = '0; rdy_man = 1; rdy_rand_en = 0;
    next_id = 0; n_pass = 0; n_fail = 0;
    by_idx = 0; idx_ov = '0; param_ov = '0;
    for (int i = 0; i < NID; i = i + 1) exp_data[i] = 0;

    repeat (20) @(posedge clk);   // past reset

    // =================== 1. functional: cus_delay ===================
    begin
      id_t j; logic [31:0] a;
      cur_test = "delay_functional";
      for (int lat = 0; lat <= 4; lat++) begin
        a = 32'h1000_0000 + lat*7 + 3;
        exp_data[j] = a;   // rd = rs1
        do_issue(DELAY, lat[2:0], a, 32'h0, 32'h0, 5'd10, 1'b1, j);
        expect_result(j, a);
      end
    end

    // =================== 2. functional: cus_cdfg_demo ===================
    begin
      id_t j; logic [31:0] a,b,c,exp;
      cur_test = "cdfg_functional";
      for (int lat = 0; lat <= 3; lat++) begin
        a = 32'h3 + lat; b = 32'h7 - lat; c = 32'h2 + lat;
        exp = cdfg_ref(a,b,c);
        exp_data[j] = exp;
        do_issue(CDFG_DEMO, lat[2:0], a, b, c, 5'd11, 1'b1, j);
        expect_result(j, exp);
      end
    end

    // =================== 3. queue depth: two jobs, in order ===================
    begin
      id_t j0, j1; logic [31:0] a0,a1;
      cur_test = "queue_depth";
      tick(5);
      a0 = 32'hAAAA; a1 = 32'hBBBB;
      exp_data[j0] = a0; exp_data[j1] = a1;
      do_issue(DELAY, 3'd3, a0, 0, 0, 5'd10, 1'b1, j0);  // 8-cycle job
      do_issue(DELAY, 3'd3, a1, 0, 0, 5'd12, 1'b1, j1);  // accepted while #0 runs
      expect_result(j0, a0);
      expect_result(j1, a1);
      check(j1 > j0, "id monotonicity");
    end

    // =================== 4. queue-full backpressure (§11.5) ===================
    begin
      id_t j0,j1,j2,j3;
      cur_test = "queue_full";
      tick(5);
      // Depth-2 queue + 1 engine slot = 3 jobs in flight. Issue three 16-cycle
      // jobs back-to-back: the engine runs j0 while j1,j2 occupy both queue
      // slots -> queue_free deasserts.
      do_issue(DELAY, 3'd4, 32'h1111, 0, 0, 5'd10, 1'b1, j0);  // engine runs this
      do_issue(DELAY, 3'd4, 32'h2222, 0, 0, 5'd11, 1'b1, j1);  // q0
      do_issue(DELAY, 3'd4, 32'h3333, 0, 0, 5'd12, 1'b1, j2);  // q1 -> full
      @(negedge clk);
      check(queue_free == 1'b0, "queue full (engine busy + 2 queued)");
      // A fourth offer while full must NOT be captured.
      j3 = next_id;
      issue_valid = 1'b1; opcode = DELAY; latency_sel = 3'd4; hartid = 0;
      id = j3; rd = 5'd13; registers[0] = 32'h4444; registers[1] = 0; registers[2] = 0;
      commit_valid = 1'b1; commit.hartid = 0; commit.id = j3; commit.commit_kill = 1'b0;
      @(posedge clk);
      @(negedge clk);
      issue_valid = 1'b0; commit_valid = 1'b0;
      tick(60);                                             // drain everything
      check(seen[j0] && seen[j1] && seen[j2], "three queued jobs drained");
      check(seen[j3] == 1'b0, "fourth offer not accepted while full");
      @(negedge clk);
      check(queue_free == 1'b1, "queue_free recovers after drain");
    end

    // =================== 5. result backpressure (§11.6) ===================
    begin
      id_t j; int tc0; logic [31:0] d0;
      int widths[4];
      cur_test = "result_backpressure";
      widths[0]=1; widths[1]=2; widths[2]=4; widths[3]=8;
      tick(5); set_rdy(1);
      do_issue(DELAY, 3'd0, 32'hCAFE, 0, 0, 5'd9, 1'b1, j);  // quick result
      wait (result_valid == 1'b1);
      @(posedge clk);
      d0 = result_data;
      foreach (widths[w]) begin
        set_rdy(0);
        for (int k = 0; k < widths[w]; k++) begin
          @(posedge clk);
          check(result_valid == 1'b1, $sformatf("result_valid held (hold %0d)", widths[w]));
          check(result_data == d0, $sformatf("result_data stable (hold %0d)", widths[w]));
        end
        tc0 = transfer_count;
        set_rdy(1);
        @(posedge clk);  // exactly one transfer on release
        @(negedge clk);
        check(transfer_count == tc0 + 1, $sformatf("exactly one transfer on release (hold %0d)", widths[w]));
        check(seen[j], "job result recorded after release");
        if (widths[w] != 8) begin
          do_issue(DELAY, 3'd0, 32'hBEEF + widths[w], 0, 0, 5'd9, 1'b1, j);
          wait (result_valid == 1'b1);
          @(posedge clk); d0 = result_data;
        end
      end
      set_rdy(1);
    end

    // =================== 6. kill queued (§11.7) ===================
    begin
      id_t jA, jB;
      cur_test = "kill_queued";
      tick(5);
      do_issue(DELAY, 3'd4, 32'hA1, 0, 0, 5'd10, 1'b1, jA);  // long, running
      do_issue(DELAY, 3'd4, 32'hB2, 0, 0, 5'd11, 1'b1, jB);  // queued behind A
      do_kill(jB);                       // kill before B dispatches
      expect_no_result(jB, 50);          // B never produces a result
      check(seen[jA], "A still completes");  // A unaffected
      expect_result(jA, 32'hA1);
    end

    // =================== 7. kill running (§11.7) ===================
    begin
      id_t j;
      cur_test = "kill_running";
      tick(5);
      do_issue(DELAY, 3'd4, 32'hC3, 0, 0, 5'd10, 1'b1, j);  // 16-cycle, running
      tick(3);                            // mid-compute
      do_kill(j);
      expect_no_result(j, 50);            // aborted -> no result
    end

    // =================== 8. kill done (§11.7) ===================
    begin
      id_t j;
      cur_test = "kill_done";
      tick(5); set_rdy(0);               // block result drain so it buffers
      do_issue(DELAY, 3'd0, 32'hD4, 0, 0, 5'd10, 1'b1, j);  // quick compute
      wait (result_valid == 1'b1);        // compute done, buffered, held by !ready
      @(posedge clk);
      do_kill(j);                         // kill the buffered result
      set_rdy(1);
      expect_no_result(j, 20);            // buffered result deleted -> no transfer
    end

    // =================== 9. kill/done race (§8.4) ===================
    begin
      id_t j;
      cur_test = "kill_done_race";
      tick(5); set_rdy(1);
      do_issue(DELAY, 3'd4, 32'hE5, 0, 0, 5'd10, 1'b1, j);  // 16-cycle
      // The done/deposit cycle is ~17 posedges after capture (1 dispatch + 16
      // compute). do_kill samples its commit one posedge after we land, so
      // tick(16) puts the kill on the done cycle, exercising the same-cycle
      // race. The RTL rule "kill wins over engine_done" is the deposit_now =
      // ... && !eng_killed_now gate plus the killed-first FSM branch.
      tick(16);
      do_kill(j);
      expect_no_result(j, 30);            // kill wins -> no result
    end

    // =================== 10. commit gate / private-until-commit (§8.1) ===================
    begin
      id_t j; logic [31:0] a;
      cur_test = "commit_gate";
      tick(5); set_rdy(1);
      a = 32'hF6;
      do_issue_nocommit(DELAY, 3'd0, a, 0, 0, 5'd10, j);  // no commit at issue
      // compute finishes quickly but result must stay private (no commit_seen)
      tick(10);
      check(seen[j] == 1'b0, "no result before commit (private)");
      do_commit(j);                       // authorize
      expect_result(j, a);                // now it emits
    end

    // =================== 11. randomized correctness (§11.1, 100+ vectors/op) ===
    // Drives the engine directly with LCG-random operands, so this is pure
    // engine datapath correctness (the full-core C test covers this for
    // cus_delay; cus_cdfg_demo randomized lives here because the core's CV-X-IF
    // rs3 forwarding is unreliable under a tight RAW on rs3).
    begin
      id_t j; logic [31:0] a,b,c,expv,seed; logic [2:0] latv;
      cur_test = "randomized_100plus";
      tick(5); set_rdy(1);
      seed = 32'h12345678;
      // 120 cus_cdfg_demo vectors across the 4 latencies.
      for (int v = 0; v < 120; v++) begin
        seed = seed * 32'd1664525 + 32'd1013904223; a = seed;
        seed = seed * 32'd1664525 + 32'd1013904223; b = seed;
        seed = seed * 32'd1664525 + 32'd1013904223; c = seed;
        expv = cdfg_ref(a, b, c);
        latv = v[1:0];                 // cycles 0..3
        do_issue(CDFG_DEMO, latv, a, b, c, 5'd11, 1'b1, j);
        expect_result(j, expv);
      end
      // 150 cus_delay vectors across the 5 latencies.
      for (int v = 0; v < 150; v++) begin
        seed = seed * 32'd1664525 + 32'd1013904223; a = seed;
        latv = v % 5;                  // cycles 0..4
        do_issue(DELAY, latv, a, 32'h0, 32'h0, 5'd10, 1'b1, j);
        expect_result(j, a);
      end
    end

    // ======== Phase-2 step 9e: issue by table index; cus_varmul ========
    // =================== 12. varmul: shortest, middle, longest ===================
    begin
      cur_test = "varmul_functional";
      tick(5); set_rdy(1);
      varmul_case(32'h1234_5678, 32'h0, "b=0");                // 1 cycle
      varmul_case(32'hFFFF_FFFF, 32'h1, "b=1");                // 1 cycle
      varmul_case(32'h0000_0007, 32'h0000_0080, "b=2^7");      // 8 cycles
      varmul_case(32'hDEAD_BEEF, 32'h0000_0FFF, "b=2^12-1");   // 12 cycles
      varmul_case(32'h0000_0003, 32'h8000_0000, "b=2^31");     // 32 cycles
      varmul_case(32'hFFFF_FFFF, 32'hFFFF_FFFF, "b=-1");       // 32 cycles
    end

    // =================== 13. varmul: kill while running ===================
    begin
      id_t j;
      cur_test = "varmul_kill_running";
      tick(5);
      do_issue_idx(cdfg_cfg_pkg::CDFG_IDX_VARMUL, '0, 32'h55, 32'hFFFF_FFFF, 32'h0, 5'd12, j);
      tick(5);                            // mid-compute (32-cycle job)
      do_kill(j);
      expect_no_result(j, 60);            // aborted -> no result
      varmul_case(32'h0000_0101, 32'h0000_0303, "after abort");  // provider usable again
    end

    // =================== 14. varmul: kill in the done cycle ===================
    begin
      id_t j; int unsigned k0;
      cur_test = "varmul_kill_done_race";
      tick(5); set_rdy(1); k0 = n_kill_on_done;
      // b = 2^15: 16 cycles, the same timing as section 9's 16-cycle delay, so the
      // kill is sampled in the done cycle; n_kill_on_done confirms it.
      do_issue_idx(cdfg_cfg_pkg::CDFG_IDX_VARMUL, '0, 32'h77, 32'h0000_8000, 32'h0, 5'd12, j);
      tick(16);
      do_kill(j);
      expect_no_result(j, 30);            // kill wins -> no result
      check(n_kill_on_done == k0 + 1, "the kill was sampled in the done cycle");
    end

    // =================== 15. varmul: result backpressure ===================
    begin
      id_t j; int tc0; logic [31:0] d0, a, b;
      int widths[4];
      cur_test = "varmul_backpressure";
      widths[0]=1; widths[1]=2; widths[2]=4; widths[3]=8;
      tick(5); set_rdy(1);
      foreach (widths[w]) begin
        a = 32'h1357_9BDF + widths[w]; b = 32'h0000_0F00 + widths[w];   // 12 cycles
        set_rdy(0);
        do_issue_idx(cdfg_cfg_pkg::CDFG_IDX_VARMUL, '0, a, b, 32'h0, 5'd9, j);
        wait (result_valid == 1'b1);
        @(posedge clk);
        d0 = result_data;
        check(d0 == a * b, $sformatf("buffered varmul result (hold %0d)", widths[w]));
        for (int k = 0; k < widths[w]; k++) begin
          @(posedge clk);
          check(result_valid == 1'b1, $sformatf("result_valid held (hold %0d)", widths[w]));
          check(result_data == d0, $sformatf("result_data stable (hold %0d)", widths[w]));
        end
        tc0 = transfer_count;
        set_rdy(1);
        @(posedge clk);
        @(negedge clk);
        check(transfer_count == tc0 + 1, $sformatf("exactly one transfer on release (hold %0d)", widths[w]));
        check(seen[j] && seen_data[j] == a * b, "varmul result recorded after release");
        check(meas_lat[j] == vm_lat(b), $sformatf("engine_lat %0d under backpressure", meas_lat[j]));
      end
      set_rdy(1);
    end

    // =================== 16. mixed queue: delay -> varmul -> demo ===================
    begin
      id_t jd, jv, jm;
      cur_test = "mixed_queue";
      tick(5); set_rdy(1);
      do_issue_idx(cdfg_cfg_pkg::CDFG_IDX_DELAY, 7'd3, 32'hD1, 32'h0, 32'h0, 5'd10, jd);     // 8
      do_issue_idx(cdfg_cfg_pkg::CDFG_IDX_VARMUL, '0, 32'h9E37_79B9, 32'h0000_0ABC, 32'h0,
                   5'd11, jv);                                                               // 12
      do_issue_idx(cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO, 7'd1, 32'h3, 32'h5, 32'h7, 5'd12, jm); // 6
      expect_result(jd, 32'hD1);
      expect_result(jv, 32'h9E37_79B9 * 32'h0000_0ABC);
      expect_result(jm, cdfg_ref(32'h3, 32'h5, 32'h7));
      check(meas_lat[jd] == 8 && meas_lat[jv] == 12 && meas_lat[jm] == 6,
            $sformatf("engine_lat delay/varmul/demo %0d/%0d/%0d, expected 8/12/6",
                      meas_lat[jd], meas_lat[jv], meas_lat[jm]));
      check(xfer_seq[jd] < xfer_seq[jv] && xfer_seq[jv] < xfer_seq[jm], "results in issue order");
    end

    // =================== 17. varmul randomized (132 vectors) ===================
    // b's bit length runs over 0..32, four vectors each (a uniform b would almost
    // always take 31 or 32 cycles); a and the bits below b's top bit from the LCG.
    begin
      logic [31:0] a, b, r, seed;
      cur_test = "varmul_randomized";
      tick(5); set_rdy(1);
      seed = 32'h0BAD_5EED;
      for (int bl = 0; bl <= 32; bl++) begin
        for (int v = 0; v < 4; v++) begin
          seed = seed * 32'd1664525 + 32'd1013904223; a = seed;
          seed = seed * 32'd1664525 + 32'd1013904223; r = seed;
          if (bl == 0)       b = 32'h0;
          else if (bl == 32) b = r | 32'h8000_0000;
          else               b = (r & ((32'h1 << bl) - 1)) | (32'h1 << (bl - 1));
          varmul_case(a, b, "randomized");
        end
      end
    end

    // =================== summary ===================
    tick(20);
    $display("[cdfg_tb] ============================================================");
    $display("[cdfg_tb] SUMMARY: %0d checks passed, %0d FAILED", n_pass, n_fail);
    if (n_fail == 0) $display("[cdfg_tb] ALL CASES PASSED");
    else             $display("[cdfg_tb] SOME CASES FAILED");
    $display("[cdfg_tb] ============================================================");
    if (n_fail != 0) $fatal(1, "[cdfg_tb] failing cases present");
    $finish;
  end
endmodule
