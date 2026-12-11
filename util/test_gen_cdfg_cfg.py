#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
"""Tests for util/gen_cdfg_cfg.py and config/cdfg/cdfg_table.yaml.

    python3 util/test_gen_cdfg_cfg.py                      # run the tests
    python3 util/test_gen_cdfg_cfg.py --require-toolchain  # assembler tests may not skip
    python3 util/test_gen_cdfg_cfg.py --list-mutations
    python3 util/test_gen_cdfg_cfg.py --emit-mutation NAME OUT.sv

The tests cover: the committed table and its derived encodings; the generated
package and provider bank (current, one instance per CDFG on its own index, every
provider file present); the validator (one negative case per rule); the
assembler round trip of every .insn template
and of the legacy and class-encoded (<mnemonic>_cls) macros in cvxif_macros.h; and
the latency expressions against the measured latency CSVs (CDFGs whose latency
depends on an operand are checked against their own test's vectors instead).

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
import re
import subprocess
import sys
import tempfile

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
def _extra(raw, **changes):
    """Append a valid 2-operand CDFG (id 4, free in the committed table), then
    apply changes to it."""
    c = {"id": 4, "name": "extra", "mnemonic": "cus_extra", "provider": "cdfg_prov_extra",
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
    return f"{len(insts)} provider instances"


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
    for desc, mutate, want in NEGATIVE:
        raw = raw_table()
        mutate(raw)
        try:
            g.validate(raw)
        except g.CfgError as exc:
            assert want in str(exc), f"{desc}: expected {want!r} in error, got: {exc}"
        else:
            raise AssertionError(f"{desc}: the validator accepted it")
    return f"{len(NEGATIVE)} invalid tables rejected"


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


def _toolchain():
    riscv = os.environ.get("RISCV")
    if not riscv:
        raise Skip("RISCV is not set")
    gcc = sorted(glob.glob(os.path.join(riscv, "bin", "riscv*-gcc")))
    objcopy = sorted(glob.glob(os.path.join(riscv, "bin", "riscv*-objcopy")))
    if not gcc or not objcopy:
        raise Skip(f"no riscv*-gcc / riscv*-objcopy under {riscv}/bin")
    return gcc[0], objcopy[0]


def assemble(lines):
    """Assemble instruction lines (with cvxif_macros.h available); return the words."""
    gcc, objcopy = _toolchain()
    with tempfile.TemporaryDirectory() as d:
        src, obj, binf = (os.path.join(d, n) for n in ("t.S", "t.o", "t.bin"))
        with open(src, "w", encoding="utf-8") as f:
            f.write('#include "cvxif_macros.h"\n.text\n' + "\n".join(lines) + "\n")
        subprocess.run([gcc, "-march=rv32im", "-mabi=ilp32", "-c", "-I", MACROS_DIR, src,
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
    """Every CDFG has a class-encoded macro in cvxif_macros.h (<mnemonic>_cls, same
    arguments as the legacy macro) that assembles to its class encoding, with the
    registers and parameters in the documented fields."""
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


def test_latency_matches_measured_csv():
    """The latency expressions reproduce every engine_lat measured in Phase 1.

    Only CDFGs whose latency depends on parameters alone: the CSVs carry the
    parameter field (column lat), not the operands."""
    table = g.validate(raw_table())
    by_trace = {c["name"].upper(): c for c in table["cdfgs"] if not _data_dependent(c)}
    files = sorted(glob.glob(os.path.join(RESULTS_DIR, "*latency.csv")))
    if not files:
        raise Skip(f"no latency CSVs in {RESULTS_DIR}")
    rows, seen = 0, set()
    for path in files:
        with open(path, newline="", encoding="utf-8") as f:
            # Per-job rows "op,lat,engine_lat,..." and aggregated comment rows
            # "# op,lat,mean_engine_lat,n" carry the same three leading columns.
            for row in csv.reader(line.lstrip("# ") for line in f):
                if len(row) < 3 or row[0] not in by_trace:
                    continue
                c = by_trace[row[0]]
                assert len(c["params"]) <= 1, c["name"]
                env = {p["name"]: int(row[1]) for p in c["params"]}
                got = g.eval_expr(c["latency"], env)
                assert got == float(row[2]), (path, row, got)
                rows += 1
                seen.add((c["name"], int(row[1])))
    assert rows, f"no measurements found in {files}"
    for c in by_trace.values():
        if not c["params"]:
            continue
        missing = [v for v in c["params"][0]["values"] if (c["name"], v) not in seen]
        assert not missing, f"{c['name']}: no measurement for lat_sel {missing}"
    return f"{rows} measured rows, {len(seen)} (cdfg, lat_sel) points"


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


def test_data_dependent_latency_matches_measured_csv():
    """Every job of a CDFG whose latency names an operand took the table's latency
    for its operands, and the directed test's expected results match the table's
    reference.

    The CSVs carry no operands, so they come from the directed test: each job is
    issued by one VEC* line, in program order, so the i-th job of the CDFG in the
    events CSV belongs to the i-th line. A DONE row carries no op; it names its job
    by job_seq (since Phase-2 step 10b; before, the core's reused transaction ids
    forced matching each DONE to the oldest open ACCEPT of its id)."""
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
        trace = c["name"].upper()
        ops, order, done = {}, [], {}   # job_seq -> op; this CDFG's job_seqs; job_seq -> engine_lat
        with open(events, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                seq = int(row["job_seq"])
                if row["event"] == "ACCEPT":
                    ops[seq] = row["op"]
                    if row["op"] == trace:
                        order.append(seq)
                elif row["event"] == "DONE":
                    assert seq in ops, f"{csv_name}: DONE without ACCEPT: {row}"
                    done[seq] = int(row["engine_lat"])
        assert set(done) == set(ops), f"{csv_name}: jobs without a DONE: {sorted(set(ops) - set(done))}"
        n_accept = len(order)
        lats = [done[q] for q in order]
        vecs = _vec_lines(src, len(c["operands"]), c["mnemonic"] + "_cls")
        assert n_accept == len(lats) == len(vecs), \
            f"{c['name']}: {n_accept} accepts, {len(lats)} done, {len(vecs)} VEC lines"
        names = [op["name"] for op in c["operands"]]
        for (case, ops, result), lat in zip(vecs, lats):
            env = dict(zip(names, ops))
            ref = g.eval_expr(c["reference"], env, xlen=32)
            assert result == ref, (c["name"], case, [hex(v) for v in ops], hex(result), hex(ref))
            want = g.eval_expr(c["latency"], env, xlen=32)
            assert lat == want, (c["name"], case, [hex(v) for v in ops], lat, want)
        summary.append(f"{c['name']}: {len(lats)} jobs, latencies {min(lats)}..{max(lats)}"
                       f" ({len(set(lats))} distinct)")
    return "; ".join(summary)


TESTS = [test_table_values, test_generated_file_is_current, test_provider_bank,
         test_provider_files, test_negative_cases, test_mutations_are_valid_and_distinct,
         test_expressions, test_insn_templates_assemble, test_legacy_macros_assemble,
         test_class_macros_assemble, test_latency_matches_measured_csv,
         test_data_dependent_latency_matches_measured_csv]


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
    if skipped and require:
        failed += skipped
        print("  skipped tests count as failures with --require-toolchain")
    print(f"[gen_cdfg_cfg test] {len(TESTS) - failed - (0 if require else skipped)} passed, "
          f"{failed} failed, {0 if require else skipped} skipped")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
