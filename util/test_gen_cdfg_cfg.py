#!/usr/bin/env python3
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
"""Tests for util/gen_cdfg_cfg.py and config/cdfg/cdfg_table.yaml.

    python3 util/test_gen_cdfg_cfg.py                      # run the tests
    python3 util/test_gen_cdfg_cfg.py --require-toolchain  # assembler tests may not skip
    python3 util/test_gen_cdfg_cfg.py --list-mutations
    python3 util/test_gen_cdfg_cfg.py --emit-mutation NAME OUT.sv

The tests cover: the committed table and its derived encodings; the generated
package, provider bank, testbench reference package, assembler macros, C
reference header, checker binds and the provider blocks of the three file lists
(current, one instance per CDFG on its own index, one bind and one file-list
line per provider module, every provider file present, --providers); the validator (one negative case per rule); the reference package
against eval_expr() in Verilator and the C header with the host compiler, at XLEN
32 and 64, and the encodings of the header's cdfg_exec(); the assembler round trip
of every .insn template and of the legacy and the generated class-encoded
(<mnemonic>_cls) macros that cvxif_macros.h provides; parameters packed at
lsb != 0 (no committed entry has them) in the macros, the reference package,
the C header and the latency checks, on a synthetic table; and the
latency expressions against the measured latency CSVs, each parameter read from
its bits of the parameter field (CDFGs whose latency depends on an operand are
checked against their own test's vectors instead).

The mutations are deliberately wrong-but-plausible packages. They are consumed
by verif/regress/autoisa_direct_ci_cfg.sh --mutations, which requires the
SystemVerilog consistency check (cdfg_cfg_check_tb.sv) to reject each one.
"""

import contextlib
import copy
import csv
import glob
import io
import itertools
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_cdfg_cfg as g  # noqa: E402

REPO = g.REPO
MACROS_DIR = os.path.join(REPO, "verif", "tests", "custom", "cv_xif")
RESULTS_DIR = os.path.join(REPO, "results", "autoisa_direct_ci")
TEST_REGS = {"rd": 10, "rs1": 11, "rs2": 12, "rs3": 13}


def raw_table():
    import yaml
    with open(g.DEFAULT_YAML, encoding="utf-8") as f:
        return yaml.safe_load(f)


def by_name(raw, name):
    return next(c for c in raw["cdfgs"] if c["name"] == name)


# --------------------------------------------------------------------------
# Negative cases: (description, mutation of the raw document, expected error text)
# --------------------------------------------------------------------------
# The committed entries the tests below name; _make_room never drops them.
NAMED = ("delay", "cdfg_demo", "varmul")


def _free(raw):
    """Class ids that no entry of the raw document uses and that are not reserved."""
    f = raw["class"]["id_field"]
    used = {c["id"] for c in raw["cdfgs"]} | set(raw["class"].get("reserved_ids", []))
    return [i for i in range(1 << (f["msb"] - f["lsb"] + 1)) if i not in used]


def _make_room(raw, n):
    """The n lowest free class ids of the raw document. A table with fewer free
    ids first loses entries from its end (never one of NAMED), so the synthetic
    CDFGs of these tests fit any legal table, up to 7 CDFGs."""
    while len(_free(raw)) < n:
        raw["cdfgs"].remove(next(c for c in reversed(raw["cdfgs"]) if c["name"] not in NAMED))
    return _free(raw)[:n]


def _full_raw():
    """The committed table with every free id taken by a 1-operand CDFG
    (fill<id>): the largest table the class allows."""
    raw = raw_table()
    for i in _free(raw):
        raw["cdfgs"].append({"id": i, "name": f"fill{i}", "mnemonic": f"cus_fill{i}",
                             "provider": f"cdfg_prov_fill{i}",
                             "operands": [{"reg": "rs1", "name": "a"}], "params": [],
                             "result": {"writeback": True, "status_width": 0},
                             "reference": "a", "latency": "1"})
    return raw


def _extra(raw, **changes):
    """Append a valid 2-operand CDFG on the lowest free id (_make_room), then
    apply changes to it."""
    c = {"id": _make_room(raw, 1)[0], "name": "extra", "mnemonic": "cus_extra",
         "provider": "cdfg_prov_extra",
         "operands": [{"reg": "rs1", "name": "a"}, {"reg": "rs2", "name": "b"}],
         "params": [], "result": {"writeback": True, "status_width": 0},
         "reference": "a + b", "latency": "2"}
    c.update(changes)
    raw["cdfgs"].append(c)


NEGATIVE = [
    ("unknown top-level key", lambda r: r.update(extra=1), "unknown key"),
    ("missing key", lambda r: by_name(r, "delay").pop("provider"), "missing key"),
    ("unsupported schema version", lambda r: r.update(schema_version=2), "schema_version"),
    ("class opcode that cannot carry rs3", lambda r: r["class"].update(opcode="CUSTOM_2"),
     "only delivers rs3"),
    ("id field moved", lambda r: r["class"].update(id_field={"msb": 26, "lsb": 25}),
     "only supports"),
    ("reserved id", lambda r: by_name(r, "delay").update(id=0), "is reserved"),
    ("id outside the field", lambda r: by_name(r, "delay").update(id=8), "outside 0..7"),
    ("duplicate id", lambda r: by_name(r, "delay").update(id=2), "duplicate id"),
    ("duplicate name", lambda r: _extra(r, name="delay"), "duplicate name"),
    ("duplicate mnemonic", lambda r: _extra(r, mnemonic="cus_delay"), "duplicate mnemonic"),
    ("bad name", lambda r: _extra(r, name="Extra"), "lower_snake_case"),
    ("operands out of order",
     lambda r: _extra(r, operands=[{"reg": "rs2", "name": "b"}, {"reg": "rs1", "name": "a"}]),
     "rs1, rs2, rs3 order"),
    ("operand register repeated",
     lambda r: _extra(r, operands=[{"reg": "rs1", "name": "a"}, {"reg": "rs1", "name": "b"}]),
     "rs1, rs2, rs3 order"),
    ("unknown operand register",
     lambda r: _extra(r, operands=[{"reg": "rs4", "name": "a"}], reference="a"), "not one of"),
    ("too many parameter bits with rs3",
     lambda r: by_name(r, "cdfg_demo")["params"][0].update(width=3, values=[0]),
     "only 2 are available"),
    ("too many parameter bits without rs3",
     lambda r: _extra(r, params=[{"name": "p", "width": 4}, {"name": "q", "width": 4}]),
     "only 7 are available"),
    ("parameter value outside its width",
     lambda r: by_name(r, "delay")["params"][0].update(values=[0, 8]), "outside 0..7"),
    ("operand and parameter share a name",
     lambda r: _extra(r, params=[{"name": "a", "width": 1}]), "must be unique"),
    ("register name used as a parameter name",
     lambda r: _extra(r, params=[{"name": "rd", "width": 1}]), "register name"),
    ("reference uses an unknown name", lambda r: _extra(r, reference="a + z"), "unknown name"),
    ("reference uses a function call", lambda r: _extra(r, reference="abs(a)"), "may be called"),
    ("reference uses division", lambda r: _extra(r, reference="a / b"), "not allowed"),
    ("comparison used as a value", lambda r: _extra(r, reference="a < b"),
     "only allowed as the condition"),
    ("conditional on a non-comparison", lambda r: _extra(r, reference="a if b else 0"),
     "must be one comparison"),
    ("conditional on a chained comparison",
     lambda r: _extra(r, reference="a if 0 < a < b else b"), "must be one comparison"),
    ("conditional on a boolean operator",
     lambda r: _extra(r, reference="a if a < 1 and b < 1 else b"), "must be one comparison"),
    ("conditional uses an unknown name",
     lambda r: _extra(r, latency="1 if z < 2 else 2"), "unknown name"),
    ("call of an unknown function",
     lambda r: _extra(r, latency="popcount(b) + 1"), "may be called"),
    ("call of a method",
     lambda r: _extra(r, latency="math.bitlen(b) + 1"), "may be called"),
    ("bitlen with two arguments",
     lambda r: _extra(r, latency="bitlen(a, b) + 1"), "exactly one positional"),
    ("bitlen with a keyword argument",
     lambda r: _extra(r, latency="bitlen(x=b) + 1"), "exactly one positional"),
    ("bitlen latency below one cycle",
     lambda r: _extra(r, latency="bitlen(b)"), "below 1 cycle"),
    ("latency below one cycle", lambda r: by_name(r, "delay").update(latency="lat_sel"),
     "below 1 cycle"),
    ("negative latency, which wraps above the bound",
     lambda r: by_name(r, "delay").update(latency="lat_sel - 1"), "above 65535"),
    ("writeback without reference", lambda r: by_name(r, "delay").pop("reference"),
     "'reference' is required"),
    ("alias not 32 bits",
     lambda r: by_name(r, "delay")["legacy_alias"].update(instr="0101"), "32 binary digits"),
    ("alias instr outside mask",
     lambda r: by_name(r, "delay")["legacy_alias"].update(
         instr="00001_00_00000_00000_0_10_00000_1111011"), "outside mask"),
    ("alias does not fix the opcode",
     lambda r: by_name(r, "delay")["legacy_alias"].update(
         instr="00000_00_00000_00000_0_10_00000_1111010",
         mask="11110_00_00000_00000_1_11_00000_1111110"), "whole opcode"),
    ("alias parameter bits disagree with params",
     lambda r: by_name(r, "delay")["legacy_alias"].update(
         mask="00000_00_00000_00000_1_11_00000_1111111"), "declared parameters require"),
    ("alias fixes an operand field",
     lambda r: by_name(r, "delay")["legacy_alias"].update(
         mask="11110_00_00000_00001_1_11_00000_1111111"), "rs1 operand field"),
    ("alias fixes rs3 of a 3-operand CDFG",
     lambda r: by_name(r, "cdfg_demo")["legacy_alias"].update(
         mask="10000_00_00000_00000_1_11_00000_1111111"), "rs3 operand"),
    ("alias fixes rd of a writeback instruction",
     lambda r: by_name(r, "delay")["legacy_alias"].update(
         mask="11110_00_00000_00000_1_11_00001_1111111"), "rd field"),
    ("two CDFGs share an encoding",
     lambda r: _extra(r, operands=[{"reg": "rs1", "name": "a"}], reference="a",
                      params=[{"name": "p", "width": 3}],
                      legacy_alias=copy.deepcopy(by_name(r, "delay")["legacy_alias"])),
     "overlap"),
]


