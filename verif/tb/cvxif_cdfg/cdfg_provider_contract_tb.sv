// AutoISA Direct-CI Phase 2 -- provider contract self-test.
//
// Drives cdfg_prov_ref with a randomized, protocol-legal engine model
// (late acks, abort while running / while done is held / while idle) and:
//   * a scoreboard checks result, status and exact latency of every job that
//     completes, and that aborted jobs leave nothing behind;
//   * cdfg_provider_checker watches the same ports.
//
// Mutation mode (+VIOL=n, n=1..8) corrupts only the signals the *checker* sees,
// to prove each rule is actually enforced. In that mode the run must die with
// "CONTRACT VIOLATION <rule>"; reaching the end is reported as
// "MUTATION NOT DETECTED". +VIOL=0 (default) is the legal run and must pass.
//
//   n  mutation applied to the checker's view            expected rule
//   1  done_o dropped after 2 held cycles                 C6
//   2  result_o flipped after 2 held cycles               C6
//   3  idle_o high while done_o is high                   C4
//   4  idle_o stays low one cycle after an abort          C4
//   5  done_o high in the start cycle                     C5
//   6  start_i while the provider is busy                 C1
//   7  ack_i while done_o is low                          C3
//   8  abort_i together with start_i                      C2

module cdfg_provider_contract_tb;

  localparam int unsigned XLEN   = 32;
  localparam int unsigned NCYC   = 20000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  int unsigned VIOL = 0;
  initial void'($value$plusargs("VIOL=%d", VIOL));

  // ---- engine-side drive (changes on negedge, sampled on posedge) ----------
  logic                 start, abort, ack;
  logic [2:0][XLEN-1:0] operands;
  logic [2:0]           params;
  // ---- provider outputs ----------------------------------------------------
  logic                 idle, done, status;
  logic [XLEN-1:0]      result;

  cdfg_prov_ref #(.XLEN(XLEN)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(start), .abort_i(abort), .ack_i(ack),
    .operands_i(operands), .params_i(params),
    .idle_o(idle), .done_o(done), .result_o(result), .status_o(status)
  );

  // ---- mutation layer: what the checker is shown --------------------------
  int unsigned     cyc_q;
  logic [4:0]      held_q;      // consecutive cycles done was held un-acked
  logic            abort_q;

  logic            chk_start, chk_ack, chk_abort, chk_idle, chk_done;
  logic [XLEN-1:0] chk_result;

  // Mutation state: nonblocking so the checker never sees next-cycle values.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cyc_q   <= 0;
      held_q  <= '0;
      abort_q <= 1'b0;
    end else begin
      cyc_q   <= cyc_q + 1;
      held_q  <= (done && !ack && !abort) ? ((held_q == 5'd31) ? held_q : held_q + 5'd1) : 5'd0;
      abort_q <= abort;
    end
  end

  always_comb begin
    chk_start  = start;
    chk_ack    = ack;
    chk_abort  = abort;
    chk_idle   = idle;
    chk_done   = done;
    chk_result = result;
    case (VIOL)
      1: if (held_q == 5'd2)                chk_done   = 1'b0;
      2: if (held_q == 5'd2)                chk_result = result ^ 32'h1;
      3:                                    chk_idle   = idle | done;
      4: if (abort_q && !start)             chk_idle   = 1'b0;
      5:                                    chk_done   = done | start;
      6: if (!idle && !ack && !abort && cyc_q[3:0] == 4'd0) chk_start = 1'b1;
      7: if (idle && !done && !start && !abort && cyc_q[3:0] == 4'd0) chk_ack = 1'b1;
      8: if (start)                         chk_abort  = 1'b1;
      default: ;
    endcase
  end

  cdfg_provider_checker #(.XLEN(XLEN), .STATUS_W(1), .NAME("cdfg_prov_ref")) chk (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(chk_start), .abort_i(chk_abort), .ack_i(chk_ack),
    .idle_i(chk_idle), .done_i(chk_done),
    .result_i(chk_result), .status_i(status)
  );

  // ---- randomized legal engine model --------------------------------------
  always @(negedge clk) begin
    start = 1'b0; ack = 1'b0; abort = 1'b0;
    if (rst_n) begin
      automatic int r = $urandom_range(0, 99);
      if (idle) begin
        if (r < 60)      start = 1'b1;
        else if (r < 65) abort = 1'b1;           // abort while idle: no-op
      end else if (done) begin
        if (r < 30)      ack   = 1'b1;           // r >= 30: keep holding (late ack)
        else if (r < 38) abort = 1'b1;           // abort while done is held
      end else begin
        if (r < 4)       abort = 1'b1;           // abort mid-compute
      end
    end
    // Operands/params are only meaningful in the start cycle; scramble them in
    // every other cycle so a provider that fails to latch them is caught.
    operands[0] = $urandom;
    operands[1] = $urandom;
    operands[2] = $urandom;
    params      = $urandom;
  end

  // ---- scoreboard -----------------------------------------------------------
  logic            job_act, seen_done;
  int unsigned     start_cyc, exp_lat;
  logic [XLEN-1:0] exp_res;
  logic            exp_st;

  int unsigned sb_cyc;
  int unsigned n_start, n_ack, n_abort_run, n_abort_held, n_abort_idle;
  int unsigned n_late_ack, n_lat1, n_lat16, n_hold_max;

  function automatic void sb_fail(input string msg);
    $fatal(1, "SCOREBOARD FAIL cyc=%0d: %s", sb_cyc, msg);
  endfunction

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sb_cyc = 0;
      job_act = 0; seen_done = 0;
      n_start = 0; n_ack = 0; n_abort_run = 0; n_abort_held = 0; n_abort_idle = 0;
      n_late_ack = 0; n_lat1 = 0; n_lat16 = 0; n_hold_max = 0;
    end else begin
      sb_cyc = sb_cyc + 1;

      if (start) begin
        job_act   = 1; seen_done = 0; start_cyc = sb_cyc;
        exp_lat   = int'(operands[0][3:0]) + 1;
        exp_res   = params[0] ? (operands[0] + operands[1]) : (operands[0] ^ operands[1]);
        exp_st    = ^exp_res;
        n_start++;
      end else if (job_act) begin
        if (done) begin
          if (!seen_done) begin
            seen_done = 1;
            if (sb_cyc - start_cyc != exp_lat)
              sb_fail($sformatf("latency %0d, expected %0d", sb_cyc - start_cyc, exp_lat));
            if (exp_lat == 1)  n_lat1++;
            if (exp_lat == 16) n_lat16++;
          end
          if (result !== exp_res || status !== exp_st)
            sb_fail($sformatf("result/status %h/%b, expected %h/%b",
                              result, status, exp_res, exp_st));
        end else if (seen_done) begin
          sb_fail("done dropped while job active");
        end else if (sb_cyc - start_cyc >= exp_lat) begin
          sb_fail("done not asserted at expected latency");
        end
      end

      if (ack) begin
        n_ack++;
        if (held_q != 0) n_late_ack++;
        if (!job_act || !seen_done) sb_fail("ack without a completed job");
        job_act = 0;
      end
      if (abort) begin
        if (!job_act)        n_abort_idle++;
        else if (done)       n_abort_held++;
        else                 n_abort_run++;
        job_act = 0;
      end

      if (held_q > n_hold_max) n_hold_max = held_q;
    end
  end

  // ---- run control ----------------------------------------------------------
  initial begin
    start = 0; abort = 0; ack = 0; operands = '0; params = '0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (NCYC) @(posedge clk);

    if (VIOL != 0)
      $fatal(1, "MUTATION NOT DETECTED (VIOL=%0d)", VIOL);

    // Coverage floor: the legal run must actually have exercised the corners.
    if (n_start < 500 || n_ack < 200 || n_abort_run < 10 || n_abort_held < 10 ||
        n_abort_idle < 10 || n_late_ack < 50 || n_lat1 < 5 || n_lat16 < 5 ||
        n_hold_max < 4)
      $fatal(1, "COVERAGE FAIL: start=%0d ack=%0d abort(run/held/idle)=%0d/%0d/%0d late_ack=%0d lat1=%0d lat16=%0d hold_max=%0d",
             n_start, n_ack, n_abort_run, n_abort_held, n_abort_idle,
             n_late_ack, n_lat1, n_lat16, n_hold_max);

    $display("[provider_contract] start=%0d ack=%0d abort(run/held/idle)=%0d/%0d/%0d late_ack=%0d lat1=%0d lat16=%0d hold_max=%0d",
             n_start, n_ack, n_abort_run, n_abort_held, n_abort_idle,
             n_late_ack, n_lat1, n_lat16, n_hold_max);
    $display("[provider_contract] PASS (%0d cycles, rules C1-C6 clean)", NCYC);
    $finish;
  end

endmodule
