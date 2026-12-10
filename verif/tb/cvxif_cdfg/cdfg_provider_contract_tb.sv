// AutoISA Direct-CI Phase 2 -- provider contract self-test.
//
// Drives one provider with a randomized, protocol-legal engine model (late
// acks, abort while running / while done is held / while idle) and:
//   * a scoreboard checks result, status and exact latency of every job that
//     completes, and that aborted jobs leave nothing behind;
//   * cdfg_provider_checker watches the same ports.
//
// +DUT selects the provider (one build serves all):
//   ref     verif/tb/cvxif_cdfg/cdfg_prov_ref.sv      (default; template provider)
//   dispatch core/cvxif_example/cdfg_dispatch.sv     (delay, demo and varmul
//                                                     behind the table-driven
//                                                     dispatcher)
//   delay   core/cvxif_example/cdfg_prov_delay.sv     (cus_delay)
//   demo    core/cvxif_example/cdfg_prov_demo.sv      (cus_cdfg_demo)
//   varmul  core/cvxif_example/cdfg_prov_varmul.sv    (cus_varmul; latency from b)
// The late-ack and abort-while-done cases matter for the real providers: the
// engine always acks in the first done cycle, so they are reachable only here.
// A new provider needs an instance, an entry in the output mux and its
// reference model in model_latency() / model_result() / model_status().
// Every provider module also gets a checker of its own by bind (below), wherever
// it is instantiated; inside cdfg_dispatch that is the only place where an ack
// or abort routed to the wrong provider is visible.
//
// +NCYC=<cycles> (default 20000).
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
  int unsigned NCYC = 20000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  int unsigned VIOL = 0;
  string       DUT  = "ref";      // +DUT=ref | dispatch | delay | demo | varmul : provider under test
  typedef enum int unsigned {D_REF, D_DISPATCH, D_DELAY, D_DEMO, D_VARMUL} dut_e;
  string       MOD;               // module name of the provider under test
  dut_e        sel = D_REF;
  initial begin
    void'($value$plusargs("VIOL=%d", VIOL));
    void'($value$plusargs("NCYC=%d", NCYC));
    void'($value$plusargs("DUT=%s", DUT));
    if      (DUT == "ref")      sel = D_REF;
    else if (DUT == "dispatch") sel = D_DISPATCH;
    else if (DUT == "delay")    sel = D_DELAY;
    else if (DUT == "demo")     sel = D_DEMO;
    else if (DUT == "varmul")   sel = D_VARMUL;
    else $fatal(1, "unknown +DUT=%s", DUT);
    MOD = (sel == D_DISPATCH) ? "cdfg_dispatch" : {"cdfg_prov_", DUT};
  end

  // ---- engine-side drive (changes on negedge, sampled on posedge) ----------
  logic                 start, abort, ack;
  logic [2:0][XLEN-1:0] operands;
  logic [2:0]           params;
  cvxif_instr_pkg::opcode_t opcode;   // cdfg_dispatch only, picks the job kind
  // varmul's latency is bitlen(rs2), and a uniform 32-bit rs2 almost always has
  // 31 or 32 bits. varmul is shown rs2 cut to a bit length uniform over 0..XLEN,
  // taken from rs3 (which varmul ignores), so its shortest (1) and long (>= 16)
  // latencies are both reached. This is combinational on purpose: an extra
  // $urandom in the negedge block below makes Verilator reorder that block's
  // draws, which changes the random stream of every other +DUT run.
  logic [2:0][XLEN-1:0] operands_vm;
  int unsigned          vm_bits;
  assign vm_bits = operands[2] % (XLEN + 1);
  always_comb begin
    operands_vm = operands;
    if (vm_bits == 0) operands_vm[1] = '0;
    else operands_vm[1] = (operands[1] & ({XLEN{1'b1}} >> (XLEN - vm_bits)))
                        | (XLEN'(1) << (vm_bits - 1));
  end
  // cdfg_dispatch only: the kind of job, and so the table index it starts.
  // opcode's draw splits delay from the rest; rs3's parity splits the rest
  // between demo and varmul (parity fixes no single bit of demo's rs3, and is
  // practically independent of vm_bits). Combinational, for the reason above.
  // A varmul job is shown operands_vm, as in the varmul run.
  typedef enum logic [1:0] {K_DELAY, K_DEMO, K_VARMUL} kind_e;
  kind_e                    kind;
  cdfg_cfg_pkg::cdfg_idx_t  idx;
  logic [2:0][XLEN-1:0]     operands_x;
  assign kind = (opcode == cvxif_instr_pkg::DELAY) ? K_DELAY
              : (^operands[2])                     ? K_VARMUL
              :                                      K_DEMO;
  assign idx  = (kind == K_DELAY) ? cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_DELAY)
              : (kind == K_DEMO)  ? cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_CDFG_DEMO)
              :                     cdfg_cfg_pkg::cdfg_idx_t'(cdfg_cfg_pkg::CDFG_IDX_VARMUL);
  assign operands_x = (kind == K_VARMUL) ? operands_vm : operands;
  // ---- provider outputs ----------------------------------------------------
  logic                 idle, done, status;
  logic [XLEN-1:0]      result;

  // All providers are built; +DUT selects which one is driven and observed.
  logic                 r_idle, r_done, r_status, x_idle, x_done, x_status;
  logic                 d_idle, d_done, d_status, m_idle, m_done, m_status;
  logic                 v_idle, v_done, v_status;
  logic [XLEN-1:0]      r_result, x_result, d_result, m_result, v_result;
  logic                 is_ref, is_dispatch, is_delay, is_demo, is_varmul;
  assign is_ref      = (sel == D_REF);
  assign is_dispatch = (sel == D_DISPATCH);
  assign is_delay    = (sel == D_DELAY);
  assign is_demo     = (sel == D_DEMO);
  assign is_varmul   = (sel == D_VARMUL);

  cdfg_prov_ref #(.XLEN(XLEN)) dut_ref (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(start && is_ref), .abort_i(abort && is_ref), .ack_i(ack && is_ref),
    .operands_i(operands), .params_i(params),
    .idle_o(r_idle), .done_o(r_done), .result_o(r_result), .status_o(r_status)
  );

  cdfg_dispatch #(.XLEN(XLEN), .PARAM_W(3), .STATUS_W(1)) dut_dispatch (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(start && is_dispatch), .abort_i(abort && is_dispatch), .ack_i(ack && is_dispatch),
    .idx_i(idx), .operands_i(operands_x), .params_i(params),
    .idle_o(x_idle), .done_o(x_done), .result_o(x_result), .status_o(x_status)
  );

  cdfg_prov_delay #(.XLEN(XLEN)) dut_delay (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(start && is_delay), .abort_i(abort && is_delay), .ack_i(ack && is_delay),
    .operands_i(operands), .params_i(params),
    .idle_o(d_idle), .done_o(d_done), .result_o(d_result), .status_o(d_status)
  );

  cdfg_prov_demo #(.XLEN(XLEN)) dut_demo (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(start && is_demo), .abort_i(abort && is_demo), .ack_i(ack && is_demo),
    .operands_i(operands), .params_i(params),
    .idle_o(m_idle), .done_o(m_done), .result_o(m_result), .status_o(m_status)
  );

  cdfg_prov_varmul #(.XLEN(XLEN)) dut_varmul (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(start && is_varmul), .abort_i(abort && is_varmul), .ack_i(ack && is_varmul),
    .operands_i(operands_vm), .params_i(params),
    .idle_o(v_idle), .done_o(v_done), .result_o(v_result), .status_o(v_status)
  );

  assign idle   = is_varmul ? v_idle   : is_demo ? m_idle   : is_delay ? d_idle   : is_dispatch ? x_idle   : r_idle;
  assign done   = is_varmul ? v_done   : is_demo ? m_done   : is_delay ? d_done   : is_dispatch ? x_done   : r_done;
  assign result = is_varmul ? v_result : is_demo ? m_result : is_delay ? d_result : is_dispatch ? x_result : r_result;
  assign status = is_varmul ? v_status : is_demo ? m_status : is_delay ? d_status : is_dispatch ? x_status : r_status;

  // ---- reference models: expected latency, result and status of a job ------
  // cdfg_prov_ref     : see the header of cdfg_prov_ref.sv.
  // The two Phase-1 operations (AUTOISA_DIRECT_CI_DESIGN.md): one stage lasts
  //   (1 << lat_sel) cycles, held in a 6-bit counter, so lat_sel 6 and 7 wrap to
  //   0 and take one cycle (decision 5). DELAY is one stage and returns rs1;
  //   CDFG_DEMO is three stages and returns ((rs1*rs2)+rs3) ^ (rs1+rs3).
  // cdfg_prov_delay   : DELAY.
  // cdfg_prov_demo    : CDFG_DEMO.
  // cdfg_prov_varmul  : VARMUL, rs1 * rs2 in max(1, bitlen(rs2)) cycles (the
  //                     table's "bitlen(b) if b != 0 else 1").
  // cdfg_dispatch     : DELAY, CDFG_DEMO or VARMUL, whichever the job kind of its
  //                     start cycle selects.
  // Number of significant bits of v (0 for v = 0), as bitlen() in the table.
  function automatic int unsigned bitlen(input logic [XLEN-1:0] v);
    for (int i = XLEN - 1; i >= 0; i--) if (v[i]) return i + 1;
    return 0;
  endfunction
  function automatic int unsigned model_latency();
    logic [5:0]  per;
    int unsigned stage;
    if (is_ref) return int'(operands[0][3:0]) + 1;
    if (is_varmul || (is_dispatch && kind == K_VARMUL))
      return (operands_vm[1] == '0) ? 1 : bitlen(operands_vm[1]);
    per   = 6'd1 << params[2:0];
    stage = (per == 6'd0) ? 1 : int'(per);
    if (is_delay || (is_dispatch && kind == K_DELAY)) return stage;
    return 3 * stage;
  endfunction
  // Shortest latency the provider can have: its coverage floor counts jobs there.
  function automatic int unsigned min_latency();
    return is_demo ? 3 : 1;
  endfunction
  function automatic logic [XLEN-1:0] model_result();
    if (is_ref) return params[0] ? (operands[0] + operands[1]) : (operands[0] ^ operands[1]);
    if (is_varmul || (is_dispatch && kind == K_VARMUL)) return operands_vm[0] * operands_vm[1];
    if (is_delay || (is_dispatch && kind == K_DELAY)) return operands[0];
    return ((operands[0] * operands[1]) + operands[2]) ^ (operands[0] + operands[2]);
  endfunction
  function automatic logic model_status();
    return is_ref ? ^model_result() : 1'b0;
  endfunction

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

  cdfg_provider_checker #(.XLEN(XLEN), .STATUS_W(1), .NAME("provider under test")) chk (
    .clk_i(clk), .rst_ni(rst_n),
    .start_i(chk_start), .abort_i(chk_abort), .ack_i(chk_ack),
    .idle_i(chk_idle), .done_i(chk_done),
    .result_i(chk_result), .status_i(status)
  );

  // A checker on every provider module as well, on its real (never mutated)
  // ports: this is what sees a dispatcher route ack/abort to the wrong provider.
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
    opcode      = $urandom_range(0, 1) ? cvxif_instr_pkg::DELAY : cvxif_instr_pkg::CDFG_DEMO;
  end

  // ---- scoreboard -----------------------------------------------------------
  logic            job_act, seen_done;
  int unsigned     start_cyc, exp_lat;
  logic [XLEN-1:0] exp_res;
  logic            exp_st;

  int unsigned sb_cyc;
  int unsigned n_start, n_ack, n_abort_run, n_abort_held, n_abort_idle;
  int unsigned n_late_ack, n_latmin, n_lat16, n_hold_max;

  function automatic void sb_fail(input string msg);
    $fatal(1, "SCOREBOARD FAIL cyc=%0d: %s", sb_cyc, msg);
  endfunction

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sb_cyc = 0;
      job_act = 0; seen_done = 0;
      n_start = 0; n_ack = 0; n_abort_run = 0; n_abort_held = 0; n_abort_idle = 0;
      n_late_ack = 0; n_latmin = 0; n_lat16 = 0; n_hold_max = 0;
    end else begin
      sb_cyc = sb_cyc + 1;

      if (start) begin
        job_act   = 1; seen_done = 0; start_cyc = sb_cyc;
        exp_lat   = model_latency();
        exp_res   = model_result();
        exp_st    = model_status();
        n_start++;
      end else if (job_act) begin
        if (done) begin
          if (!seen_done) begin
            seen_done = 1;
            if (sb_cyc - start_cyc != exp_lat)
              sb_fail($sformatf("latency %0d, expected %0d", sb_cyc - start_cyc, exp_lat));
            if (exp_lat == min_latency()) n_latmin++;
            if (exp_lat >= 16) n_lat16++;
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
    opcode = cvxif_instr_pkg::DELAY;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (NCYC) @(posedge clk);

    if (VIOL != 0)
      $fatal(1, "MUTATION NOT DETECTED (VIOL=%0d)", VIOL);

    // Coverage floor: the legal run must actually have exercised the corners.
    if (n_start < 500 || n_ack < 200 || n_abort_run < 10 || n_abort_held < 10 ||
        n_abort_idle < 10 || n_late_ack < 50 || n_latmin < 5 || n_lat16 < 5 ||
        n_hold_max < 4)
      $fatal(1, "COVERAGE FAIL: start=%0d ack=%0d abort(run/held/idle)=%0d/%0d/%0d late_ack=%0d latmin=%0d lat16=%0d hold_max=%0d",
             n_start, n_ack, n_abort_run, n_abort_held, n_abort_idle,
             n_late_ack, n_latmin, n_lat16, n_hold_max);

    $display("[provider_contract] %s: start=%0d ack=%0d abort(run/held/idle)=%0d/%0d/%0d late_ack=%0d latmin=%0d lat16+=%0d hold_max=%0d",
             MOD, n_start, n_ack, n_abort_run, n_abort_held, n_abort_idle,
             n_late_ack, n_latmin, n_lat16, n_hold_max);
    $display("[provider_contract] PASS (%s, %0d cycles, rules C1-C6 clean)", MOD, NCYC);
    $finish;
  end

endmodule
