// AutoISA Direct-CI Phase 2 -- consistency check of the generated CDFG
// configuration package (cdfg_cfg_pkg, from config/cdfg/cdfg_table.yaml) against
// the RTL that is the truth today: cvxif_instr_pkg::CoproInstr and the real
// instr_decoder module.
//
// The check is generic: it iterates over CdfgCfg and never names a CDFG, so it
// needs no edit when a CDFG is added to the table.
//
//   K1  every legacy alias is an existing CoproInstr entry (same instr and mask)
//   K2  ... whose accept / writeback / register_read agree with the table
//   K3  no table encoding overlaps a CoproInstr entry other than its own alias
//       (the class encoding space is free today)
//   K4  the Phase-1 decoder selects a CDFG opcode  <=>  cdfg_decode() reports an
//       alias hit
//   K5  on an alias hit: opcode name == cdfg_name(id), latency_sel == param,
//       register_read and writeback agree
//   K6  an instruction in the class encoding is not accepted by the Phase-1
//       decoder
//   K7  cdfg_decode() is self-consistent: at most one entry matches, id and
//       param are the instruction's fields
//   K8  inside the class opcode, an instruction hits iff its id is configured
//       and every parameter bit the CDFG does not own is zero (re-derived here
//       from register_read / param_mask, independently of the generated masks)
//
// Ends with "[cdfg_cfg_check] PASS ..." or $fatal after printing
// "CFG CHECK FAIL <Kn> ..." lines.

