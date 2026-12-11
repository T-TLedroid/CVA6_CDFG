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
// randomized vectors. Sections 1-17 stay as they are (Phase-2 decision 20); a
// subtotal line after section 17 reports their checks.
//
// Section 18 (Phase-2 step 11c) runs the protocol matrix for every CDFG in the
// table, with the reference and latency generated from it (cdfg_ref_pkg): every
// legal parameter value with corner operands, kill queued / running / in the
// done cycle / buffered (each confirmed by the kill-state monitor), result
// backpressure 1/2/4/8, queue-full, the commit gate and 100 randomized jobs.
// Sections 19-20 (step 11d) mix CDFGs: every ordered pair back to back, and a
// randomized stream of 300 jobs with random gaps (down to consecutive cycles)
// and result_ready low about a quarter of the cycles. A new CDFG needs no change
// here.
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

  // ---- kill-state monitor (step 11c) ----
  // kill_state[jid]: where the job was in the engine at the posedge that sampled
  // its kill. KS_HELD (done, but no longer in its first done cycle, while in the
  // engine slot) cannot happen: a job starts only when the result buffer is free
  // and only the engine slot fills it, so the slot is acked in its first done
  // cycle. n_done_held counts every cycle with a held done, killed or not; it
  // must stay 0. n_kill[s] counts kills per state.
  localparam int unsigned KS_NONE = 0, KS_QUEUED = 1, KS_RUNNING = 2, KS_DONE = 3,
                          KS_BUFFERED = 4, KS_HELD = 5;
  logic [2:0]  kill_state [NID];
  int unsigned n_kill [6];
  int unsigned n_done_held;
  logic        kill_now;
  assign kill_now = commit_valid && commit.commit_kill;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      kill_state  <= '{default: 3'(KS_NONE)};
      n_kill      <= '{default: 0};
      n_done_held <= 0;
    end else begin
      if (dut.eng_q.valid && dut.prov_done && mon_done_seen) n_done_held <= n_done_held + 1;
      if (captured) kill_state[id] <= 3'(KS_NONE);
      if (kill_now) begin
        if ((dut.q0_q.valid && dut.q0_q.id == commit.id) ||
            (dut.q1_q.valid && dut.q1_q.id == commit.id)) begin
          kill_state[commit.id] <= 3'(KS_QUEUED);   n_kill[KS_QUEUED] <= n_kill[KS_QUEUED] + 1;
        end else if (dut.eng_q.valid && dut.eng_q.id == commit.id && !dut.prov_done) begin
          kill_state[commit.id] <= 3'(KS_RUNNING);  n_kill[KS_RUNNING] <= n_kill[KS_RUNNING] + 1;
        end else if (dut.eng_q.valid && dut.eng_q.id == commit.id && !mon_done_seen) begin
          kill_state[commit.id] <= 3'(KS_DONE);     n_kill[KS_DONE] <= n_kill[KS_DONE] + 1;
        end else if (dut.eng_q.valid && dut.eng_q.id == commit.id) begin
          kill_state[commit.id] <= 3'(KS_HELD);     n_kill[KS_HELD] <= n_kill[KS_HELD] + 1;
        end else if (dut.rbuf_q.valid && dut.rbuf_q.id == commit.id) begin
          kill_state[commit.id] <= 3'(KS_BUFFERED); n_kill[KS_BUFFERED] <= n_kill[KS_BUFFERED] + 1;
        end else begin
          n_kill[KS_NONE] <= n_kill[KS_NONE] + 1;
        end
      end
    end
  end

  // ---- queue-timing coverage (step 11d) ----
  // n_push_pop: cycles in which the engine takes a new job while the queue head
  // leaves (dispatched or dropped). n_stall: cycles with a result offered and
  // result_ready low.
  int unsigned n_push_pop, n_stall;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      n_push_pop <= 0; n_stall <= 0;
    end else begin
      if (captured && (dut.eng_take_run || dut.eng_take_drop)) n_push_pop <= n_push_pop + 1;
      if (result_valid && !result_ready) n_stall <= n_stall + 1;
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

  // ---- table-driven matrix (step 11c) ----
  // Every CDFG in cdfg_cfg_pkg, with the reference and latency generated from
  // the table (cdfg_ref_pkg, decision 18), so a new CDFG needs no case here.
  typedef struct packed {
    logic [31:0]               a, b, c;
    cdfg_cfg_pkg::cdfg_param_t prm;
  } mjob_t;

  logic [31:0] mx_seed;   // written only by the test sequence

  function automatic logic [31:0] mx_rand();
    mx_seed = mx_seed * 32'd1664525 + 32'd1013904223;
    return mx_seed;
  endfunction

  // A value whose bit length is uniform over 0..32.
  function automatic logic [31:0] mx_bl_draw();
    int unsigned bl;
    logic [63:0] r;
    bl = (mx_rand() >> 16) % 33;
    r  = 64'(mx_rand());
    if (bl == 0) return 32'h0;
    return 32'((r & ((64'd1 << bl) - 1)) | (64'd1 << (bl - 1)));
  endfunction

  function automatic logic [31:0] mx_ref(input int unsigned ix, input mjob_t jb);
    return 32'(cdfg_ref_pkg::cdfg_ref_result(ix, 64'(jb.a), 64'(jb.b), 64'(jb.c), jb.prm, 32));
  endfunction

  function automatic int mx_lat(input int unsigned ix, input mjob_t jb);
    return int'(cdfg_ref_pkg::cdfg_ref_latency(ix, 64'(jb.a), 64'(jb.b), 64'(jb.c), jb.prm, 32));
  endfunction

  function automatic logic [31:0] mx_corner(input int unsigned p);
    case (p)
      0:       return 32'h0;
      1:       return 32'h1;
      2:       return 32'hFFFF_FFFF;
      default: return 32'h8000_0000;
    endcase
  endfunction

  // Corner job m (0..63) with the k-th legal parameter value: register slot s
  // takes corner (m >> 2s) & 3 if the CDFG reads it, noise otherwise. Returns 0
  // (no job) when m puts a corner other than 0 on a slot the CDFG does not read.
  function automatic logic mx_corner_job(input int unsigned ix, k, m,
                                         input logic [31:0] noise, output mjob_t jb);
    logic [2:0]  rr;
    logic [31:0] v [3];
    int unsigned p;
    rr = cdfg_cfg_pkg::CdfgCfg[ix].register_read;
    jb = '0;
    for (int s = 0; s < 3; s++) begin
      p = (m >> (2 * s)) & 3;
      if (!rr[s] && p != 0) return 1'b0;
      v[s] = rr[s] ? mx_corner(p) : noise;
    end
    jb.a = v[0]; jb.b = v[1]; jb.c = v[2];
    jb.prm = cdfg_ref_pkg::cdfg_param_val(ix, k);
    return 1'b1;
  endfunction

  // A random job: a legal parameter value, operands with bit length uniform.
  function automatic mjob_t mx_rand_job(input int unsigned ix);
    mjob_t jb;
    jb.prm = cdfg_ref_pkg::cdfg_param_val(ix, (mx_rand() >> 8) % cdfg_ref_pkg::cdfg_nb_param_vals(ix));
    jb.a = mx_bl_draw(); jb.b = mx_bl_draw(); jb.c = mx_bl_draw();
    return jb;
  endfunction

  // Issue one job of table index ix, with or without the paired commit.
  task automatic mx_issue(input int unsigned ix, input mjob_t jb, input logic with_commit,
                          output id_t jid);
    @(negedge clk);
    while (!queue_free) @(negedge clk);
    jid                = take_id();
    issue_valid        = 1'b1;
    by_idx             = 1'b1;
    idx_ov             = cdfg_cfg_pkg::cdfg_idx_t'(ix);
    param_ov           = jb.prm;
    hartid             = '0;
    id                 = jid;
    rd                 = 5'(10 + ix);
    registers[0]       = jb.a; registers[1] = jb.b; registers[2] = jb.c;
    commit_valid       = with_commit;
    commit.hartid      = '0;
    commit.id          = jid;
    commit.commit_kill = 1'b0;
    @(posedge clk);
    @(negedge clk);
    issue_valid  = 1'b0;
    commit_valid = 1'b0;
    by_idx       = 1'b0;
  endtask

  // Wait for jid's result; check it and its engine latency against the table.
  task automatic mx_expect(input int unsigned ix, input mjob_t jb, input id_t jid,
                           input string what);
    expect_result(jid, mx_ref(ix, jb));
    check(meas_lat[jid] == mx_lat(ix, jb),
          $sformatf("%s: jid=%0d a=0x%0h b=0x%0h c=0x%0h param=0x%0h engine_lat %0d, expected %0d",
                    what, jid, jb.a, jb.b, jb.c, jb.prm, meas_lat[jid], mx_lat(ix, jb)));
  endtask

  // One functional job (after a kill: the provider is usable again).
  task automatic mx_one(input int unsigned ix, input mjob_t jb, input string what);
    id_t j;
    mx_issue(ix, jb, 1'b1, j);
    mx_expect(ix, jb, j, what);
  endtask

  function automatic string ks_name(input logic [2:0] s);
    case (s)
      3'(KS_QUEUED):   return "queued";
      3'(KS_RUNNING):  return "running";
      3'(KS_DONE):     return "done cycle";
      3'(KS_BUFFERED): return "buffered";
      3'(KS_HELD):     return "held in the engine slot";
      default:         return "not in the engine";
    endcase
  endfunction

  task automatic mx_kill_check(input id_t jid, input int unsigned want);
    do_kill(jid);
    check(kill_state[jid] == 3'(want),
          $sformatf("jid=%0d killed %s, intended %s", jid, ks_name(kill_state[jid]),
                    ks_name(3'(want))));
  endtask

  int unsigned mx_na;   // kill-while-running cases not reachable (latency < 3)

  // The protocol matrix for table index ix.
  task automatic mx_cdfg(input int unsigned ix);
    string       nm;
    int unsigned np, nfunc, kq, kr, kd, kb, k0;
    int          lmin, lmax, l;
    mjob_t       jb, jmin, jmax;
    mjob_t       jq [3];
    id_t         j, jx, jblk, j4;
    id_t         jfull [3];
    logic [31:0] d0;
    int          tc0;
    int          widths [4];
    nm = cdfg_cfg_pkg::cdfg_name(cdfg_cfg_pkg::CdfgCfg[ix].id);
    np = cdfg_ref_pkg::cdfg_nb_param_vals(ix);
    kq = n_kill[KS_QUEUED]; kr = n_kill[KS_RUNNING]; kd = n_kill[KS_DONE];
    kb = n_kill[KS_BUFFERED];
    widths[0] = 1; widths[1] = 2; widths[2] = 4; widths[3] = 8;

    // The shortest and the longest job over the legal parameters x corners.
    lmin = 32'h7FFF_FFFF; lmax = 0; jmin = '0; jmax = '0;
    for (int unsigned k = 0; k < np; k++)
      for (int unsigned m = 0; m < 64; m++)
        if (mx_corner_job(ix, k, m, 32'h0, jb)) begin
          l = mx_lat(ix, jb);
          if (l < lmin) begin lmin = l; jmin = jb; end
          if (l > lmax) begin lmax = l; jmax = jb; end
        end

    // 1. functional: every legal parameter value x corner operands
    cur_test = {"matrix_", nm, "_functional"};
    tick(5); set_rdy(1);
    nfunc = 0;
    for (int unsigned k = 0; k < np; k++)
      for (int unsigned m = 0; m < 64; m++)
        if (mx_corner_job(ix, k, m, mx_rand(), jb)) begin
          mx_one(ix, jb, "functional");
          nfunc++;
        end

    // 2. kill queued: a blocker fills the result buffer (result_ready low), so
    //    the job stays in the queue whatever its latency.
    cur_test = {"matrix_", nm, "_kill_queued"};
    tick(5); set_rdy(0);
    mx_issue(ix, jmin, 1'b1, jblk);
    wait (result_valid == 1'b1);
    @(posedge clk);
    mx_issue(ix, jmax, 1'b1, jx);
    mx_kill_check(jx, KS_QUEUED);
    set_rdy(1);
    expect_result(jblk, mx_ref(ix, jmin));
    expect_no_result(jx, lmax + 10);
    mx_one(ix, jmax, "after kill queued");

    // 3. kill running: the longest job, killed halfway
    cur_test = {"matrix_", nm, "_kill_running"};
    tick(5); set_rdy(1);
    if (lmax >= 3) begin
      mx_issue(ix, jmax, 1'b1, jx);
      tick(lmax / 2);
      mx_kill_check(jx, KS_RUNNING);
      expect_no_result(jx, lmax + 10);
      mx_one(ix, jmax, "after kill running");
    end else begin
      mx_na++;
      $display("[cdfg_tb] matrix %s: kill while running N/A (longest job %0d cycles, needs 3)",
               nm, lmax);
    end

    // 4. kill in the done cycle (the race; the kill wins), shortest and longest job.
    //    The kill is sampled lat + 1 posedges after the issue: one to dispatch,
    //    lat to done (as in sections 9 and 14).
    for (int t = 0; t < 2; t++) begin
      cur_test = {"matrix_", nm, t == 0 ? "_kill_done_race_min" : "_kill_done_race_max"};
      jb = (t == 0) ? jmin : jmax;
      l  = (t == 0) ? lmin : lmax;
      tick(5); set_rdy(1); k0 = n_kill_on_done;
      mx_issue(ix, jb, 1'b1, jx);
      tick(l);
      mx_kill_check(jx, KS_DONE);
      check(n_kill_on_done == k0 + 1, "the kill was sampled in the done cycle");
      expect_no_result(jx, l + 10);
      mx_one(ix, jb, "after kill in the done cycle");
    end

    // 5. kill buffered: done, held in the result buffer by result_ready low
    cur_test = {"matrix_", nm, "_kill_buffered"};
    tick(5); set_rdy(0);
    mx_issue(ix, jmin, 1'b1, jx);
    wait (result_valid == 1'b1);
    @(posedge clk);
    mx_kill_check(jx, KS_BUFFERED);
    set_rdy(1);
    expect_no_result(jx, 20);
    mx_one(ix, jmin, "after kill buffered");
    // 6. (after each kill above, mx_one: the provider is usable again)

    // 7. result backpressure 1/2/4/8
    cur_test = {"matrix_", nm, "_backpressure"};
    tick(5); set_rdy(1);
    foreach (widths[w]) begin
      jb = mx_rand_job(ix);
      set_rdy(0);
      mx_issue(ix, jb, 1'b1, j);
      wait (result_valid == 1'b1);
      @(posedge clk);
      d0 = result_data;
      check(d0 == mx_ref(ix, jb), $sformatf("buffered result 0x%0h, expected 0x%0h (hold %0d)",
                                             d0, mx_ref(ix, jb), widths[w]));
      for (int k = 0; k < widths[w]; k++) begin
        @(posedge clk);
        check(result_valid == 1'b1, $sformatf("result_valid held (hold %0d)", widths[w]));
        check(result_data == d0, $sformatf("result_data stable (hold %0d)", widths[w]));
      end
      tc0 = transfer_count;
      set_rdy(1);
      @(posedge clk);
      @(negedge clk);
      check(transfer_count == tc0 + 1,
            $sformatf("exactly one transfer on release (hold %0d)", widths[w]));
      check(seen[j] && seen_data[j] == mx_ref(ix, jb), "result recorded after release");
      check(meas_lat[j] == mx_lat(ix, jb),
            $sformatf("engine_lat %0d under backpressure, expected %0d", meas_lat[j], mx_lat(ix, jb)));
    end

    // 8. queue-full: with result_ready low the engine holds three jobs (result
    //    buffer, then the two queue entries; the engine slot cannot start), at
    //    any latency. A fourth offer is not taken.
    cur_test = {"matrix_", nm, "_queue_full"};
    tick(5); set_rdy(0);
    for (int q = 0; q < 3; q++) begin
      jq[q] = mx_rand_job(ix);
      mx_issue(ix, jq[q], 1'b1, jfull[q]);
    end
    tick(lmax + 5);
    @(negedge clk);
    check(queue_free == 1'b0, "queue full: three jobs held with result_ready low");
    j4 = take_id();
    issue_valid = 1'b1; by_idx = 1'b1; idx_ov = cdfg_cfg_pkg::cdfg_idx_t'(ix);
    param_ov = jq[0].prm; id = j4; rd = 5'(10 + ix);
    registers[0] = jq[0].a; registers[1] = jq[0].b; registers[2] = jq[0].c;
    @(posedge clk);
    @(negedge clk);
    issue_valid = 1'b0; by_idx = 1'b0;
    tick(5);
    check(!seen[jfull[0]] && !seen[jfull[1]] && !seen[jfull[2]],
          "no transfer while result_ready is low");
    set_rdy(1);
    for (int q = 0; q < 3; q++) mx_expect(ix, jq[q], jfull[q], "queue-full job");
    check(xfer_seq[jfull[0]] < xfer_seq[jfull[1]] && xfer_seq[jfull[1]] < xfer_seq[jfull[2]],
          "queue-full results in issue order");
    tick(lmax + 10);
    check(seen[j4] == 1'b0, "fourth offer not accepted while full");
    @(negedge clk);
    check(queue_free == 1'b1, "queue_free back after the drain");

    // 9. commit gate: no result before the commit
    cur_test = {"matrix_", nm, "_commit_gate"};
    tick(5); set_rdy(1);
    mx_issue(ix, jmax, 1'b0, jx);
    tick(lmax + 10);
    check(seen[jx] == 1'b0, "no result before commit (private)");
    do_commit(jx);
    mx_expect(ix, jmax, jx, "after the commit");

    // 10. randomized
    cur_test = {"matrix_", nm, "_randomized"};
    tick(5); set_rdy(1);
    for (int v = 0; v < 100; v++) mx_one(ix, mx_rand_job(ix), "randomized");

    $display("[cdfg_tb] matrix %-9s functional %0d, kills queued/running/done/buffered %0d/%0d/%0d/%0d, backpressure 1/2/4/8, queue-full, commit gate, randomized 100; latency %0d..%0d",
             nm, nfunc, n_kill[KS_QUEUED] - kq, n_kill[KS_RUNNING] - kr, n_kill[KS_DONE] - kd,
             n_kill[KS_BUFFERED] - kb, lmin, lmax);
  endtask

  // Two jobs back to back, the second queued behind the first (step 11d).
  task automatic mx_pair(input int unsigned ia, ib);
    mjob_t ja, jb;
    id_t   ka, kb;
    string na, nb;
    na = cdfg_cfg_pkg::cdfg_name(cdfg_cfg_pkg::CdfgCfg[ia].id);
    nb = cdfg_cfg_pkg::cdfg_name(cdfg_cfg_pkg::CdfgCfg[ib].id);
    cur_test = {"pair_", na, "_then_", nb};
    tick(5); set_rdy(1);
    ja = mx_rand_job(ia);
    jb = mx_rand_job(ib);
    mx_issue(ia, ja, 1'b1, ka);
    mx_issue(ib, jb, 1'b1, kb);
    mx_expect(ia, ja, ka, "first of the pair");
    mx_expect(ib, jb, kb, "second of the pair");
    check(xfer_seq[ka] < xfer_seq[kb], "pair results in issue order");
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

    // Sections 1-17 are the Phase-1 and step-9e cases, unchanged since step 11a.
    $display("[cdfg_tb] sections 1-17: %0d checks passed, %0d FAILED", n_pass, n_fail);

    // ===== Phase-2 step 11c: the protocol matrix for every CDFG in the table =====
    // =================== 18. per-CDFG matrix ===================
    begin
      int unsigned kq, kr, kd, kb;
      kq = n_kill[KS_QUEUED]; kr = n_kill[KS_RUNNING]; kd = n_kill[KS_DONE];
      kb = n_kill[KS_BUFFERED];
      mx_seed = 32'h1157_C0DE; mx_na = 0;
      for (int unsigned ix = 0; ix < cdfg_cfg_pkg::NbCdfg; ix++) mx_cdfg(ix);
      cur_test = "matrix_invariants";
      tick(20);
      check(n_done_held == 0,
            $sformatf("%0d cycles with a done job held in the engine slot", n_done_held));
      check(n_kill[KS_HELD] == 0 && n_kill[KS_NONE] == 0,
            $sformatf("%0d kills of a held job, %0d of a job not in the engine",
                      n_kill[KS_HELD], n_kill[KS_NONE]));
      $display("[cdfg_tb] matrix: %0d CDFGs, kills queued/running/done/buffered %0d/%0d/%0d/%0d, N/A %0d",
               cdfg_cfg_pkg::NbCdfg, n_kill[KS_QUEUED] - kq, n_kill[KS_RUNNING] - kr,
               n_kill[KS_DONE] - kd, n_kill[KS_BUFFERED] - kb, mx_na);
    end

    // ===== Phase-2 step 11d: mixed back-to-back CDFGs =====
    // =================== 19. every ordered pair of CDFGs ===================
    for (int unsigned ia = 0; ia < cdfg_cfg_pkg::NbCdfg; ia++)
      for (int unsigned ib = 0; ib < cdfg_cfg_pkg::NbCdfg; ib++) mx_pair(ia, ib);
    $display("[cdfg_tb] pairs: %0d ordered pairs of %0d CDFGs, back to back",
             cdfg_cfg_pkg::NbCdfg * cdfg_cfg_pkg::NbCdfg, cdfg_cfg_pkg::NbCdfg);

    // =================== 20. randomized mixed stream ===================
    // 300 jobs of random CDFGs, each offered at a negedge when the queue has
    // room, then 0-3 idle cycles (0: the next job in the very next cycle), and
    // one time in eight 32-95 (a full queue drains in about 45), after which the next two jobs come in consecutive
    // cycles: the queue drains, and the second job arrives in the cycle the first
    // leaves it. result_ready is low about a quarter of the cycles. Every result, latency and the transfer order are checked
    // at the end from the monitors.
    begin
      localparam int unsigned NS = 300;
      id_t         sj_id  [NS];
      int unsigned sj_ix  [NS];
      mjob_t       sj_job [NS];
      int unsigned ns, gap, pp0, st0, tc0, cyc, r;
      logic        burst;
      int unsigned per_ix [cdfg_cfg_pkg::NbCdfg];
      string       mix;
      cur_test = "mixed_stream";
      tick(5); set_rdy(1);
      foreach (per_ix[k]) per_ix[k] = 0;
      pp0 = n_push_pop; st0 = n_stall; tc0 = transfer_count;
      rdy_rand_en = 1'b1;
      ns = 0; gap = 0; burst = 1'b0; cyc = 0;
      // Bounded, like the drain below: a queue that stops taking jobs fails the
      // checks instead of hanging.
      while (ns < NS && cyc < 100000) begin
        @(negedge clk);
        cyc++;
        issue_valid = 1'b0; commit_valid = 1'b0; by_idx = 1'b0;
        if (gap > 0) begin
          gap--;
        end else if (queue_free) begin
          sj_ix[ns]  = (mx_rand() >> 9) % cdfg_cfg_pkg::NbCdfg;
          sj_job[ns] = mx_rand_job(sj_ix[ns]);
          sj_id[ns]  = take_id();
          per_ix[sj_ix[ns]]++;
          issue_valid = 1'b1; by_idx = 1'b1;
          idx_ov = cdfg_cfg_pkg::cdfg_idx_t'(sj_ix[ns]); param_ov = sj_job[ns].prm;
          hartid = '0; id = sj_id[ns]; rd = 5'(10 + sj_ix[ns]);
          registers[0] = sj_job[ns].a; registers[1] = sj_job[ns].b; registers[2] = sj_job[ns].c;
          commit_valid = 1'b1; commit.hartid = '0; commit.id = sj_id[ns]; commit.commit_kill = 1'b0;
          ns++;
          r   = mx_rand() >> 13;
          if (burst)           begin gap = 0;                 burst = 1'b0; end
          else if (r % 8 == 0) begin gap = 32 + (r >> 3) % 64; burst = 1'b1; end
          else                       gap = (r >> 3) % 4;
        end
      end
      @(negedge clk);
      issue_valid = 1'b0; commit_valid = 1'b0; by_idx = 1'b0;
      check(ns == NS, $sformatf("only %0d of %0d jobs taken in 100000 cycles", ns, NS));
      // Drain, with a bound so that a lost job fails the checks instead of hanging.
      cyc = 0;
      while (transfer_count < tc0 + ns && cyc < 100000) begin @(posedge clk); cyc++; end
      tick(5);
      rdy_rand_en = 1'b0; set_rdy(1);
      check(transfer_count == tc0 + ns,
            $sformatf("%0d of %0d results transferred", transfer_count - tc0, ns));
      for (int unsigned k = 0; k < ns; k++) begin
        check(seen[sj_id[k]] && seen_data[sj_id[k]] == mx_ref(sj_ix[k], sj_job[k]),
              $sformatf("job %0d (jid=%0d, idx %0d): result 0x%0h seen=%0d, expected 0x%0h", k,
                        sj_id[k], sj_ix[k], seen_data[sj_id[k]], seen[sj_id[k]],
                        mx_ref(sj_ix[k], sj_job[k])));
        check(meas_lat[sj_id[k]] == mx_lat(sj_ix[k], sj_job[k]),
              $sformatf("job %0d (jid=%0d, idx %0d): engine_lat %0d, expected %0d", k, sj_id[k],
                        sj_ix[k], meas_lat[sj_id[k]], mx_lat(sj_ix[k], sj_job[k])));
        if (k > 0)
          check(xfer_seq[sj_id[k - 1]] < xfer_seq[sj_id[k]],
                $sformatf("job %0d transferred before job %0d", k, k - 1));
      end
      mix = "";
      foreach (per_ix[k])
        mix = {mix, k == 0 ? "" : ", ", cdfg_cfg_pkg::cdfg_name(cdfg_cfg_pkg::CdfgCfg[k].id),
               $sformatf(" %0d", per_ix[k])};
      $display("[cdfg_tb] mixed stream: %0d jobs (%s); a job taken in the cycle the head left %0d times (sections 1-19: %0d); a result held by result_ready low in %0d cycles",
               ns, mix, n_push_pop - pp0, pp0, n_stall - st0);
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
