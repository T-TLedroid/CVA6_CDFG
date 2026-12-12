// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// AutoISA Direct-CI Phase 2 -- consistency check of the generated CDFG
// configuration package (cdfg_cfg_pkg, from config/cdfg/cdfg_table.yaml).
//
// Since Phase-2 step 7c the coprocessor decodes CDFG instructions with
// cdfg_decode() alone, and instr_decoder decodes only the ALU instructions of
// cvxif_instr_pkg::CoproInstr. The table is checked against two decoders, both
// the real instr_decoder module:
//   live      bound to cvxif_instr_pkg::CoproInstr, as in cvxif_example_coprocessor;
//   Phase-1   bound to the frozen Phase-1 table of cdfg_phase1_decode_ref_pkg
//             (never edited), with its latency_sel rule. It keeps proving that
//             every legacy alias decodes exactly as in Phase 1, so the Phase-1
//             tests and their CSV reports stay a valid oracle.
//
// The check is generic: it iterates over CdfgCfg and never names a CDFG, so it
// needs no edit when a CDFG is added to the table.
//
//   K1  every legacy alias is a Phase-1 entry (same instr and mask)
//   K2  ... whose opcode name and accept / writeback / register_read agree with
//       the table
//   K3  no table encoding (class or alias) overlaps a live CoproInstr entry, and
//       no alias overlaps a Phase-1 entry other than its own
//   K4  the Phase-1 decoder selects a CDFG opcode  <=>  cdfg_decode() reports an
//       alias hit
//   K5  on an alias hit: Phase-1 opcode name == cdfg_name(id), Phase-1
//       latency_sel == param, register_read and writeback agree
//   K6  the live decoder accepts no instruction cdfg_decode() matches: the two
//       never both claim an instruction (the coprocessor re-checks this on every
//       issue cycle of the real core)
//   K7  cdfg_decode() is self-consistent: at most one entry matches, id and
//       param are the instruction's fields
//   K8  inside the class opcode, an instruction hits iff its id is configured
//       and every parameter bit the CDFG does not own is zero (re-derived here
//       from register_read / param_mask, independently of the generated masks)
//
// Ends with "[cdfg_cfg_check] PASS ..." or $fatal after printing
// "CFG CHECK FAIL <Kn> ..." lines.