# --------------------------------------------------------------------------
# Mutations for the SystemVerilog consistency check: name -> (rule, kind, fn)
#   kind "yaml": fn mutates the raw document (it stays valid for the generator)
#   kind "text": fn rewrites the generated package text (a generator bug)
# --------------------------------------------------------------------------
def _m_regread(r):
    by_name(r, "delay")["operands"].append({"reg": "rs2", "name": "b"})


def _m_alias_funct3(r):
    by_name(r, "delay")["legacy_alias"]["instr"] = "00000_00_00000_00000_0_11_00000_1111011"


def _m_id0(r):
    r["class"]["reserved_ids"] = []
    by_name(r, "delay")["id"] = 0


def _m_name(r):
    by_name(r, "delay")["name"] = "delay2"


def _sub1(pattern, repl):
    def fn(text):
        new, n = re.subn(pattern, repl, text, count=1, flags=re.M)
        if n != 1:
            raise RuntimeError(f"mutation pattern {pattern!r} did not apply")
        return new
    return fn


MUTATIONS = {
    "regread": ("K2", "yaml", _m_regread),
    "alias_funct3": ("K1", "yaml", _m_alias_funct3),
    "id0": ("K3", "yaml", _m_id0),
    "name": ("K4", "yaml", _m_name),
    "param_slice": ("K7", "text", _sub1(r"instr\[31:25\] & CdfgCfg", "instr[30:24] & CdfgCfg")),
    "class_mask": ("K8", "text", _sub1(r"^(\s+mask: 32'b)11110", r"\g<1>00000")),
    "param_mask": ("K5", "text", _sub1(r"param_mask: 7'b0000111", "param_mask: 7'b0000011")),
}


def emit_mutation(name, out_path):
    rule, kind, fn = MUTATIONS[name]
    raw = raw_table()
    if kind == "yaml":
        fn(raw)
    text = g.render_sv(g.validate(raw))
    if kind == "text":
        text = fn(text)
    if text == g.render_sv(g.validate(raw_table())):
        raise RuntimeError(f"mutation {name} did not change the package")
    with open(out_path, "w", encoding="utf-8") as f:
        f.write(text)


# --------------------------------------------------------------------------
# Tests
# --------------------------------------------------------------------------
class Skip(Exception):
    pass


def test_table_values():
    """The committed table produces the encodings recorded in the Phase-2 plan."""
    t = g.validate(raw_table())
    assert t["class"]["opcode"] == 0b1001111 and t["class"]["reserved_ids"] == [0]
    want = {
        "delay": dict(id=1, instr=0x0000104F, mask=0xF000707F, register_read=0b001,
                      param_mask=0b111, alias=(0x0000207B, 0xF000707F)),
        "cdfg_demo": dict(id=2, instr=0x0000204F, mask=0x0000707F, register_read=0b111,
                          param_mask=0b11, alias=(0x00002043, 0x0000707F)),
        # no parameters: all of instr[31:25] is in the mask; no legacy alias
        "varmul": dict(id=3, instr=0x0000304F, mask=0xFE00707F, register_read=0b011,
                       param_mask=0, alias=None),
    }
    got = {c["name"]: c for c in t["cdfgs"]}
    assert set(got) == set(want), sorted(got)
    for name, fields in want.items():
        for key, val in fields.items():
            assert got[name][key] == val, (name, key, got[name][key], val)


def test_generated_file_is_current():
    table = g.validate(raw_table())
    text = g.render_sv(table)
    assert text == g.render_sv(g.validate(raw_table())), "rendering is not deterministic"
    with open(g.DEFAULT_SV, encoding="utf-8") as f:
        assert f.read() == text, "cdfg_cfg_pkg.sv is stale; run python3 util/gen_cdfg_cfg.py"
    bank = g.render_bank(g.validate(raw_table()))
    assert bank == g.render_bank(g.validate(raw_table())), "rendering is not deterministic"
    with open(g.DEFAULT_BANK, encoding="utf-8") as f:
        assert f.read() == bank, "cdfg_prov_bank.sv is stale; run python3 util/gen_cdfg_cfg.py"
    ref = g.render_ref(g.validate(raw_table()))
    assert ref == g.render_ref(g.validate(raw_table())), "rendering is not deterministic"
    with open(g.DEFAULT_REF, encoding="utf-8") as f:
        assert f.read() == ref, "cdfg_ref_pkg.sv is stale; run python3 util/gen_cdfg_cfg.py"
    quiet = io.StringIO()
    with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(quiet), \
            contextlib.redirect_stderr(quiet):
        assert g.main(["--check"]) == 0
        stale = os.path.join(d, "pkg.sv")
        n = len(table["cdfgs"])
        bad = text.replace(f"NbCdfg = {n};", f"NbCdfg = {n + 1};")
        assert bad != text, "stale-package corruption did not apply"
        with open(stale, "w", encoding="utf-8") as f:
            f.write(bad)
        assert g.main(["--check", "--sv-out", stale]) == 1, "--check accepted a stale file"
        assert g.main(["--check", "--sv-out", os.path.join(d, "missing.sv")]) == 1
        stale = os.path.join(d, "bank.sv")
        bad = bank.replace("start_i[1]", "start_i[0]")
        assert bad != bank, "stale-bank corruption did not apply"
        with open(stale, "w", encoding="utf-8") as f:
            f.write(bad)
        assert g.main(["--check", "--bank-out", stale]) == 1, "--check accepted a stale bank"
        assert g.main(["--check", "--bank-out", os.path.join(d, "missing.sv")]) == 1
        stale = os.path.join(d, "ref.sv")
        bad = ref.replace("return cdfg_w(rs1, xlen);", "return cdfg_w(rs2, xlen);")
        assert bad != ref, "stale-reference corruption did not apply"
        with open(stale, "w", encoding="utf-8") as f:
            f.write(bad)
        assert g.main(["--check", "--ref-out", stale]) == 1, "--check accepted a stale reference"
        assert g.main(["--check", "--ref-out", os.path.join(d, "missing.sv")]) == 1
        macros = g.render_macros(g.validate(raw_table()))
        assert macros == g.render_macros(g.validate(raw_table())), "rendering is not deterministic"
        with open(g.DEFAULT_MACROS, encoding="utf-8") as f:
            assert f.read() == macros, \
                "cvxif_cdfg_macros.h is stale; run python3 util/gen_cdfg_cfg.py"
        stale = os.path.join(d, "macros.h")
        n_free = len(g.free_ids(table))
        bad = macros.replace(f"CDFG_NB_FREE_IDS {n_free}", f"CDFG_NB_FREE_IDS {n_free + 1}")
        assert bad != macros, "stale-macros corruption did not apply"
        with open(stale, "w", encoding="utf-8") as f:
            f.write(bad)
        assert g.main(["--check", "--macros-out", stale]) == 1, "--check accepted stale macros"
        assert g.main(["--check", "--macros-out", os.path.join(d, "missing.h")]) == 1
        cref = g.render_c_ref(g.validate(raw_table()))
        assert cref == g.render_c_ref(g.validate(raw_table())), "rendering is not deterministic"
        with open(g.DEFAULT_C_REF, encoding="utf-8") as f:
            assert f.read() == cref, "cvxif_cdfg_ref.h is stale; run python3 util/gen_cdfg_cfg.py"
        stale = os.path.join(d, "ref.h")
        bad = cref.replace(f"#define CDFG_NB {n}", f"#define CDFG_NB {n + 1}")
        assert bad != cref, "stale-C-header corruption did not apply"
        with open(stale, "w", encoding="utf-8") as f:
            f.write(bad)
        assert g.main(["--check", "--c-out", stale]) == 1, "--check accepted a stale C header"
        assert g.main(["--check", "--c-out", os.path.join(d, "missing.h")]) == 1
        binds = g.render_binds(g.validate(raw_table()))
        assert binds == g.render_binds(g.validate(raw_table())), "rendering is not deterministic"
        with open(g.DEFAULT_BINDS, encoding="utf-8") as f:
            assert f.read() == binds, "cdfg_prov_binds.svh is stale; run python3 util/gen_cdfg_cfg.py"
        stale = os.path.join(d, "binds.svh")
        last = table["cdfgs"][-1]["provider"]
        bad = binds.replace(f'.NAME("{last}")', '.NAME("cdfg_prov_other")')
        assert bad != binds, "stale-binds corruption did not apply"
        with open(stale, "w", encoding="utf-8") as f:
            f.write(bad)
        assert g.main(["--check", "--binds-out", stale]) == 1, "--check accepted stale binds"
        assert g.main(["--check", "--binds-out", os.path.join(d, "missing.svh")]) == 1
        # The file lists: only the block between the markers is generated.
        for dest, path, comment, prefix in g.FLISTS:
            opt = "--" + dest.replace("_", "-")
            with open(path, encoding="utf-8") as f:
                flist = f.read()
            assert g.update_flist(flist, comment, prefix, table, path) == flist, \
                f"the provider block of {path} is stale; run python3 util/gen_cdfg_cfg.py"
            begin, end = f"{comment} {g.FLIST_BEGIN}\n", f"{comment} {g.FLIST_END}\n"
            line = f"{prefix}{last}.sv\n"
            assert flist.count(line) == 1 and flist.index(begin) < flist.index(line) \
                < flist.index(end), f"{path}: {line.strip()} is not inside the block"
            stale = os.path.join(d, os.path.basename(path))
            for what, bad in (("a provider line dropped", flist.replace(line, "")),
                              ("the END marker missing", flist.replace(end, "")),
                              ("the BEGIN marker twice", flist.replace(begin, begin + begin)),
                              ("the markers swapped", flist.replace(begin, "@").replace(
                                  end, begin).replace("@", end))):
                assert bad != flist, f"{path}: corruption '{what}' did not apply"
                with open(stale, "w", encoding="utf-8") as f:
                    f.write(bad)
                assert g.main(["--check", opt, stale]) == 1, f"--check accepted {what} in {path}"
            assert g.main(["--check", opt, os.path.join(d, "missing.flist")]) == 1
            # Outside the block a file list is not the generator's: kept byte for byte.
            other = flist.replace(begin, "// hand-written\n" + begin).replace(line, "x.sv\n")
            fixed = g.update_flist(other, comment, prefix, table, path)
            assert fixed == flist.replace(begin, "// hand-written\n" + begin), path
        # Writing: every output into d; a stale block is rewritten, a file list
        # without markers is left alone and fails the run.
        outs = {o: os.path.join(d, "w_" + o) for o in
                ("sv-out", "bank-out", "ref-out", "macros-out", "c-out", "binds-out")}
        flists = {dest: os.path.join(d, "w_" + dest) for dest, _, _, _ in g.FLISTS}
        for dest, path, comment, prefix in g.FLISTS:
            with open(path, encoding="utf-8") as f:
                flist = f.read()
            with open(flists[dest], "w", encoding="utf-8") as f:
                f.write(flist.replace(f"{prefix}{last}.sv\n", ""))
        args = [a for o, p in outs.items() for a in ("--" + o, p)]
        args += [a for dest, p in flists.items() for a in ("--" + dest.replace("_", "-"), p)]
        assert g.main(args) == 0
        for dest, path, _, _ in g.FLISTS:
            with open(path, encoding="utf-8") as f, open(flists[dest], encoding="utf-8") as h:
                assert f.read() == h.read(), f"writing did not restore the block of {path}"
        with open(outs["binds-out"], encoding="utf-8") as f:
            assert f.read() == binds
        dest0, _, comment0, _ = g.FLISTS[0]
        with open(flists[dest0], "w", encoding="utf-8") as f:
            f.write("no markers\n")
        assert g.main(args) == 1, "writing accepted a file list without markers"
        with open(flists[dest0], encoding="utf-8") as f:
            assert f.read() == "no markers\n", "a file list without markers was changed"


