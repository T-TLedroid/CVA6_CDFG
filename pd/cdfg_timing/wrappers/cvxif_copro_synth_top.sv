// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Report-only design for pd/cdfg_timing: the CV-X-IF issue path of the real
// coprocessor (core/cvxif_example/cvxif_example_coprocessor.sv), as the
// cv32a65x core instantiates it (corev_apu/src/ariane.sv, gen_COPRO_EXAMPLE).
//
// The core presents an offloaded instruction (issue_req.instr) and its register
// state (register.rs_valid) and needs issue_ready and the issue response
// (accept, writeback, register_read) back in the same cycle. In the coprocessor
// that answer comes from cdfg_cfg_pkg::cdfg_decode() for CDFG instructions
// (Phase-2 step 7) and from instr_decoder for the ALU ones. Only those outputs
// leave this wrapper, so synthesis removes the result datapaths and keeps the
// decode, the register-valid gating and the queue state behind issue_ready.
// A path from an input to an output here is only the coprocessor's share of a
// path that starts and ends in core registers; the core's share is not
// measured. Hence report only: no budget is agreed for it.
//
// Type parameters are built exactly as core/cva6.sv builds them, from the
// cv32a65x configuration (NrRgprPorts = 6 there).
// Synthesis only; not part of any simulation build.

`include "cvxif_types.svh"

module cvxif_copro_synth_top #(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = build_config_pkg::build_config(
        cva6_config_pkg::cva6_cfg
    ),
    parameter type readregflags_t = `READREGFLAGS_T(CVA6Cfg),
    parameter type writeregflags_t = `WRITEREGFLAGS_T(CVA6Cfg),
    parameter type id_t = `ID_T(CVA6Cfg),
    parameter type hartid_t = `HARTID_T(CVA6Cfg),
    parameter type x_compressed_req_t = `X_COMPRESSED_REQ_T(CVA6Cfg, hartid_t),
    parameter type x_compressed_resp_t = `X_COMPRESSED_RESP_T(CVA6Cfg),
    parameter type x_issue_req_t = `X_ISSUE_REQ_T(CVA6Cfg, hartid_t, id_t),
    parameter type x_issue_resp_t = `X_ISSUE_RESP_T(CVA6Cfg, writeregflags_t, readregflags_t),
    parameter type x_register_t = `X_REGISTER_T(CVA6Cfg, hartid_t, id_t, readregflags_t),
    parameter type x_commit_t = `X_COMMIT_T(CVA6Cfg, hartid_t, id_t),
    parameter type x_result_t = `X_RESULT_T(CVA6Cfg, hartid_t, id_t, writeregflags_t),
    parameter type cvxif_req_t =
    `CVXIF_REQ_T(CVA6Cfg, x_compressed_req_t, x_issue_req_t, x_register_t, x_commit_t),
    parameter type cvxif_resp_t =
    `CVXIF_RESP_T(CVA6Cfg, x_compressed_resp_t, x_issue_resp_t, x_result_t)
) (
    input  logic          clk_i,
    input  logic          rst_ni,
    input  cvxif_req_t    cvxif_req_i,
    output logic          issue_ready_o,
    output x_issue_resp_t issue_resp_o
);

  cvxif_resp_t cvxif_resp;

  cvxif_example_coprocessor #(
      .NrRgprPorts        (CVA6Cfg.NrRgprPorts),
      .XLEN               (CVA6Cfg.XLEN),
      .readregflags_t     (readregflags_t),
      .writeregflags_t    (writeregflags_t),
      .id_t               (id_t),
      .hartid_t           (hartid_t),
      .x_compressed_req_t (x_compressed_req_t),
      .x_compressed_resp_t(x_compressed_resp_t),
      .x_issue_req_t      (x_issue_req_t),
      .x_issue_resp_t     (x_issue_resp_t),
      .x_register_t       (x_register_t),
      .x_commit_t         (x_commit_t),
      .x_result_t         (x_result_t),
      .cvxif_req_t        (cvxif_req_t),
      .cvxif_resp_t       (cvxif_resp_t)
  ) i_cvxif_coprocessor (
      .clk_i       (clk_i),
      .rst_ni      (rst_ni),
      .cvxif_req_i (cvxif_req_i),
      .cvxif_resp_o(cvxif_resp)
  );

  // register_ready is issue_ready in this coprocessor, so these are all the
  // signals the core waits for in the issue cycle.
  assign issue_ready_o = cvxif_resp.issue_ready;
  assign issue_resp_o  = cvxif_resp.issue_resp;

endmodule