module cdfg_cfg_check_tb;
  import cdfg_cfg_pkg::*;

  // Each decoder with its own table and types; referenced by package name only,
  // because both packages define the same opcode names.
  localparam int unsigned LiveNb = cvxif_instr_pkg::NbInstr;
  localparam int unsigned P1Nb   = cdfg_phase1_decode_ref_pkg::NbInstr;
  typedef cvxif_instr_pkg::opcode_t            live_opcode_t;
  typedef cdfg_phase1_decode_ref_pkg::opcode_t p1_opcode_t;

  localparam int unsigned NrRgprPorts = 3;

  typedef logic [0:0] hartid_t;
  typedef logic [3:0] id_t;
  typedef logic [NrRgprPorts-1:0][31:0] registers_t;
  typedef struct packed {
    logic [31:0] instr;
    hartid_t     hartid;
    id_t         id;
  } x_issue_req_t;
  typedef struct packed {
    logic       accept;
    logic       writeback;
    logic [2:0] register_read;
  } x_issue_resp_t;
  typedef struct packed {
    hartid_t                      hartid;
    id_t                          id;
    logic [NrRgprPorts-1:0][31:0] rs;
    logic [NrRgprPorts-1:0]       rs_valid;
  } x_register_t;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  x_issue_req_t  issue_req;
  x_register_t   register;

  // The live decoder, bound exactly as in cvxif_example_coprocessor.
  x_issue_resp_t live_resp;
  live_opcode_t  live_opcode;
  logic          live_ready;
  registers_t    live_regs;
  hartid_t       live_hartid;
  id_t           live_id;
  logic [4:0]    live_rd;
  instr_decoder #(
      .copro_issue_resp_t(cvxif_instr_pkg::copro_issue_resp_t),
      .opcode_t          (live_opcode_t),
      .NbInstr           (LiveNb),
      .CoproInstr        (cvxif_instr_pkg::CoproInstr),
      .NrRgprPorts       (NrRgprPorts),
      .hartid_t          (hartid_t),
      .id_t              (id_t),
      .x_issue_req_t     (x_issue_req_t),
      .x_issue_resp_t    (x_issue_resp_t),
      .x_register_t      (x_register_t),
      .registers_t       (registers_t)
  ) i_live (
      .clk_i           (clk),
      .rst_ni          (1'b1),
      .issue_valid_i   (1'b1),
      .issue_req_i     (issue_req),
      .issue_ready_o   (live_ready),
      .issue_resp_o    (live_resp),
      .register_valid_i(1'b1),
      .register_i      (register),
      .registers_o     (live_regs),
      .opcode_o        (live_opcode),
      .hartid_o        (live_hartid),
      .id_o            (live_id),
      .rd_o            (live_rd)
  );

  // The same module with the frozen Phase-1 table.
  x_issue_resp_t p1_resp;
  p1_opcode_t    p1_opcode;
  logic          p1_ready;
  registers_t    p1_regs;
  hartid_t       p1_hartid;
  id_t           p1_id;
  logic [4:0]    p1_rd;
  instr_decoder #(
      .copro_issue_resp_t(cdfg_phase1_decode_ref_pkg::copro_issue_resp_t),
      .opcode_t          (p1_opcode_t),
      .NbInstr           (P1Nb),
      .CoproInstr        (cdfg_phase1_decode_ref_pkg::CoproInstr),
      .NrRgprPorts       (NrRgprPorts),
      .hartid_t          (hartid_t),
      .id_t              (id_t),
      .x_issue_req_t     (x_issue_req_t),
      .x_issue_resp_t    (x_issue_resp_t),
      .x_register_t      (x_register_t),
      .registers_t       (registers_t)
  ) i_p1 (
      .clk_i           (clk),
      .rst_ni          (1'b1),
      .issue_valid_i   (1'b1),
      .issue_req_i     (issue_req),
      .issue_ready_o   (p1_ready),
      .issue_resp_o    (p1_resp),
      .register_valid_i(1'b1),
      .register_i      (register),
      .registers_o     (p1_regs),
      .opcode_o        (p1_opcode),
      .hartid_o        (p1_hartid),
      .id_o            (p1_id),
      .rd_o            (p1_rd)
  );

  int unsigned n_check, n_fail, n_instr;
  int unsigned n_alias_hit[NbCdfg];
  int unsigned n_class_hit[NbCdfg];

  task automatic check(input logic ok, input string rule, input string msg);
    n_check++;
    if (!ok) begin
      n_fail++;
      if (n_fail <= 20) $display("CFG CHECK FAIL %s %s", rule, msg);
    end
  endtask

  function automatic logic overlap(input logic [31:0] ia, input logic [31:0] ma,
                                   input logic [31:0] ib, input logic [31:0] mb);
    return ((ia ^ ib) & ma & mb) == 32'b0;
  endfunction

  // Is this Phase-1 opcode one of the configured CDFGs (by trace name)?
  function automatic logic legacy_is_cdfg(input p1_opcode_t op);
    for (int unsigned i = 0; i < NbCdfg; i++)
      if (op.name() == cdfg_name(CdfgCfg[i].id)) return 1'b1;
    return 1'b0;
  endfunction

  // ---- static checks on the tables (K1, K2, K3) ---------------------------
  task automatic check_tables();
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      int unsigned found;
      found = 0;
      // Against the frozen Phase-1 table: the alias is exactly one entry.
      for (int unsigned k = 0; k < P1Nb; k++) begin
        cdfg_phase1_decode_ref_pkg::copro_issue_resp_t e;
        e = cdfg_phase1_decode_ref_pkg::CoproInstr[k];
        if (CdfgCfg[i].has_alias && (e.instr == CdfgCfg[i].alias_instr) &&
            (e.mask == CdfgCfg[i].alias_mask)) begin
          found++;
          check(e.resp.accept && (e.resp.writeback == CdfgCfg[i].writeback)
                && (e.resp.register_read == CdfgCfg[i].register_read), "K2",
                $sformatf("%s: alias writeback/register_read %0b/%03b, Phase-1 entry %0d has %0b/%03b",
                          cdfg_name(CdfgCfg[i].id), CdfgCfg[i].writeback,
                          CdfgCfg[i].register_read, k, e.resp.writeback, e.resp.register_read));
          check(e.opcode.name() == cdfg_name(CdfgCfg[i].id), "K2",
                $sformatf("%s: alias is Phase-1 entry %0d, whose opcode is %s",
                          cdfg_name(CdfgCfg[i].id), k, e.opcode.name()));
        end else if (CdfgCfg[i].has_alias) begin
          check(!overlap(CdfgCfg[i].alias_instr, CdfgCfg[i].alias_mask, e.instr, e.mask), "K3",
                $sformatf("%s: legacy alias overlaps Phase-1 entry %0d (%s)",
                          cdfg_name(CdfgCfg[i].id), k, e.opcode.name()));
        end
      end
      if (CdfgCfg[i].has_alias)
        check(found == 1, "K1", $sformatf("%s: legacy alias matches %0d Phase-1 entries, expected 1",
                                          cdfg_name(CdfgCfg[i].id), found));
      // Against the live table: no encoding of the CDFG overlaps any entry.
      for (int unsigned k = 0; k < LiveNb; k++) begin
        cvxif_instr_pkg::copro_issue_resp_t e;
        e = cvxif_instr_pkg::CoproInstr[k];
        check(!overlap(CdfgCfg[i].instr, CdfgCfg[i].mask, e.instr, e.mask), "K3",
              $sformatf("%s: class encoding overlaps CoproInstr[%0d] (%s)",
                        cdfg_name(CdfgCfg[i].id), k, e.opcode.name()));
        if (CdfgCfg[i].has_alias)
          check(!overlap(CdfgCfg[i].alias_instr, CdfgCfg[i].alias_mask, e.instr, e.mask), "K3",
                $sformatf("%s: legacy alias overlaps CoproInstr[%0d] (%s)",
                          cdfg_name(CdfgCfg[i].id), k, e.opcode.name()));
      end
    end
  endtask

  // ---- per-instruction checks (K4..K7) ------------------------------------
  task automatic probe(input logic [31:0] instr);
    cdfg_dec_t   d;
    int unsigned n_match;
    logic        legacy;

    issue_req.instr = instr;
    #1;
    n_instr++;
    d       = cdfg_decode(instr);
    legacy  = legacy_is_cdfg(p1_opcode);

    n_match = 0;
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      if ((instr & CdfgCfg[i].mask) == CdfgCfg[i].instr) n_match++;
      if (CdfgCfg[i].has_alias && ((instr & CdfgCfg[i].alias_mask) == CdfgCfg[i].alias_instr))
        n_match++;
    end
    check(n_match <= 1, "K7", $sformatf("instr %h matches %0d table encodings", instr, n_match));
    check(d.hit == (n_match != 0), "K7", $sformatf("instr %h: hit=%0b, matches=%0d", instr, d.hit,
                                                   n_match));

    check(legacy == (d.hit && d.is_alias), "K4",
          $sformatf("instr %h: Phase-1 decoder opcode %s, cdfg_decode hit=%0b is_alias=%0b", instr,
                    p1_opcode.name(), d.hit, d.is_alias));
    check(!(d.hit && live_resp.accept), "K6",
          $sformatf("instr %h: cdfg_decode hit (id %0d) and the live decoder accepts it as %s",
                    instr, d.id, live_opcode.name()));

    if (d.hit) begin
      check(d.id == CdfgCfg[d.idx].id, "K7", $sformatf("instr %h: id %0d but idx %0d", instr, d.id,
                                                       d.idx));
      check(d.param == (instr[31:25] & CdfgCfg[d.idx].param_mask), "K7",
            $sformatf("instr %h: param %b", instr, d.param));
      if (d.is_alias) begin
        logic [2:0] p1_lat;
        n_alias_hit[d.idx]++;
        p1_lat = cdfg_phase1_decode_ref_pkg::latency_sel(p1_opcode, instr);
        check(p1_opcode.name() == cdfg_name(d.id), "K5",
              $sformatf("instr %h: Phase-1 opcode %s, table says %s", instr, p1_opcode.name(),
                        cdfg_name(d.id)));
        check((d.param[CdfgParamWidth-1:3] == '0) && (p1_lat == d.param[2:0]), "K5",
              $sformatf("instr %h (%s): Phase-1 latency_sel %0d, table param %0d", instr,
                        cdfg_name(d.id), p1_lat, d.param));
        check(p1_resp.accept && (p1_resp.register_read == CdfgCfg[d.idx].register_read) &&
              (p1_resp.writeback == CdfgCfg[d.idx].writeback), "K5",
              $sformatf("instr %h (%s): Phase-1 accept/writeback/register_read %0b/%0b/%03b",
                        instr, cdfg_name(d.id), p1_resp.accept, p1_resp.writeback,
                        p1_resp.register_read));
      end else begin
        n_class_hit[d.idx]++;
        check((instr[6:0] == CdfgClassOpcode) && (instr[14:12] == d.id), "K7",
              $sformatf("instr %h: class hit with id %0d", instr, d.id));
      end
    end
  endtask

  // Random instruction matching (base, mask): fixed bits from base, rest random.
  function automatic logic [31:0] fill(input logic [31:0] base, input logic [31:0] mask);
    return (base & mask) | ($urandom & ~mask);
  endfunction

  task automatic sweep_pattern(input logic [31:0] base, input logic [31:0] mask);
    repeat (2000) probe(fill(base, mask));
    // Near misses: flip each fixed bit in turn.
    for (int unsigned b = 0; b < 32; b++)
      if (mask[b]) repeat (20) probe(fill(base, mask) ^ (32'b1 << b));
  endtask

  // ---- K8: exhaustive id x parameter-field sweep of the class opcode -------
  task automatic sweep_class();
    for (int unsigned f3 = 0; f3 < 8; f3++) begin
      for (int unsigned f7 = 0; f7 < 128; f7++) begin
        repeat (4) begin
          logic [31:0] instr;
          logic        expect_hit;
          cdfg_dec_t   d;
          instr = {7'(f7), 5'($urandom), 5'($urandom), 3'(f3), 5'($urandom), CdfgClassOpcode};
          expect_hit = 1'b0;
          for (int unsigned i = 0; i < NbCdfg; i++) begin
            // rs3 operand: the CDFG owns instr[26:25] only; otherwise instr[31:25].
            logic [6:0] owned;
            owned = CdfgCfg[i].register_read[2] ? 7'b0000011 : 7'b1111111;
            if ((CdfgCfg[i].id == 3'(f3)) && ((7'(f7) & owned & ~CdfgCfg[i].param_mask) == '0))
              expect_hit = 1'b1;
          end
          probe(instr);
          d = cdfg_decode(instr);
          check((d.hit && !d.is_alias) == expect_hit, "K8",
                $sformatf("class instr %h (id %0d, param field %b): hit=%0b, expected %0b", instr,
                          f3, 7'(f7), d.hit && !d.is_alias, expect_hit));
        end
      end
    end
  endtask

  initial begin
    issue_req = '0;
    register  = '0;
    register.rs_valid = '1;
    n_check = 0; n_fail = 0; n_instr = 0;
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      n_alias_hit[i] = 0;
      n_class_hit[i] = 0;
    end
    #1;

    check_tables();
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      sweep_pattern(CdfgCfg[i].instr, CdfgCfg[i].mask);
      if (CdfgCfg[i].has_alias) sweep_pattern(CdfgCfg[i].alias_instr, CdfgCfg[i].alias_mask);
    end
    for (int unsigned k = 0; k < P1Nb; k++)
      repeat (500) probe(fill(cdfg_phase1_decode_ref_pkg::CoproInstr[k].instr,
                              cdfg_phase1_decode_ref_pkg::CoproInstr[k].mask));
    for (int unsigned k = 0; k < LiveNb; k++)
      repeat (500) probe(fill(cvxif_instr_pkg::CoproInstr[k].instr,
                              cvxif_instr_pkg::CoproInstr[k].mask));
    sweep_class();
    repeat (50000) probe($urandom);

    // Coverage floor: every encoding of every CDFG was actually exercised.
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      check(n_class_hit[i] >= 1000, "COV", $sformatf("%s: only %0d class-encoding hits",
                                                     cdfg_name(CdfgCfg[i].id), n_class_hit[i]));
      if (CdfgCfg[i].has_alias)
        check(n_alias_hit[i] >= 1000, "COV", $sformatf("%s: only %0d alias hits",
                                                       cdfg_name(CdfgCfg[i].id), n_alias_hit[i]));
    end

    if (n_fail != 0) $fatal(1, "[cdfg_cfg_check] FAIL: %0d of %0d checks failed", n_fail, n_check);
    $display("[cdfg_cfg_check] PASS: %0d checks on %0d instructions, %0d CDFGs, 0 failed", n_check,
             n_instr, NbCdfg);
    $finish;
  end

endmodule