def test_provider_bank():
    """One instance per CDFG, of its provider, wired to its own index only."""
    t = g.validate(raw_table())
    bank = g.render_bank(t)
    insts = re.findall(r"^  (\w+) #\(\n(?:.*\n)*?  \) i_(\w+) \(\n((?:      \..*\n)+)  \);",
                       bank, re.M)
    assert [(p, n) for p, n, _ in insts] == [(c["provider"], c["name"]) for c in t["cdfgs"]], \
        insts
    for i, (_, name, ports) in enumerate(insts):
        idx = set(re.findall(r"\[(\d+)\]", ports))
        assert idx == {str(i)}, (name, idx)
        for port in ("start_i", "abort_i", "ack_i", "idle_o", "done_o", "result_o", "status_o"):
            assert f".{port:<10}({port}[{i}])" in ports, (name, port)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        assert g.main(["--providers"]) == 0
    want = [f"{i} {c['name']} {c['provider']} core/cvxif_example/{c['provider']}.sv"
            for i, c in enumerate(t["cdfgs"])]
    assert out.getvalue().splitlines() == want, out.getvalue()
    for line in want:
        assert os.path.isfile(os.path.join(REPO, line.split()[3])), line
    bind_re = re.compile(r'^  bind (\w+) cdfg_provider_checker #\(\n.*\.NAME\("(\w+)"\)', re.M)
    binds = bind_re.findall(g.render_binds(t))
    assert binds == [(c["provider"], c["provider"]) for c in t["cdfgs"]], binds
    # A provider shared by two entries: an instance per entry, one bind, one line.
    raw = raw_table()
    _extra(raw, provider=t["cdfgs"][0]["provider"])
    t2 = g.validate(raw)
    shared = t2["cdfgs"][0]["provider"]
    assert [c["provider"] for c in t2["cdfgs"]].count(shared) == 2
    assert g.render_bank(t2).count(f"  {shared} #(") == 2
    assert bind_re.findall(g.render_binds(t2)) == \
        [(p, p) for p in dict.fromkeys(c["provider"] for c in t2["cdfgs"])]
    block = g.update_flist(f"# {g.FLIST_BEGIN}\n# {g.FLIST_END}\n", "#", "", t2, "test")
    assert block.count(f"{shared}.sv\n") == 1, block
    return f"{len(insts)} provider instances, {len(binds)} checker binds, --providers"


def test_provider_files():
    """Every provider named by the table exists as a module in core/cvxif_example."""
    t = g.validate(raw_table())
    g.check_providers(t)
    with tempfile.TemporaryDirectory() as d:
        for c in t["cdfgs"]:
            with open(os.path.join(d, c["provider"] + ".sv"), "w", encoding="utf-8") as f:
                f.write(f"// test\nmodule {c['provider']} #(\n);\nendmodule\n")
        g.check_providers(t, d)
        t["cdfgs"][0]["provider"] = "cdfg_prov_missing"
        try:
            g.check_providers(t, d)
        except g.CfgError as exc:
            assert "has no file" in str(exc), exc
        else:
            raise AssertionError("a provider without a file was accepted")
        with open(os.path.join(d, "cdfg_prov_missing.sv"), "w", encoding="utf-8") as f:
            f.write("module cdfg_prov_missing_v2 (\n);\nendmodule\n")
        try:
            g.check_providers(t, d)
        except g.CfgError as exc:
            assert "does not declare module" in str(exc), exc
        else:
            raise AssertionError("a provider file without that module was accepted")
    quiet = io.StringIO()
    raw = raw_table()
    by_name(raw, "delay")["provider"] = "cdfg_prov_missing"
    with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(quiet), \
            contextlib.redirect_stderr(quiet):
        import yaml
        bad = os.path.join(d, "table.yaml")
        with open(bad, "w", encoding="utf-8") as f:
            yaml.safe_dump(raw, f)
        assert g.main(["--check", "--yaml", bad]) == 2, "main accepted a missing provider"
    assert "'cdfg_prov_missing' has no file" in quiet.getvalue(), quiet.getvalue()


def test_negative_cases():
    """Every invalid table is rejected, built from the committed table and from a
    full one (_full_raw, no free id left), so the cases that add a CDFG (_extra)
    do not depend on the ids the table uses."""
    full = g.validate(_full_raw())
    assert not g.free_ids(full), g.free_ids(full)
    for base in (raw_table, _full_raw):
        for desc, mutate, want in NEGATIVE:
            raw = base()
            mutate(raw)
            try:
                g.validate(raw)
            except g.CfgError as exc:
                assert want in str(exc), \
                    f"{desc} ({base.__name__}): expected {want!r} in error, got: {exc}"
            else:
                raise AssertionError(f"{desc} ({base.__name__}): the validator accepted it")
    return (f"{len(NEGATIVE)} invalid tables rejected, built from the committed table "
            f"and from a full one ({len(full['cdfgs'])} CDFGs)")


def test_mutations_are_valid_and_distinct():
    """Every mutation still passes the generator, so only the SV check can catch it."""
    base = g.render_sv(g.validate(raw_table()))
    with tempfile.TemporaryDirectory() as d:
        for name in MUTATIONS:
            out = os.path.join(d, name + ".sv")
            emit_mutation(name, out)
            with open(out, encoding="utf-8") as f:
                assert f.read() != base, name


