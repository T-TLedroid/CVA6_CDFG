// Copyright 2026 Man To Tam
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// GENERATED FILE -- DO NOT EDIT.
// Source : config/cdfg/cdfg_table.yaml
// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)
//
// AutoISA Direct-CI testbenches: a provider contract checker
// (cdfg_provider_checker.sv) bound to every provider module the CDFG table names,
// once per module. Included inside the module of cdfg_tb.sv,
// cdfg_provider_contract_tb.sv and cdfg_engine_equiv_tb.sv. bind follows the
// module wherever it is instantiated: inside cdfg_dispatch this is the only place
// where an ack or abort routed to the wrong provider is visible. NAME is what a
// violation reports, e.g. "CONTRACT VIOLATION C3 [cdfg_prov_demo]".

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
