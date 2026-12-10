// Copyright 2024 Thales DIS France SAS
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/
//
// Original Author: Guillaume Chauvon

module cvxif_example_coprocessor
  import cvxif_instr_pkg::*;
#(
    // CVXIF Types
    parameter  int unsigned NrRgprPorts         = 2,
    parameter  int unsigned XLEN                = 32,
    parameter  type         readregflags_t      = logic,
    parameter  type         writeregflags_t     = logic,
    parameter  type         id_t                = logic,
    parameter  type         hartid_t            = logic,
    parameter  type         x_compressed_req_t  = logic,
    parameter  type         x_compressed_resp_t = logic,
    parameter  type         x_issue_req_t       = logic,
    parameter  type         x_issue_resp_t      = logic,
    parameter  type         x_register_t        = logic,
    parameter  type         x_commit_t          = logic,
    parameter  type         x_result_t          = logic,
    parameter  type         cvxif_req_t         = logic,
    parameter  type         cvxif_resp_t        = logic,
    localparam type         registers_t         = logic [NrRgprPorts-1:0][XLEN-1:0]
) (
    input  logic        clk_i,        // Clock
    input  logic        rst_ni,       // Asynchronous reset active low
    input  cvxif_req_t  cvxif_req_i,
    output cvxif_resp_t cvxif_resp_o
);

  // Compressed interface signals
  x_compressed_req_t  compressed_req;
  x_compressed_resp_t compressed_resp;
  logic compressed_valid, compressed_ready;
  // Issue interface signals
  x_issue_req_t  issue_req;
  x_issue_resp_t issue_resp;
  logic issue_valid, issue_ready;

  // Register interface signals
  x_register_t register;
  logic register_valid;

  // Decoder and alu signals
  registers_t registers;
  opcode_t opcode;
  hartid_t issue_hartid, hartid;
  id_t issue_id, id;
  logic [4:0] issue_rd, rd;
  logic [XLEN-1:0] result;
  logic            we;
  // Raised by copro_alu while a MAC is in its second (accumulate) stage.
  // Holds the host off issuing a new instruction so the pending MAC result is
  // not overwritten at the single result register.
  logic            alu_busy;

  // CDFG engine signals (decoupled Direct-CI substrate for cus_delay /
  // cus_cdfg_demo; see cdfg_engine.sv). cdfg_id is the result's CV-X-IF
  // transaction id; the CDFG's own id is cdfg_dec.id.
  logic [2:0]      latency_sel;
  logic            is_cdfg_op;
  logic            cdfg_queue_free;
  logic            cdfg_push;
  logic            cdfg_result_valid;
  logic            cdfg_grant;
  hartid_t         cdfg_hartid;
  id_t             cdfg_id;
  logic [XLEN-1:0] cdfg_result;
  logic [4:0]      cdfg_rd;
  logic            cdfg_we;

  // The offloaded instruction decoded against the CDFG table
  // (config/cdfg/cdfg_table.yaml -> cdfg_cfg_pkg). A hit is a CDFG instruction:
  // the coprocessor answers it from the table entry, not from instr_decoder
  // (Phase-2 plan, decision 7), and the engine takes the job's provider (idx),
  // name (id) and parameter field (param) from here (decision 6). Until step 7c
  // instr_decoder still decodes the Phase-1 aliases as well; the simulation
  // check further down compares the two answers on every alias issue cycle.
  cdfg_cfg_pkg::cdfg_dec_t cdfg_dec;
  assign cdfg_dec = cdfg_cfg_pkg::cdfg_decode(issue_req.instr);

  // CDFG issue path: the same rules instr_decoder applies to its own entries,
  // with accept / writeback / register_read taken from the table. The job's
  // identity comes straight from the request (hartid, transaction id,
  // rd = instr[11:7]); the operands are the registers it reads, others zero.
  x_issue_resp_t cdfg_issue_resp;
  logic          cdfg_rs_ready;   // every register the CDFG reads is valid
  registers_t    cdfg_registers;
  always_comb begin
    cdfg_issue_resp = '0;
    cdfg_rs_ready   = 1'b0;
    cdfg_registers  = '0;
    if (issue_valid && cdfg_dec.hit) begin
      cdfg_issue_resp.accept        = 1'b1;
      cdfg_issue_resp.writeback     = cdfg_cfg_pkg::CdfgCfg[cdfg_dec.idx].writeback;
      cdfg_issue_resp.register_read = cdfg_cfg_pkg::CdfgCfg[cdfg_dec.idx].register_read;
      cdfg_rs_ready =
          (~cdfg_issue_resp.register_read[0] || register.rs_valid[0]) &&
          (~cdfg_issue_resp.register_read[1] || register.rs_valid[1]) &&
          (NrRgprPorts == 3 ? (~cdfg_issue_resp.register_read[2] || register.rs_valid[2]) : 1'b1);
      for (int unsigned j = 0; j < NrRgprPorts; j++) begin
        cdfg_registers[j] = cdfg_issue_resp.register_read[j] ? register.rs[j] : '0;
      end
    end
  end

  // Issue and Register interface
  // Mandatory when X_ISSUE_REGISTER_SPLIT = 0
  assign cvxif_resp_o.compressed_ready = compressed_ready;
  assign cvxif_resp_o.compressed_resp  = compressed_resp;
  // Issue acceptance is decoupled by instruction kind:
  //  - CDFG instructions (cdfg_decode() hit) are accepted only when their
  //    registers are valid and the request queue has a free entry
  //    (queue_has_free, NOT !engine_busy).
  //  - the 1-cycle combinational ops keep the existing path, gated by the ALU
  //    busy flag (MAC accumulate stage).
  assign is_cdfg_op                    = issue_valid && cdfg_dec.hit;
  assign cvxif_resp_o.issue_ready      = is_cdfg_op ? (cdfg_rs_ready && cdfg_queue_free)
                                                    : (issue_ready && ~alu_busy);
  assign cvxif_resp_o.issue_resp       = is_cdfg_op ? cdfg_issue_resp : issue_resp;
  assign cvxif_resp_o.register_ready   = cvxif_resp_o.issue_ready;

  assign compressed_req                = cvxif_req_i.compressed_req;
  assign compressed_valid              = cvxif_req_i.compressed_valid;
  assign issue_req                     = cvxif_req_i.issue_req;
  assign issue_valid                   = cvxif_req_i.issue_valid;
  assign register                      = cvxif_req_i.register;
  assign register_valid                = cvxif_req_i.register_valid;

  compressed_instr_decoder #(
      .copro_compressed_resp_t(cvxif_instr_pkg::copro_compressed_resp_t),
      .NbInstr(cvxif_instr_pkg::NbCompInstr),
      .CoproInstr(cvxif_instr_pkg::CoproCompInstr),
      .x_compressed_req_t(x_compressed_req_t),
      .x_compressed_resp_t(x_compressed_resp_t)
  ) compressed_instr_decoder_i (
      .clk_i             (clk_i),
      .rst_ni            (rst_ni),
      .compressed_valid_i(compressed_valid),
      .compressed_req_i  (compressed_req),
      .compressed_ready_o(compressed_ready),
      .compressed_resp_o (compressed_resp)
  );

  instr_decoder #(
      .copro_issue_resp_t (cvxif_instr_pkg::copro_issue_resp_t),
      .opcode_t (cvxif_instr_pkg::opcode_t),
      .NbInstr   (cvxif_instr_pkg::NbInstr),
      .CoproInstr(cvxif_instr_pkg::CoproInstr),
      .NrRgprPorts(NrRgprPorts),
      .hartid_t (hartid_t),
      .id_t (id_t),
      .x_issue_req_t (x_issue_req_t),
      .x_issue_resp_t (x_issue_resp_t),
      .x_register_t (x_register_t),
      .registers_t (registers_t)
  ) instr_decoder_i (
      .clk_i           (clk_i),
      .rst_ni          (rst_ni),
      .issue_valid_i   (issue_valid),
      .issue_req_i     (issue_req),
      .issue_ready_o   (issue_ready),
      .issue_resp_o    (issue_resp),
      .register_valid_i(register_valid),
      .register_i      (register),
      .registers_o     (registers),
      .opcode_o        (opcode),
      .latency_sel_o   (latency_sel),
      .hartid_o        (issue_hartid),
      .id_o            (issue_id),
      .rd_o            (issue_rd)
  );

  logic alu_valid;
  // Result interface
  copro_alu #(
      .NrRgprPorts(NrRgprPorts),
      .XLEN(XLEN),
      .hartid_t(hartid_t),
      .id_t(id_t),
      .registers_t(registers_t)
  ) i_copro_alu (
      .clk_i      (clk_i),
      .rst_ni     (rst_ni),
      .registers_i(registers),
      .opcode_i   (opcode),
      .hartid_i   (issue_hartid),
      .id_i       (issue_id),
      .rd_i       (issue_rd),
      .hartid_o   (hartid),
      .id_o       (id),
      .result_o   (result),
      .valid_o    (alu_valid),
      .rd_o       (rd),
      .we_o       (we),
      .busy_o     (alu_busy)
  );

  // A CDFG job is captured into the request queue on the cycle the host's
  // issue/register handshake succeeds for a CDFG instruction.
  assign cdfg_push = is_cdfg_op && cdfg_rs_ready && cdfg_queue_free;