def test_expressions():
    assert g.eval_expr("((a * b) + c) ^ (a + c)", dict(a=0xFFFFFFFF, b=2, c=3), 32) == \
        (((0xFFFFFFFF * 2) + 3) & 0xFFFFFFFF) ^ ((0xFFFFFFFF + 3) & 0xFFFFFFFF)
    assert g.eval_expr("-a", dict(a=1), 32) == 0xFFFFFFFF
    assert g.eval_expr("~a & 15", dict(a=5), 32) == 10
    assert g.eval_expr("3 * (1 << lat_sel)", dict(lat_sel=3)) == 24
    # Conditional: binds loosest, so the shift needs no parentheses.
    wrap6 = "1 << lat_sel if lat_sel <= 5 else 1"
    assert [g.eval_expr(wrap6, dict(lat_sel=v)) for v in range(8)] == [1, 2, 4, 8, 16, 32, 1, 1]
    for op, want in (("<", 1), ("<=", 1), (">", 0), (">=", 0), ("==", 0), ("!=", 1)):
        assert g.eval_expr(f"1 if a {op} b else 0", dict(a=1, b=2)) == want, op
    # With xlen, values wrap first, so comparisons are unsigned: -1 is 2^32 - 1.
    assert g.eval_expr("1 if -a > b else 0", dict(a=1, b=5), 32) == 1
    assert g.expr_names("t", "x if y < 3 else z << w") == {"x", "y", "z", "w"}
    # bitlen(): bits needed to write the value, 0 for 0; the function is not a name.
    varlat = "bitlen(b) if b != 0 else 1"
    assert g.expr_names("t", varlat) == {"b"}
    assert [g.eval_expr(varlat, dict(b=v)) for v in (0, 1, 2, 3, 4, 255, 256, 0xFFFFFFFF)] == \
        [1, 1, 2, 2, 3, 8, 9, 32]
    assert g.eval_expr("bitlen(-a)", dict(a=1), 32) == 32      # wrapped first: 2^32 - 1
    assert g.eval_expr("bitlen(a << 40)", dict(a=1), 64) == 41
    # With xlen, a shift by xlen or more gives 0, as in SystemVerilog (decision 19);
    # unbounded, a shift by more than 64 is an error.
    assert g.eval_expr("a << 31", dict(a=3), 32) == 0x80000000
    assert g.eval_expr("a << 40", dict(a=5), 32) == 0
    assert g.eval_expr("a >> 33", dict(a=0xFFFFFFFF), 32) == 0
    assert g.eval_expr("a << b", dict(a=1, b=100), 64) == 0
    assert g.eval_expr("a << 64", dict(a=1)) == 1 << 64
    try:
        g.eval_expr("a << 65", dict(a=1))
    except g.CfgError:
        pass
    else:
        raise AssertionError("an unbounded shift by 65 was accepted")
    # Latency is register arithmetic at XLEN, like the reference.
    lat = {"latency": "bitlen(~b)"}
    assert (g.eval_latency(lat, dict(b=0), 32), g.eval_latency(lat, dict(b=0), 64)) == (32, 64)


def _toolchain():
    riscv = os.environ.get("RISCV")
    if not riscv:
        raise Skip("RISCV is not set")
    gcc = sorted(glob.glob(os.path.join(riscv, "bin", "riscv*-gcc")))
    objcopy = sorted(glob.glob(os.path.join(riscv, "bin", "riscv*-objcopy")))
    if not gcc or not objcopy:
        raise Skip(f"no riscv*-gcc / riscv*-objcopy under {riscv}/bin")
    return gcc[0], objcopy[0]


def assemble(lines, header="cvxif_macros.h", incdir=MACROS_DIR):
    """Assemble instruction lines after #include of header, found in incdir (by
    default cvxif_macros.h, which includes the generated cvxif_cdfg_macros.h);
    return the words."""
    gcc, objcopy = _toolchain()
    with tempfile.TemporaryDirectory() as d:
        src, obj, binf = (os.path.join(d, n) for n in ("t.S", "t.o", "t.bin"))
        with open(src, "w", encoding="utf-8") as f:
            f.write(f'#include "{header}"\n.text\n' + "\n".join(lines) + "\n")
        subprocess.run([gcc, "-march=rv32im", "-mabi=ilp32", "-c", "-I", incdir, src,
                        "-o", obj], check=True, capture_output=True, text=True)
        subprocess.run([objcopy, "-O", "binary", "-j", ".text", obj, binf], check=True)
        with open(binf, "rb") as f:
            data = f.read()
    assert len(data) == 4 * len(lines), (len(data), len(lines))
    return [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]


def _matches(table, word):
    hits = []
    for c in table["cdfgs"]:
        if word & c["mask"] == c["instr"]:
            hits.append((c["name"], "class"))
        if c["alias"] and word & c["alias"][1] == c["alias"][0]:
            hits.append((c["name"], "alias"))
    return hits


def _param_cases(c):
    for vals in itertools.product(*[p["values"] for p in c["params"]]):
        yield dict(zip([p["name"] for p in c["params"]], vals))


def _check_word(c, word, pvals, kind, table):
    assert _matches(table, word) == [(c["name"], kind)], \
        (c["name"], kind, hex(word), _matches(table, word))
    packed = sum(v << p["lsb"] for p, v in zip(c["params"], pvals.values()))
    assert (word >> 25) & c["param_mask"] == packed, (c["name"], hex(word), pvals)
    regs = {op["reg"] for op in c["operands"]}
    assert (word >> 7) & 31 == (TEST_REGS["rd"] if c["writeback"] else 0)
    assert (word >> 15) & 31 == (TEST_REGS["rs1"] if "rs1" in regs else 0), hex(word)
    if "rs2" in regs:
        assert (word >> 20) & 31 == TEST_REGS["rs2"], hex(word)
    if "rs3" in regs:
        assert (word >> 27) & 31 == TEST_REGS["rs3"], hex(word)


def test_insn_templates_assemble():
    """Each .insn template assembles to the class encoding of its CDFG, with the
    registers and parameters in the documented fields."""
    table = g.validate(raw_table())
    lines, expect = [], []
    for c in table["cdfgs"]:
        for pvals in _param_cases(c):
            line = g.insn_template(c, table["class"])
            for name, val in {**pvals, **{k: f"x{v}" for k, v in TEST_REGS.items()}}.items():
                line = re.sub(rf"\b{name}\b", str(val), line)
            lines.append(line)
            expect.append((c, pvals))
    for word, (c, pvals) in zip(assemble(lines), expect):
        _check_word(c, word, pvals, "class", table)
    return f"{len(lines)} class-encoded instructions"


def test_legacy_macros_assemble():
    """The Phase-1 macros (cvxif_macros.h: mnemonic rd, operands..., params...)
    assemble to the legacy alias recorded in the table."""
    table = g.validate(raw_table())
    lines, expect = [], []
    for c in table["cdfgs"]:
        if not c["alias"]:
            continue
        for pvals in _param_cases(c):
            args = [f"x{TEST_REGS['rd']}"] + [f"x{TEST_REGS[op['reg']]}" for op in c["operands"]]
            lines.append(f"{c['mnemonic']} " + ", ".join(args + [str(v) for v in pvals.values()]))
            expect.append((c, pvals))
    for word, (c, pvals) in zip(assemble(lines), expect):
        _check_word(c, word, pvals, "alias", table)
    return f"{len(lines)} legacy-encoded instructions"


def test_class_macros_assemble():
    """Every CDFG has a class-encoded macro (<mnemonic>_cls, same arguments as the
    legacy macro; generated into cvxif_cdfg_macros.h, which cvxif_macros.h
    includes) that assembles to its class encoding, with the registers and
    parameters in the documented fields."""
    table = g.validate(raw_table())
    lines, expect = [], []
    for c in table["cdfgs"]:
        for pvals in _param_cases(c):
            args = [f"x{TEST_REGS['rd']}"] + [f"x{TEST_REGS[op['reg']]}" for op in c["operands"]]
            lines.append(f"{c['mnemonic']}_cls " + ", ".join(args + [str(v) for v in pvals.values()]))
            expect.append((c, pvals))
    for word, (c, pvals) in zip(assemble(lines), expect):
        _check_word(c, word, pvals, "class", table)
    return f"{len(lines)} class-encoded instructions"


def _data_dependent(c):
    """True if the CDFG's latency names an operand, so it depends on the data."""
    return bool(g.expr_names("latency", c["latency"]) & {op["name"] for op in c["operands"]})


def _latency_params(c):
    """The parameters the CDFG's latency expression names, in table order."""
    used = g.expr_names("latency", c["latency"])
    return [p for p in c["params"] if p["name"] in used]


def _param_env(c, field, where):
    """The CDFG's parameters, read from the parameter field as the engine passes it
    to the provider (column lat of the CSVs, lat= of the ACCEPT line): each from its
    own bits. The field must hold legal values and nothing outside the parameters."""
    env = {p["name"]: (field >> p["lsb"]) & ((1 << p["width"]) - 1) for p in c["params"]}
    assert field == sum(env[p["name"]] << p["lsb"] for p in c["params"]), \
        f"{where}: parameter field {field:#x} has bits outside {c['name']}'s parameters"
    for p in c["params"]:
        assert env[p["name"]] in p["values"], \
            f"{where}: {c['name']}.{p['name']} = {env[p['name']]} is not a legal value"
    return env


