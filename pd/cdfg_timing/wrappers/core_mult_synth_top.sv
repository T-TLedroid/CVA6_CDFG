// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Timing reference for pd/cdfg_timing: the core's own multiplier
// (core/multiplier.sv) as the cv32a65x EX stage drives it.
//
// The logic in front of the multiplier is copied from the core:
//   - core/ex_stage.sv "4. Multiplication": with SuperscalarEn the operands come
//     from issue port 0 or 1, selected by mult_valid_i ("input silencing").
//   - core/mult.sv: mul_valid_op = ~flush_i && mult_valid_i && operation is a
//     multiply.
// In the core these inputs come from the issue-stage registers
// (issue_read_operands.sv, fu_data_q), so a path that starts at an operand
// input of this wrapper is a register-to-register path in the core.
// Synthesis only; not part of any simulation build.

module core_mult_synth_top
  import ariane_pkg::*;
#(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = build_config_pkg::build_config(
        cva6_config_pkg::cva6_cfg
    )
) (
    input  logic                                                    clk_i,
    input  logic                                                    rst_ni,
    input  logic                                                    flush_i,
    input  logic [CVA6Cfg.NrIssuePorts-1:0]                         mult_valid_i,
    input  fu_op [CVA6Cfg.NrIssuePorts-1:0]                         operation_i,
    input  logic [CVA6Cfg.NrIssuePorts-1:0][         CVA6Cfg.XLEN-1:0] operand_a_i,
    input  logic [CVA6Cfg.NrIssuePorts-1:0][         CVA6Cfg.XLEN-1:0] operand_b_i,
    input  logic [CVA6Cfg.NrIssuePorts-1:0][CVA6Cfg.TRANS_ID_BITS-1:0] trans_id_i,
    output logic [                             CVA6Cfg.XLEN-1:0]    result_o,
    output logic                                                    mult_valid_o,
    output logic [                    CVA6Cfg.TRANS_ID_BITS-1:0]    mult_trans_id_o
);

  // ex_stage.sv: input silencing / issue-port select
  fu_op                             sel_operation;
  logic [         CVA6Cfg.XLEN-1:0] sel_operand_a;
  logic [         CVA6Cfg.XLEN-1:0] sel_operand_b;
  logic [CVA6Cfg.TRANS_ID_BITS-1:0] sel_trans_id;

  always_comb begin
    sel_operation = mult_valid_i[0] ? operation_i[0] : ADD;  // '0 of fu_op
    sel_operand_a = mult_valid_i[0] ? operand_a_i[0] : '0;
    sel_operand_b = mult_valid_i[0] ? operand_b_i[0] : '0;
    sel_trans_id  = mult_valid_i[0] ? trans_id_i[0] : '0;
    if (CVA6Cfg.SuperscalarEn) begin
      if (mult_valid_i[1]) begin
        sel_operation = operation_i[1];
        sel_operand_a = operand_a_i[1];
        sel_operand_b = operand_b_i[1];
        sel_trans_id  = trans_id_i[1];
      end
    end
  end

  // mult.sv
  logic mul_valid_op;
  assign mul_valid_op = ~flush_i && (|mult_valid_i) &&
      (sel_operation inside {MUL, MULH, MULHU, MULHSU, MULW, CLMUL, CLMULH, CLMULR});

  multiplier #(
      .CVA6Cfg(CVA6Cfg)
  ) i_multiplier (
      .clk_i,
      .rst_ni,
      .trans_id_i     (sel_trans_id),
      .operation_i    (sel_operation),
      .operand_a_i    (sel_operand_a),
      .operand_b_i    (sel_operand_b),
      .result_o       (result_o),
      .mult_valid_i   (mul_valid_op),
      .mult_valid_o   (mult_valid_o),
      .mult_trans_id_o(mult_trans_id_o)
  );

endmodule