`ifndef SYNTHESIS
  // Simulation-only cross-check of the two decoders, until step 7c leaves
  // cdfg_decode() as the only one. On every issue cycle, instr_decoder selects
  // DELAY / CDFG_DEMO exactly when cdfg_decode() hits through a Phase-1 alias,
  // and then both give the same answer: issue response, register-valid gating
  // (cdfg_rs_ready, before the queue-free term that instr_decoder never sees),
  // operands, job identity, operation name and latency field. Checked every
  // issue cycle, not only on push, because the answer matters while the
  // registers are not yet valid. Written as if/$fatal, not as an assertion: the
  // core is built without assertions enabled (no --assert on the Verilator
  // command).
  logic phase1_cdfg;
  assign phase1_cdfg = (opcode == cvxif_instr_pkg::DELAY) ||
                       (opcode == cvxif_instr_pkg::CDFG_DEMO);
  always_ff @(posedge clk_i) begin
    if (rst_ni && issue_valid &&
        ((phase1_cdfg != (cdfg_dec.hit && cdfg_dec.is_alias)) ||
         (phase1_cdfg &&
          ((issue_resp != cdfg_issue_resp) || (issue_ready != cdfg_rs_ready) ||
           (registers != cdfg_registers) || (issue_hartid != issue_req.hartid) ||
           (issue_id != issue_req.id) || (issue_rd != issue_req.instr[11:7]) ||
           (cdfg_cfg_pkg::CdfgCfg[cdfg_dec.idx].id != cdfg_dec.id) ||
           (opcode.name() != cdfg_cfg_pkg::cdfg_name(cdfg_dec.id)) ||
           (cdfg_dec.param != cdfg_cfg_pkg::cdfg_param_t'(latency_sel))))))
      $fatal(1, "CDFG DECODE MISMATCH instr=%08h opcode=%s lat_sel=%0d resp=%0h ready=%0b | cdfg_decode hit=%0b alias=%0b idx=%0d id=%0d param=%0d resp=%0h ready=%0b | regs_equal=%0b",
             issue_req.instr, opcode.name(), latency_sel, issue_resp, issue_ready,
             cdfg_dec.hit, cdfg_dec.is_alias, cdfg_dec.idx, cdfg_dec.id, cdfg_dec.param,
             cdfg_issue_resp, cdfg_rs_ready, registers == cdfg_registers);
  end
`endif

  cdfg_engine #(
      .NrRgprPorts(NrRgprPorts),
      .XLEN(XLEN),
      .hartid_t(hartid_t),
      .id_t(id_t),
      .registers_t(registers_t),
      .x_commit_t(x_commit_t)
  ) i_cdfg_engine (
      .clk_i          (clk_i),
      .rst_ni         (rst_ni),
      .issue_valid_i  (cdfg_push),
      .cdfg_idx_i     (cdfg_dec.idx),
      .cdfg_id_i      (cdfg_dec.id),
      .cdfg_param_i   (cdfg_dec.param),
      .hartid_i       (issue_req.hartid),
      .id_i           (issue_req.id),
      .rd_i           (issue_req.instr[11:7]),
      .registers_i    (cdfg_registers),
      .commit_valid_i (cvxif_req_i.commit_valid),
      .commit_i       (cvxif_req_i.commit),
      // The CDFG result is consumed only when it is granted the (shared) result
      // interface AND the host is ready. The ALU result is a single-cycle pulse
      // with no buffer, so it takes priority; the CDFG result waits in its
      // buffer on any cycle the ALU is emitting.
      .result_ready_i (cvxif_req_i.result_ready && cdfg_grant),
      .queue_free_o   (cdfg_queue_free),
      .result_valid_o (cdfg_result_valid),
      .result_hartid_o(cdfg_hartid),
      .result_id_o    (cdfg_id),
      .result_data_o  (cdfg_result),
      .result_rd_o    (cdfg_rd),
      .result_we_o    (cdfg_we)
  );

  // Result arbitration: ALU has priority (no buffer, must emit immediately);
  // the CDFG engine's buffered result is granted on any ALU-idle cycle.
  assign cdfg_grant = cdfg_result_valid && !alu_valid;

  always_comb begin
    if (alu_valid) begin
      cvxif_resp_o.result_valid  = 1'b1;
      cvxif_resp_o.result.hartid = hartid;
      cvxif_resp_o.result.id     = id;
      cvxif_resp_o.result.data   = result;
      cvxif_resp_o.result.rd     = rd;
      cvxif_resp_o.result.we     = we;
    end else if (cdfg_result_valid) begin
      cvxif_resp_o.result_valid  = 1'b1;
      cvxif_resp_o.result.hartid = cdfg_hartid;
      cvxif_resp_o.result.id     = cdfg_id;
      cvxif_resp_o.result.data   = cdfg_result;
      cvxif_resp_o.result.rd     = cdfg_rd;
      cvxif_resp_o.result.we     = cdfg_we;
    end else begin
      cvxif_resp_o.result_valid  = 1'b0;
      cvxif_resp_o.result.hartid = hartid;
      cvxif_resp_o.result.id     = id;
      cvxif_resp_o.result.data   = result;
      cvxif_resp_o.result.rd     = rd;
      cvxif_resp_o.result.we     = 1'b0;
    end
  end



endmodule