def _check_latency_csvs(table, files):
    """Every engine_lat in the latency CSVs (per-job rows "op,lat,engine_lat,..." and
    aggregated comment rows "# op,lat,mean_engine_lat,n") of a CDFG whose latency
    depends on parameters alone equals the table's latency for the parameters in
    its lat column, and every combination of the values of the parameters the
    latency names was measured. Returns (rows, measured points)."""
    by_trace = {c["name"].upper(): c for c in table["cdfgs"] if not _data_dependent(c)}
    rows, seen = 0, set()
    for path in files:
        with open(path, newline="", encoding="utf-8") as f:
            for n, row in enumerate(csv.reader(line.lstrip("# ") for line in f), 1):
                if len(row) < 3 or row[0] not in by_trace:
                    continue
                c = by_trace[row[0]]
                env = _param_env(c, int(row[1]), f"{os.path.basename(path)} line {n}")
                got = g.eval_latency(c, env, 32)
                assert got == float(row[2]), (path, row, got)
                rows += 1
                seen.add((c["name"], tuple(env[p["name"]] for p in _latency_params(c))))
    for c in by_trace.values():
        lp = _latency_params(c)
        if not lp:
            continue
        missing = [v for v in itertools.product(*[p["values"] for p in lp])
                   if (c["name"], v) not in seen]
        assert not missing, (f"{c['name']}: no measurement for "
                             f"({', '.join(p['name'] for p in lp)}) = {missing}")
    return rows, len(seen)


def test_latency_matches_measured_csv():
    """The latency expressions reproduce every engine_lat measured through the core.

    Only CDFGs whose latency depends on parameters alone: the CSVs carry the
    parameter field (column lat), not the operands. Each parameter is read from
    its bits, and every combination of the values of the parameters the latency
    names must have been measured (_check_latency_csvs; test_packed_params runs it
    on CDFGs with two parameters)."""
    table = g.validate(raw_table())
    files = sorted(glob.glob(os.path.join(RESULTS_DIR, "*latency.csv")))
    if not files:
        raise Skip(f"no latency CSVs in {RESULTS_DIR}")
    rows, points = _check_latency_csvs(table, files)
    assert rows, f"no measurements found in {files}"
    return f"{rows} measured rows, {points} (cdfg, lat_sel) points"


# A CDFG whose latency names an operand needs a directed full-core test whose
# VEC* lines give each job's operands: name -> (test source, events CSV).
DATA_DEPENDENT_TESTS = {
    "varmul": (os.path.join(REPO, "verif", "tests", "custom", "cv_xif", "cvxif_cdfg_varmul.S"),
               "varmul_events.csv"),
}
# "    VEC_DEPA  81, 0x00000321, 0x00f00f00, 0xef1eef00": macro, case, operands..., result
_VEC_RE = re.compile(r"^\s*VEC\w*\s+(\d+)((?:\s*,\s*[^,\s]+)+)\s*$")


def _vec_lines(path, nops, insn):
    """(case, operands, result) of every VEC* line of a directed test, in order.
    Fails if the instruction macro insn is used anywhere but inside a .macro."""
    out, in_macro = [], False
    with open(path, encoding="utf-8") as f:
        for line in f:
            s = line.split("#")[0].strip()
            if s.startswith(".macro"):
                in_macro = True
            elif s.startswith(".endm"):
                in_macro = False
            elif not in_macro:
                assert s.split()[:1] != [insn], \
                    f"{os.path.basename(path)}: {insn} outside a VEC* macro: {line!r}"
                m = _VEC_RE.match(s)
                if m:
                    vals = [int(x, 0) & 0xFFFFFFFF for x in m.group(2).split(",")[1:]]
                    out.append((int(m.group(1)), vals[:nops], vals[nops]))
    return out


