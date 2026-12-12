// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// CV-X-IF issue checker for the example coprocessor (AutoISA Direct-CI Phase 2,
// step 12b, decision 21). Simulation only: the whole file, module and bind, is
// inside `ifdef CVXIF_ISSUE_CHECK, so every build without that define (the
// core's synthesis, the timing flow, other simulations) sees an empty file.
// The AutoISA Direct-CI scripts define it (autoisa_direct_ci.sh and the
// Phase-1 differential).
//
// Rule: in a cycle where the coprocessor accepts an offloaded instruction
// (issue_valid && issue_ready && issue_resp.accept), every register it
// declares in issue_resp.register_read must be valid (register.rs_valid).
// Accepting earlier means computing with a register the core has not yet
// supplied. Step R found this on cv32a65x (NrRgprPorts = 6): guards written
// as NrRgprPorts == 3 accepted rs3-reading instructions before rs3 was valid.
// Without this checker, the instr_decoder.sv guard set back to == 3 still
// passed every test, because the core keeps only the last of the repeated
// accepts.
//
// The checker is bound to cvxif_example_coprocessor, so the coprocessor file
// does not change. Its width is taken with $bits from the bound port: the
// simulator in use (Verilator 5.008) does not resolve the coprocessor's type
// parameter readregflags_t inside a bind.
`ifdef CVXIF_ISSUE_CHECK
module cvxif_issue_checker #(
  parameter int unsigned NR = 3     // width of register_read / rs_valid
) (
  input logic          clk_i,
  input logic          rst_ni,
  input logic          issue_valid_i,
  input logic          issue_ready_i,
  input logic          accept_i,
  input logic [NR-1:0] register_read_i,
  input logic [NR-1:0] rs_valid_i,
  input logic [31:0]   instr_i
);
  // if/$fatal: the core is built without assertions.
  always_ff @(posedge clk_i) begin
    if (rst_ni && issue_valid_i && issue_ready_i && accept_i &&
        ((register_read_i & ~rs_valid_i) != '0))
      $fatal(1, "CVXIF ISSUE VIOLATION: instr 0x%08h accepted with register_read=%b, rs_valid=%b",
             instr_i, register_read_i, rs_valid_i);
  end
endmodule

bind cvxif_example_coprocessor cvxif_issue_checker #(
  .NR($bits(cvxif_resp_o.issue_resp.register_read))
) i_cvxif_issue_checker (
  .clk_i          (clk_i),
  .rst_ni         (rst_ni),
  .issue_valid_i  (cvxif_req_i.issue_valid),
  .issue_ready_i  (cvxif_resp_o.issue_ready),
  .accept_i       (cvxif_resp_o.issue_resp.accept),
  .register_read_i(cvxif_resp_o.issue_resp.register_read),
  .rs_valid_i     (cvxif_req_i.register.rs_valid),
  .instr_i        (cvxif_req_i.issue_req.instr)
);
`endif
