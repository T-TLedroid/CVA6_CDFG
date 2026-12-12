// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// AutoISA Direct-CI Phase 2 -- CDFG provider contract checker.
//
// Passive, simulation-only monitor of one provider's port-level handshake. The
// rules are defined in AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md (section 4); each
// failure message carries the rule id (C1..C6).
//
// Written procedurally with $fatal instead of concurrent SVA on purpose:
// concurrent assertions are only evaluated by the Verilator tool when it is run
// with --assert, which neither the cdfg unit-test script nor the core Makefile
// passes, so an SVA checker would silently never run.
// Sampling is at posedge clk_i, i.e. the checker sees the values of the cycle
// that is ending.
//
// Do not add this module to any synthesis / core file list.

module cdfg_provider_checker #(
  parameter int unsigned XLEN     = 32,
  parameter int unsigned STATUS_W = 1,
  parameter string       NAME     = "provider"
) (
  input logic                clk_i,
  input logic                rst_ni,
  // engine -> provider
  input logic                start_i,
  input logic                abort_i,
  input logic                ack_i,
  // provider -> engine
  input logic                idle_i,
  input logic                done_i,
  input logic [XLEN-1:0]     result_i,
  input logic [STATUS_W-1:0] status_i
);

  // Reference model of "a job is inside the provider": set by start, cleared by
  // ack or abort, effective the following cycle.
  logic                active_q;
  logic                hold_q;     // previous cycle was done && !ack && !abort
  logic [XLEN-1:0]     result_q;
  logic [STATUS_W-1:0] status_q;
  int unsigned         cyc_q;

  function automatic void fail(input string rule, input string msg);
    $fatal(1, "CONTRACT VIOLATION %s [%s] cyc=%0d: %s", rule, NAME, cyc_q, msg);
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      active_q <= 1'b0;
      hold_q   <= 1'b0;
      result_q <= '0;
      status_q <= '0;
      cyc_q    <= 0;
    end else begin
      cyc_q <= cyc_q + 1;

      // C1: start only while the provider reports idle.
      if (start_i && !idle_i)
        fail("C1", "start_i asserted while idle_o is low");

      // C2: start, ack and abort are mutually exclusive.
      if ((int'(start_i) + int'(ack_i) + int'(abort_i)) > 1)
        fail("C2", "start_i / ack_i / abort_i asserted together");

      // C3: ack only while done is high.
      if (ack_i && !done_i)
        fail("C3", "ack_i asserted while done_o is low");

      // C4: idle_o is exactly "no job inside the provider". This covers: busy
      // the cycle after start, idle the cycle after ack, idle the cycle after
      // abort (in any state, including while done is held), abort-while-idle
      // being a no-op, and done never rising in the start cycle (see C5).
      if (idle_i !== !active_q)
        fail("C4", $sformatf("idle_o=%0b but a job is %s", idle_i,
                             active_q ? "active" : "not active"));

      // C5: done_o only while a job is active (a registered, not combinational,
      // function of start_i: done can never be high in the start cycle).
      if (done_i && !active_q)
        fail("C5", "done_o high with no active job (or in the start cycle)");

      // C6: once done_o is high it is held, with stable result/status, until
      // ack_i or abort_i.
      if (hold_q) begin
        if (!done_i)
          fail("C6", "done_o dropped without ack_i/abort_i");
        else if (result_i !== result_q || status_i !== status_q)
          fail("C6", "result_o/status_o changed while done_o was held");
      end

      hold_q   <= done_i && !ack_i && !abort_i;
      result_q <= result_i;
      status_q <= status_i;

      if (start_i)                   active_q <= 1'b1;
      else if (ack_i || abort_i)     active_q <= 1'b0;
    end
  end

endmodule