def _check_data_dependent(c, src, events):
    """Every job of the data-dependent CDFG c in the events CSV took the table's
    latency for its operands (from the directed test src) and parameters (from the
    ACCEPT row's lat column), and the test's expected results match the table's
    reference. Returns the measured latencies, in program order."""
    csv_name = os.path.basename(events)
    trace = c["name"].upper()
    ops, order, done, field = {}, [], {}, {}   # job_seq -> op; c's job_seqs; -> engine_lat; -> lat
    with open(events, newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            seq = int(row["job_seq"])
            if row["event"] == "ACCEPT":
                ops[seq] = row["op"]
                if row["op"] == trace:
                    order.append(seq)
                    field[seq] = int(row["lat"])
            elif row["event"] == "DONE":
                assert seq in ops, f"{csv_name}: DONE without ACCEPT: {row}"
                done[seq] = int(row["engine_lat"])
    assert set(done) == set(ops), f"{csv_name}: jobs without a DONE: {sorted(set(ops) - set(done))}"
    lats = [done[q] for q in order]
    vecs = _vec_lines(src, len(c["operands"]), c["mnemonic"] + "_cls")
    assert len(order) == len(lats) == len(vecs), \
        f"{c['name']}: {len(order)} accepts, {len(lats)} done, {len(vecs)} VEC lines"
    names = [op["name"] for op in c["operands"]]
    for (case, vals, result), lat, q in zip(vecs, lats, order):
        env = dict(zip(names, vals))
        env.update(_param_env(c, field[q], f"{csv_name} job_seq {q}"))
        ref = g.eval_expr(c["reference"], env, xlen=32)
        assert result == ref, (c["name"], case, [hex(v) for v in vals], hex(result), hex(ref))
        want = g.eval_latency(c, env, 32)
        assert lat == want, (c["name"], case, [hex(v) for v in vals], lat, want)
    return lats


def test_data_dependent_latency_matches_measured_csv():
    """Every job of a CDFG whose latency names an operand took the table's latency
    for its operands and parameters, and the directed test's expected results match
    the table's reference.

    The CSVs carry no operands, so they come from the directed test: each job is
    issued by one VEC* line, in program order, so the i-th job of the CDFG in the
    events CSV belongs to the i-th line. Its parameters come from the ACCEPT row's
    lat column. A DONE row carries no op; it names its job by job_seq (since
    Phase-2 step 10b; before, the core's reused transaction ids forced matching
    each DONE to the oldest open ACCEPT of its id)."""
    table = g.validate(raw_table())
    dd = [c for c in table["cdfgs"] if _data_dependent(c)]
    if not dd:
        raise Skip("no CDFG has a data-dependent latency")
    missing = [c["name"] for c in dd if c["name"] not in DATA_DEPENDENT_TESTS]
    assert not missing, f"no directed test with VEC lines for {missing}"
    summary = []
    for c in dd:
        src, csv_name = DATA_DEPENDENT_TESTS[c["name"]]
        events = os.path.join(RESULTS_DIR, csv_name)
        if not os.path.exists(events):
            raise Skip(f"no {csv_name} in {RESULTS_DIR}")
        lats = _check_data_dependent(c, src, events)
        summary.append(f"{c['name']}: {len(lats)} jobs, latencies {min(lats)}..{max(lats)}"
                       f" ({len(set(lats))} distinct)")
    return "; ".join(summary)


# Expressions over a, b, c for test_ref_pkg_matches_eval, beyond the table's: every
# operator, wrap-around, unary minus and not, shifts at the register boundary,
# bitlen() at 0 and all-ones, every comparison, constants above 2^64.
SYNTHETIC = [
    "a + b", "a - b", "a * b", "a & b", "a | b", "a ^ b", "a << b", "a >> b",
    "-a", "~a", "~a & 15", "-(a - b)", "(-a) >> 1", "(a + b) >> 1", "(a * b) >> 3",
    "a << 0", "a << 31", "a << 32", "a << 33", "a << 63", "a << 64",
    "a >> 0", "a >> 31", "a >> 32", "a >> 33", "a >> 63", "a >> 64", "1 << a",
    "bitlen(a)", "bitlen(0)", "bitlen(~0)", "bitlen(-a)", "bitlen(a << 40)", "bitlen(a - b)",
    "a if b < c else c", "a if b <= c else c", "a if b > c else c", "a if b >= c else c",
    "a if b == c else c", "a if b != c else c", "1 if -a > b else 0",
    "((a * b) + c) ^ (a + c)", "18446744073709551617 + a", "0xFFFFFFFFFFFFFFFF * a",
    "bitlen(b) if b != 0 else 1", "3 * (1 << (a & 3)) + bitlen(c >> 7)",
]


def _verilator():
    for cand in (os.environ.get("VERILATOR"),
                 os.path.join(REPO, "tools", "verilator-v5.008", "bin", "verilator"),
                 shutil.which("verilator")):
        if cand and os.access(cand, os.X_OK):
            return cand
    raise Skip("verilator not found")


def _bl_draw(rng, xlen):
    """A value whose bit length is uniform over 0..xlen."""
    bl = rng.randint(0, xlen)
    return 0 if bl == 0 else rng.getrandbits(bl - 1) | (1 << (bl - 1))


def _table_vectors(table, rng, n_draws=500):
    """Reference-check vectors for every CDFG of table, at XLEN 32 and 64: every
    legal parameter value with corner operands (0, 1, all-ones, top bit) on the
    registers it reads (random noise on the others), n_draws draws whose bit length
    is uniform, and (XLEN 32) the legal parameter values themselves. Each vector is
    (kind, idx, a, b, c, param, xlen, expected); kind 0 result, 1 latency,
    3 parameter value (a = k), 4 number of parameter values."""
    vecs = []
    for xlen in (32, 64):
        mask = (1 << xlen) - 1
        corners = (0, 1, mask, 1 << (xlen - 1))
        for idx, c in enumerate(table["cdfgs"]):
            pvs = g.param_values(c)
            slots = [g.REGS.index(op["reg"]) for op in c["operands"]]

            def add(ops, pv):
                env = {op["name"]: ops[s] for op, s in zip(c["operands"], slots)}
                env.update({p["name"]: (pv >> p["lsb"]) & ((1 << p["width"]) - 1)
                            for p in c["params"]})
                ref = g.eval_expr(c["reference"], env, xlen) if c["reference"] else 0
                vecs.append((0, idx, *ops, pv, xlen, ref))
                vecs.append((1, idx, *ops, pv, xlen, g.eval_latency(c, env, xlen)))

            for pv in pvs:
                for combo in itertools.product(corners, repeat=len(slots)):
                    ops = [rng.getrandbits(xlen) for _ in range(3)]   # unread slots: noise
                    for s, v in zip(slots, combo):
                        ops[s] = v
                    add(ops, pv)
            for _ in range(n_draws):
                ops = [_bl_draw(rng, xlen) for _ in range(3)]
                add(ops, rng.choice(pvs))
            if xlen == 32:
                vecs.append((4, idx, 0, 0, 0, 0, xlen, len(pvs)))
                vecs.extend((3, idx, k, 0, 0, 0, xlen, v) for k, v in enumerate(pvs))
    return vecs


def _synthetic_vectors(rng):
    """Vectors (kind 2, idx = position in SYNTHETIC) for the SYNTHETIC expressions."""
    vecs = []
    for xlen in (32, 64):
        mask = (1 << xlen) - 1
        pool = [0, 1, 2, 3, 5, 7, 31, 32, 33, 63, 64, 65, 100, mask, mask - 1, 1 << (xlen - 1)]
        for k, e in enumerate(SYNTHETIC):
            for a in pool:
                for b in pool:
                    c_ = rng.choice(pool + [rng.getrandbits(xlen)])
                    vecs.append((2, k, a, b, c_, 0, xlen,
                                 g.eval_expr(e, dict(a=a, b=b, c=c_), xlen)))
            for _ in range(40):
                a, b, c_ = (_bl_draw(rng, xlen) for _ in range(3))
                vecs.append((2, k, a, b, c_, 0, xlen, g.eval_expr(e, dict(a=a, b=b, c=c_), xlen)))
    return vecs


def _sv_ref_check(table, vecs, cfg_pkg=None):
    """Build and run, in Verilator, a testbench that evaluates every vector with
    the reference package rendered from table (and SYNTHETIC through sv_expr).
    cfg_pkg: the text of the cdfg_cfg_pkg to compile with it (default: the
    committed file). Returns the MISMATCH lines (empty when all agree)."""
    vl = _verilator()
    names = {"a": "a", "b": "b", "c": "c"}
    syn = ["package ref_syn_pkg;", "  import cdfg_ref_pkg::*;",
           "  function automatic logic [63:0] syn(input int unsigned k,",
           "      input logic [63:0] a, b, c, input int unsigned xlen);", "    case (k)"]
    syn += [f"      {k}: return {g.sv_expr(e, names)};  // {e}" for k, e in enumerate(SYNTHETIC)]
    syn += ["      default: return '0;", "    endcase", "  endfunction", "endpackage", ""]
    with tempfile.TemporaryDirectory() as d:
        mem = os.path.join(d, "vectors.hex")
        with open(mem, "w", encoding="utf-8") as f:
            for v in vecs:
                f.write("".join(f"{x & g.M64:016x}\n" for x in v))
        cfg = os.path.join(REPO, "core", "cvxif_example", "include", "cdfg_cfg_pkg.sv")
        if cfg_pkg is not None:
            cfg = os.path.join(d, "cdfg_cfg_pkg.sv")
            with open(cfg, "w", encoding="utf-8") as f:
                f.write(cfg_pkg)
        with open(os.path.join(d, "cdfg_ref_pkg.sv"), "w", encoding="utf-8") as f:
            f.write(g.render_ref(table))
        with open(os.path.join(d, "ref_syn_pkg.sv"), "w", encoding="utf-8") as f:
            f.write("\n".join(syn))
        with open(os.path.join(d, "ref_check_tb.sv"), "w", encoding="utf-8") as f:
            f.write(f"""module ref_check_tb;
  import cdfg_ref_pkg::*;
  import ref_syn_pkg::*;
  localparam int unsigned N = {len(vecs)};
  logic [63:0] mem [0:8*N-1];
  logic [63:0] kind, idx, a, b, c, prm, xl, want, got;
  int unsigned nfail;
  initial begin
    nfail = 0;
    $readmemh("{mem}", mem);
    for (int unsigned i = 0; i < N; i++) begin
      kind = mem[8*i];   idx = mem[8*i+1]; a  = mem[8*i+2]; b    = mem[8*i+3];
      c    = mem[8*i+4]; prm = mem[8*i+5]; xl = mem[8*i+6]; want = mem[8*i+7];
      case (kind)
        0: got = cdfg_ref_result(int'(idx), a, b, c, cdfg_cfg_pkg::cdfg_param_t'(prm), int'(xl));
        1: got = cdfg_ref_latency(int'(idx), a, b, c, cdfg_cfg_pkg::cdfg_param_t'(prm), int'(xl));
        2: got = syn(int'(idx), a, b, c, int'(xl));
        3: got = 64'(cdfg_param_val(int'(idx), int'(a)));
        default: got = 64'(cdfg_nb_param_vals(int'(idx)));
      endcase
      if (got !== want) begin
        nfail++;
        if (nfail <= 10)
          $display("REF MISMATCH vector %0d kind %0d idx %0d a=%h b=%h c=%h param=%h xlen=%0d: got %h want %h",
                   i, kind, idx, a, b, c, prm, xl, got, want);
      end
    end
    $display("REF CHECK %0d vectors, %0d mismatches", N, nfail);
    $finish;
  end
endmodule
""")
        obj = os.path.join(d, "obj")
        build = subprocess.run(
            [vl, "--binary", "-j", "4", "-Mdir", obj, "--top-module", "ref_check_tb", cfg,
             os.path.join(d, "cdfg_ref_pkg.sv"), os.path.join(d, "ref_syn_pkg.sv"),
             os.path.join(d, "ref_check_tb.sv"), "-Wno-fatal", "-Wno-WIDTH", "-Wno-UNUSED",
             "-Wno-DECLFILENAME", "-CFLAGS", "-O0"],
            capture_output=True, text=True)
        assert build.returncode == 0, "Verilator build failed:\n" + build.stderr[-3000:]
        run = subprocess.run([os.path.join(obj, "Vref_check_tb")], capture_output=True, text=True)
        out = run.stdout + run.stderr
    m = re.search(r"REF CHECK (\d+) vectors, (\d+) mismatches", out)
    assert m and int(m.group(1)) == len(vecs), "the reference check did not finish:\n" + out[-2000:]
    return [] if m.group(2) == "0" else [l for l in out.splitlines() if "MISMATCH" in l]


def test_ref_pkg_matches_eval():
    """The generated testbench reference package (cdfg_ref_pkg.sv) computes what
    eval_expr() computes, at XLEN 32 and 64: every table CDFG for every legal
    parameter value with corner operands (0, 1, all-ones, top bit) and 500
    draws whose bit length is uniform, the legal parameter values themselves,
    and SYNTHETIC through the same translator. Built and run in Verilator."""
    table = g.validate(raw_table())
    rng = random.Random(11)
    vecs = _table_vectors(table, rng)
    n_table = len(vecs)
    vecs += _synthetic_vectors(rng)
    bad = _sv_ref_check(table, vecs)
    assert not bad, "the reference package disagrees with eval_expr:\n" + "\n".join(bad)
    return (f"{len(vecs)} vectors at XLEN 32 and 64: {n_table} for the table, "
            f"{len(vecs) - n_table} for {len(SYNTHETIC)} synthetic expressions")


def _host_cc():
    for cand in (os.environ.get("CC"), shutil.which("cc"), shutil.which("gcc")):
        if cand and shutil.which(cand):
            return shutil.which(cand)
    raise Skip("no host C compiler (cc)")


def _c_ref_check(table, vecs):
    """Compile the C reference header rendered from table (and SYNTHETIC through
    c_expr) with the host compiler at CDFG_XLEN 32 and 64, evaluate every vector
    of its XLEN, and return the MISMATCH lines (empty when all agree)."""
    cc = _host_cc()
    names = {"a": "a", "b": "b", "c": "c"}
    syn = ["static inline cdfg_reg_t syn(unsigned k, cdfg_reg_t a, cdfg_reg_t b, cdfg_reg_t c) {",
           "    (void)a; (void)b; (void)c;", "    switch (k) {"]
    syn += [f"    case {k}: return {g.c_expr(e, names)};  /* {e} */" for k, e in enumerate(SYNTHETIC)]
    syn += ["    default: return 0;", "    }", "}", ""]
    driver = r"""#include <stdio.h>
#include "cvxif_cdfg_ref.h"
#include "syn.h"
int main(int argc, char **argv) {
    unsigned long long v[8], got;
    long n = 0, nfail = 0;
    FILE *f = fopen(argv[argc - 1], "r");
    if (!f) return 2;
    while (fscanf(f, "%llx %llx %llx %llx %llx %llx %llx %llx",
                  &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &v[6], &v[7]) == 8) {
        if (v[6] != CDFG_XLEN) continue;
        n++;
        switch (v[0]) {
        case 0: got = cdfg_ref_result((unsigned)v[1], (cdfg_reg_t)v[2], (cdfg_reg_t)v[3],
                                      (cdfg_reg_t)v[4], (unsigned)v[5]); break;
        case 1: got = cdfg_ref_latency((unsigned)v[1], (cdfg_reg_t)v[2], (cdfg_reg_t)v[3],
                                       (cdfg_reg_t)v[4], (unsigned)v[5]); break;
        case 2: got = syn((unsigned)v[1], (cdfg_reg_t)v[2], (cdfg_reg_t)v[3], (cdfg_reg_t)v[4]);
                break;
        case 3: got = cdfg_param_val((unsigned)v[1], (unsigned)v[2]); break;
        default: got = cdfg_nb_param_vals((unsigned)v[1]); break;
        }
        if (got != v[7] && ++nfail <= 10)
            printf("C MISMATCH xlen %d kind %llu idx %llu a=%llx b=%llx c=%llx param=%llx: "
                   "got %llx want %llx\n", CDFG_XLEN, v[0], v[1], v[2], v[3], v[4], v[5], got, v[7]);
    }
    printf("C REF CHECK %ld vectors, %ld mismatches\n", n, nfail);
    return 0;
}
"""
    bad, total = [], 0
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "cvxif_cdfg_ref.h"), "w", encoding="utf-8") as f:
            f.write(g.render_c_ref(table))
        with open(os.path.join(d, "syn.h"), "w", encoding="utf-8") as f:
            f.write("\n".join(syn))
        with open(os.path.join(d, "drv.c"), "w", encoding="utf-8") as f:
            f.write(driver)
        mem = os.path.join(d, "vectors.txt")
        with open(mem, "w", encoding="utf-8") as f:
            for v in vecs:
                f.write(" ".join(f"{x & g.M64:x}" for x in v) + "\n")
        for xlen in (32, 64):
            exe = os.path.join(d, f"drv{xlen}")
            build = subprocess.run([cc, "-std=c99", "-O1", "-Wall", "-Wextra", "-Werror",
                                    f"-DCDFG_XLEN={xlen}", "-I", d, os.path.join(d, "drv.c"),
                                    "-o", exe], capture_output=True, text=True)
            assert build.returncode == 0, f"host build (XLEN {xlen}) failed:\n" + build.stderr[-3000:]
            out = subprocess.run([exe, mem], capture_output=True, text=True).stdout
            m = re.search(r"C REF CHECK (\d+) vectors, (\d+) mismatches", out)
            assert m, f"the C reference check (XLEN {xlen}) did not finish:\n" + out[-2000:]
            total += int(m.group(1))
            bad += [l for l in out.splitlines() if "MISMATCH" in l]
    assert total == len(vecs), (total, len(vecs))
    return bad