module cdfg_cfg_check_tb;
  import cvxif_instr_pkg::*;
  import cdfg_cfg_pkg::*;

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
  x_issue_resp_t issue_resp;
  x_register_t   register;
  registers_t    registers;
  opcode_t       opcode;
  logic [2:0]    latency_sel;
  logic          issue_ready;
  hartid_t       hartid;
  id_t           id;
  logic [4:0]    rd;

  // The real Phase-1 decoder, bound exactly as in cvxif_example_coprocessor.
  instr_decoder #(
      .copro_issue_resp_t(cvxif_instr_pkg::copro_issue_resp_t),
      .opcode_t          (cvxif_instr_pkg::opcode_t),
      .NbInstr           (cvxif_instr_pkg::NbInstr),
      .CoproInstr        (cvxif_instr_pkg::CoproInstr),
      .NrRgprPorts       (NrRgprPorts),
      .hartid_t          (hartid_t),
      .id_t              (id_t),
      .x_issue_req_t     (x_issue_req_t),
      .x_issue_resp_t    (x_issue_resp_t),
      .x_register_t      (x_register_t),
      .registers_t       (registers_t)
  ) i_dec (
      .clk_i           (clk),
      .rst_ni          (1'b1),
      .issue_valid_i   (1'b1),
      .issue_req_i     (issue_req),
      .issue_ready_o   (issue_ready),
      .issue_resp_o    (issue_resp),
      .register_valid_i(1'b1),
      .register_i      (register),
      .registers_o     (registers),
      .opcode_o        (opcode),
      .latency_sel_o   (latency_sel),
      .hartid_o        (hartid),
      .id_o            (id),
      .rd_o            (rd)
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
  function automatic logic legacy_is_cdfg(input opcode_t op);
    for (int unsigned i = 0; i < NbCdfg; i++)
      if (op.name() == cdfg_name(CdfgCfg[i].id)) return 1'b1;
    return 1'b0;
  endfunction

  // ---- static checks on the tables (K1, K2, K3) ---------------------------
  task automatic check_tables();
    for (int unsigned i = 0; i < NbCdfg; i++) begin
      int unsigned found;
      found = 0;
      for (int unsigned k = 0; k < NbInstr; k++) begin
        logic own_alias;
        own_alias = CdfgCfg[i].has_alias && (CoproInstr[k].instr == CdfgCfg[i].alias_instr) &&
                    (CoproInstr[k].mask == CdfgCfg[i].alias_mask);
        if (own_alias) begin
          found++;
          check(CoproInstr[k].resp.accept && (CoproInstr[k].resp.writeback == CdfgCfg[i].writeback)
                && (CoproInstr[k].resp.register_read == CdfgCfg[i].register_read), "K2",
                $sformatf("%s: alias writeback/register_read %0b/%03b, CoproInstr[%0d] has %0b/%03b",
                          cdfg_name(CdfgCfg[i].id), CdfgCfg[i].writeback,
                          CdfgCfg[i].register_read, k, CoproInstr[k].resp.writeback,
                          CoproInstr[k].resp.register_read));
          check(CoproInstr[k].opcode.name() == cdfg_name(CdfgCfg[i].id), "K2",
                $sformatf("%s: alias is CoproInstr[%0d], whose opcode is %s",
                          cdfg_name(CdfgCfg[i].id), k, CoproInstr[k].opcode.name()));
        end else begin
          check(!overlap(CdfgCfg[i].instr, CdfgCfg[i].mask, CoproInstr[k].instr,
                         CoproInstr[k].mask), "K3",
                $sformatf("%s: class encoding overlaps CoproInstr[%0d] (%s)",
                          cdfg_name(CdfgCfg[i].id), k, CoproInstr[k].opcode.name()));
          if (CdfgCfg[i].has_alias)
            check(!overlap(CdfgCfg[i].alias_instr, CdfgCfg[i].alias_mask, CoproInstr[k].instr,
                           CoproInstr[k].mask), "K3",
                  $sformatf("%s: legacy alias overlaps CoproInstr[%0d] (%s)",
                            cdfg_name(CdfgCfg[i].id), k, CoproInstr[k].opcode.name()));
        end
      end
      if (CdfgCfg[i].has_alias)
        check(found == 1, "K1", $sformatf("%s: legacy alias matches %0d CoproInstr entries, expected 1",
                                          cdfg_name(CdfgCfg[i].id), found));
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
    legacy  = legacy_is_cdfg(opcode);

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
                    opcode.name(), d.hit, d.is_alias));

    if (d.hit) begin
      check(d.id == CdfgCfg[d.idx].id, "K7", $sformatf("instr %h: id %0d but idx %0d", instr, d.id,
                                                       d.idx));
      check(d.param == (instr[31:25] & CdfgCfg[d.idx].param_mask), "K7",
            $sformatf("instr %h: param %b", instr, d.param));
      if (d.is_alias) begin
        n_alias_hit[d.idx]++;
        check(opcode.name() == cdfg_name(d.id), "K5",
              $sformatf("instr %h: Phase-1 opcode %s, table says %s", instr, opcode.name(),
                        cdfg_name(d.id)));
        check((d.param[CdfgParamWidth-1:3] == '0) && (latency_sel == d.param[2:0]), "K5",
              $sformatf("instr %h (%s): Phase-1 latency_sel %0d, table param %0d", instr,
                        cdfg_name(d.id), latency_sel, d.param));
        check(issue_resp.accept && (issue_resp.register_read == CdfgCfg[d.idx].register_read) &&
              (issue_resp.writeback == CdfgCfg[d.idx].writeback), "K5",
              $sformatf("instr %h (%s): Phase-1 accept/writeback/register_read %0b/%0b/%03b",
                        instr, cdfg_name(d.id), issue_resp.accept, issue_resp.writeback,
                        issue_resp.register_read));
      end else begin
        n_class_hit[d.idx]++;
        check((instr[6:0] == CdfgClassOpcode) && (instr[14:12] == d.id), "K7",
              $sformatf("instr %h: class hit with id %0d", instr, d.id));
        check(!issue_resp.accept && (opcode == ILLEGAL), "K6",
              $sformatf("instr %h (class encoding of %s) is accepted by the Phase-1 decoder as %s",
                        instr, cdfg_name(d.id), opcode.name()));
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
    for (int unsigned k = 0; k < NbInstr; k++)
      repeat (500) probe(fill(CoproInstr[k].instr, CoproInstr[k].mask));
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