def _c_exec_check(table):
    """cdfg_exec() of the C header rendered from table: every inline .insn line
    (one per CDFG and legal parameter value) is in the header and assembles to
    the class encoding with the parameter value in its field and the registers
    in theirs; and the header compiles for RV32 and RV64 with the RISC-V
    compiler, warnings as errors. Returns the number of encodings checked."""
    text = g.render_c_ref(table)
    gcc, _ = _toolchain()
    lines, expect = [], []
    for c in table["cdfgs"]:
        read = [op["reg"] for op in c["operands"]]
        regs = (["rd"] if c["writeback"] else []) + read
        cases = list(_param_cases(c))
        insns = g.c_exec_insns(c, table["class"])
        assert len(insns) == len(cases), (c["name"], len(insns), len(cases))
        for pvals, line in zip(cases, insns):
            assert f'__asm__ volatile("{line}"' in text, line
            for i, r in reversed(list(enumerate(regs))):   # %10 before %1
                line = line.replace(f"%{i}", f"x{TEST_REGS[r]}")
            lines.append(line)
            expect.append((c, pvals))
    for word, (c, pvals) in zip(assemble(lines), expect):
        _check_word(c, word, pvals, "class", table)
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "cvxif_cdfg_ref.h"), "w", encoding="utf-8") as f:
            f.write(text)
        with open(os.path.join(d, "t.c"), "w", encoding="utf-8") as f:
            f.write('#include "cvxif_cdfg_ref.h"\n'
                    "cdfg_reg_t f(unsigned i, unsigned k, cdfg_reg_t a, cdfg_reg_t b, cdfg_reg_t c);\n"
                    "cdfg_reg_t f(unsigned i, unsigned k, cdfg_reg_t a, cdfg_reg_t b, cdfg_reg_t c) {\n"
                    "    return cdfg_exec(i, k, a, b, c) ^ cdfg_ref_result(i, a, b, c, k)\n"
                    "         ^ cdfg_ref_latency(i, a, b, c, k);\n}\n")
        for march, mabi in (("rv32imac_zicsr", "ilp32"), ("rv64imac_zicsr", "lp64")):
            r = subprocess.run([gcc, "-std=c99", "-O0", "-Wall", "-Wextra", "-Werror", "-c",
                                f"-march={march}", f"-mabi={mabi}", "-I", d,
                                os.path.join(d, "t.c"), "-o", os.path.join(d, "t.o")],
                               capture_output=True, text=True)
            assert r.returncode == 0, f"{march}: the C header does not compile:\n" + r.stderr[-3000:]
    return len(lines)


def test_c_ref_matches_eval():
    """The generated C reference header (cvxif_cdfg_ref.h) computes what eval_expr()
    computes, at CDFG_XLEN 32 and 64 (host compiler): the vectors of
    test_ref_pkg_matches_eval, SYNTHETIC included (through c_expr). Its
    cdfg_exec() issues every CDFG with every legal parameter value in the class
    encoding, and the header compiles for RV32 and RV64."""
    table = g.validate(raw_table())
    rng = random.Random(11)
    vecs = _table_vectors(table, rng)
    n_table = len(vecs)
    vecs += _synthetic_vectors(rng)
    bad = _c_ref_check(table, vecs)
    assert not bad, "the C reference disagrees with eval_expr:\n" + "\n".join(bad)
    n_exec = _c_exec_check(table)
    return (f"{len(vecs)} vectors at XLEN 32 and 64: {n_table} for the table, "
            f"{len(vecs) - n_table} for {len(SYNTHETIC)} synthetic expressions; "
            f"{n_exec} cdfg_exec encodings")


SYNTHETIC_PACKED = ("extra", "extra3")   # the CDFGs _packed_table adds


def _packed_table(raw=None):
    """A table (the committed one by default) plus two CDFGs whose parameters sit
    above bit 0 of the parameter field, on its two lowest free ids (_make_room):
    extra, two operands, a 2-bit and a 3-bit parameter (lsb 0 and 2; the 3-bit
    one with a sparse value list); extra3, three operands, two 1-bit parameters
    in funct2 (lsb 0 and 1)."""
    raw = raw_table() if raw is None else raw
    id3 = _make_room(raw, 2)[1]
    _extra(raw, params=[{"name": "sh", "width": 2},
                        {"name": "md", "width": 3, "values": [0, 1, 5, 7]}],
           reference="(a << sh) ^ (b + md)", latency="1 + md + (sh << 1)")
    raw["cdfgs"].append(
        {"id": id3, "name": "extra3", "mnemonic": "cus_extra3", "provider": "cdfg_prov_extra3",
         "operands": [{"reg": "rs1", "name": "a"}, {"reg": "rs2", "name": "b"},
                      {"reg": "rs3", "name": "c"}],
         "params": [{"name": "u", "width": 1}, {"name": "v", "width": 1}],
         "result": {"writeback": True, "status_width": 0},
         "reference": "(a ^ b) + c * (u + (v << 1))", "latency": "2 + v"})
    return g.validate(raw)


def _rejects(fn, *args, want=None):
    """fn(*args) must fail with an AssertionError (whose text holds want)."""
    try:
        fn(*args)
    except AssertionError as exc:
        assert want is None or want in str(exc), f"{fn.__name__}: wrong failure: {exc}"
        return
    raise AssertionError(f"{fn.__name__} accepted an input it must reject ({want or args[-1]})")


def _packed_latency_csvs(table, d):
    """The latency checks on the synthetic CDFGs with two parameters (extra,
    extra3; whatever the committed table holds): synthetic measurements written
    into d. Returns (rows, points, data-dependent jobs)."""
    two = [c for c in table["cdfgs"] if c["name"] in SYNTHETIC_PACKED]
    assert [c["name"] for c in two] == ["extra", "extra3"], [c["name"] for c in two]
    sub = {"class": table["class"], "cdfgs": two}
    head = "op,lat,engine_lat,queue_wait,end_to_end,n,cdfg_id,job_seq\n"

    def write(name, rows):
        path = os.path.join(d, name)
        with open(path, "w", encoding="utf-8") as f:
            f.write(head + "".join(f"{op},{field},{lat},1,3,1,{cid},{q}\n"
                                   for q, (op, field, lat, cid) in enumerate(rows)))
        return path

    rows = []
    for c in two:
        for pvals in _param_cases(c):
            field = sum(pvals[p["name"]] << p["lsb"] for p in c["params"])
            rows.append((c["name"].upper(), field, int(g.eval_latency(c, pvals, 32)), c["id"]))
    n_rows, points = _check_latency_csvs(sub, [write("good.csv", rows)])
    assert (n_rows, points) == (20, 18), (n_rows, points)   # extra: 4 x 4; extra3: 4 rows, v alone
    ex = next(c for c in two if c["name"] == "extra")
    xid = ex["id"]
    sh1md5 = 1 + (5 << 2)
    _rejects(_check_latency_csvs, sub,
             [write("drop.csv", [r for r in rows if r[:2] != ("EXTRA", sh1md5)])],
             want="no measurement for (sh, md) = [(1, 5)]")
    _rejects(_check_latency_csvs, sub, [write("lat.csv", [
        (op, f, lat + ((op, f) == ("EXTRA", sh1md5)), cid) for op, f, lat, cid in rows])])
    _rejects(_check_latency_csvs, sub, [write("illegal.csv", rows + [("EXTRA", 2 << 2, 3, xid)])],
             want="extra.md = 2 is not a legal value")
    _rejects(_check_latency_csvs, sub, [write("stray.csv", rows + [("EXTRA", 1 << 5, 1, xid)])],
             want="has bits outside extra's parameters")
    # Read as one value (the check before step 14.0), the field gives other latencies.
    assert any(g.eval_latency(ex, {p["name"]: f for p in ex["params"]}, 32) != lat
               for op, f, lat, _ in rows if op == "EXTRA")

    # A data-dependent CDFG with two parameters: VEC lines give the operands, the
    # ACCEPT rows' lat column the parameters.
    raw = raw_table()
    _extra(raw, name="ddp", mnemonic="cus_ddp",
           params=[{"name": "s", "width": 1}, {"name": "k", "width": 2}],
           reference="(a * b) << s", latency="1 + bitlen(b) + k")
    c = by_name(g.validate(raw), "ddp")
    assert _data_dependent(c) and [p["lsb"] for p in c["params"]] == [0, 1], c["params"]
    src, events = os.path.join(d, "ddp.S"), os.path.join(d, "ddp_events.csv")
    vec, ev, q, cyc = [], ["event,cycle,hartid,id,rd,op,lat,engine_lat,cdfg_id,job_seq",
                           "ACCEPT,10,0,1,10,DELAY,3,,1,0", "DONE,18,0,1,,,,8,1,0"], 1, 20
    for a, b in ((3, 5), (0x1234, 0), (0xFFFFFFFF, 0x80000000)):
        for pvals in _param_cases(c):
            env = dict(a=a, b=b, **pvals)
            field = pvals["s"] | (pvals["k"] << 1)
            vec.append(f"    VEC_DD {q}, {a:#x}, {b:#x}, {g.eval_expr(c['reference'], env, xlen=32):#x}")
            lat = int(g.eval_latency(c, env, 32))
            ev += [f"ACCEPT,{cyc},0,{q % 8},11,DDP,{field},,{c['id']},{q}",
                   f"DONE,{cyc + lat},0,{q % 8},,,,{lat},{c['id']},{q}"]
            q, cyc = q + 1, cyc + 100
    with open(src, "w", encoding="utf-8") as f:
        f.write("\n".join(vec) + "\n")
    with open(events, "w", encoding="utf-8") as f:
        f.write("\n".join(ev) + "\n")
    lats = _check_data_dependent(c, src, events)
    assert len(lats) == 24 and len(set(lats)) > 4, lats
    # Job 3 (s = 0, k = 2, field 4) recorded with k = 3: its measured latency is wrong.
    k3 = (f",DDP,4,,{c['id']},3", f",DDP,6,,{c['id']},3")
    bad = [e.replace(*k3) if e.endswith(k3[0]) else e for e in ev]
    assert sum(a != b for a, b in zip(ev, bad)) == 1, "the k corruption did not apply"
    with open(events, "w", encoding="utf-8") as f:
        f.write("\n".join(bad) + "\n")
    _rejects(_check_data_dependent, c, src, events)
    return n_rows, points, len(lats)


def test_packed_params():
    """Parameters packed above bit 0 of the parameter field, on a synthetic table
    (_packed_table; its two added CDFGs, whatever the committed table holds; also
    built from a full table, where they replace committed entries): the generated macros and
    cdfg_exec() of the C header assemble to the class encoding with every
    parameter in its bits, for every parameter combination, and the generated
    reference package (Verilator) and C header (host compiler) extract each
    parameter as eval_expr() does, at XLEN 32 and 64. The latency checks of the
    measured CSVs read two parameters from the lat column (_packed_latency_csvs),
    with and without a data-dependent latency."""
    table = _packed_table()
    packed = [c["name"] for c in table["cdfgs"]
              if c["name"] in SYNTHETIC_PACKED and any(p["lsb"] for p in c["params"])]
    assert packed == list(SYNTHETIC_PACKED), packed
    full = _packed_table(_full_raw())
    assert len(full["cdfgs"]) == len(_full_raw()["cdfgs"]) and not g.free_ids(full)
    assert [c["name"] for c in full["cdfgs"]][-2:] == list(SYNTHETIC_PACKED)
    lines, expect = [], []
    for c in table["cdfgs"]:
        for pvals in _param_cases(c):
            args = [f"x{TEST_REGS['rd']}"] + [f"x{TEST_REGS[op['reg']]}" for op in c["operands"]]
            lines.append(f"{c['mnemonic']}_cls " + ", ".join(args + [str(v) for v in pvals.values()]))
            expect.append((c, pvals))
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "cvxif_cdfg_macros.h"), "w", encoding="utf-8") as f:
            f.write(g.render_macros(table))
        words = assemble(lines, "cvxif_cdfg_macros.h", d)
    for word, (c, pvals) in zip(words, expect):
        _check_word(c, word, pvals, "class", table)
    vecs = _table_vectors(table, random.Random(13), n_draws=100)
    bad = _sv_ref_check(table, vecs, g.render_sv(table))
    assert not bad, "the reference package disagrees with eval_expr:\n" + "\n".join(bad)
    bad = _c_ref_check(table, vecs)
    assert not bad, "the C reference disagrees with eval_expr:\n" + "\n".join(bad)
    n_exec = _c_exec_check(table)
    with tempfile.TemporaryDirectory() as d:
        n_rows, points, n_dd = _packed_latency_csvs(table, d)
    with tempfile.TemporaryDirectory() as d:
        assert _packed_latency_csvs(full, d) == (n_rows, points, n_dd)
    return (f"{len(lines)} macro instructions, {n_exec} cdfg_exec encodings, "
            f"{len(vecs)} reference vectors (SV and C), CDFGs {', '.join(packed)}; "
            f"latency checks: {n_rows} CSV rows ({points} points), {n_dd} data-dependent jobs")


TESTS = [test_table_values, test_generated_file_is_current, test_provider_bank,
         test_provider_files, test_negative_cases, test_mutations_are_valid_and_distinct,
         test_expressions, test_insn_templates_assemble, test_legacy_macros_assemble,
         test_class_macros_assemble, test_latency_matches_measured_csv,
         test_data_dependent_latency_matches_measured_csv, test_ref_pkg_matches_eval,
         test_c_ref_matches_eval, test_packed_params]


def main(argv):
    if argv[:1] == ["--list-mutations"]:
        for name, (rule, _, _) in MUTATIONS.items():
            print(name, rule)
        return 0
    if argv[:1] == ["--emit-mutation"] and len(argv) == 3:
        emit_mutation(argv[1], argv[2])
        return 0
    require = argv == ["--require-toolchain"]
    if argv and not require:
        print(__doc__)
        return 2
    failed = skipped = 0
    for test in TESTS:
        try:
            note = test()
            print(f"  ok    {test.__name__}" + (f"  ({note})" if note else ""))
        except Skip as exc:
            skipped += 1
            print(f"  SKIP  {test.__name__}: {exc}")
        except subprocess.CalledProcessError as exc:
            failed += 1
            print(f"  FAIL  {test.__name__}: {exc}\n{exc.stderr}")
        except AssertionError as exc:
            failed += 1
            print(f"  FAIL  {test.__name__}: {exc}")
        except Exception as exc:  # noqa: BLE001 -- a crash fails this test only
            failed += 1
            where = traceback.extract_tb(exc.__traceback__)[-1]
            print(f"  FAIL  {test.__name__}: {type(exc).__name__}: {exc} "
                  f"(at {os.path.basename(where.filename)}:{where.lineno})")
    if skipped and require:
        failed += skipped
        print("  skipped tests count as failures with --require-toolchain")
    print(f"[gen_cdfg_cfg test] {len(TESTS) - failed - (0 if require else skipped)} passed, "
          f"{failed} failed, {0 if require else skipped} skipped")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
