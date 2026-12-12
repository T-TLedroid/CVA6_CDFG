#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
"""Generate the AutoISA Direct-CI CDFG configuration package and provider bank.

Reads config/cdfg/cdfg_table.yaml (the source of truth, see the comments there
for the schema), validates it, checks that every provider it names exists in
core/cvxif_example/, and writes
  core/cvxif_example/include/cdfg_cfg_pkg.sv     (table, decoder, trace names)
  core/cvxif_example/cdfg_prov_bank.sv           (one provider instance per CDFG)
  verif/tb/cvxif_cdfg/cdfg_ref_pkg.sv            (testbench only: the reference and
                                                  latency expressions as functions)
  verif/tests/custom/cv_xif/cvxif_cdfg_macros.h  (tests: the <mnemonic>_cls assembler
                                                  macros and the ids no CDFG uses)
  verif/tests/custom/cv_xif/cvxif_cdfg_ref.h     (tests: the reference and latency in
                                                  C, and cdfg_exec() to issue a CDFG)

    python3 util/gen_cdfg_cfg.py            # (re)generate
    python3 util/gen_cdfg_cfg.py --check    # exit 1 if a committed file is stale
    python3 util/gen_cdfg_cfg.py --list     # print the table and .insn templates

The generated files are committed, so building the RTL never needs Python.
"""

import argparse
import ast
import difflib
import itertools
import os
import re
import sys
import textwrap

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_YAML = os.path.join(REPO, "config", "cdfg", "cdfg_table.yaml")
DEFAULT_SV = os.path.join(REPO, "core", "cvxif_example", "include", "cdfg_cfg_pkg.sv")
DEFAULT_BANK = os.path.join(REPO, "core", "cvxif_example", "cdfg_prov_bank.sv")
DEFAULT_REF = os.path.join(REPO, "verif", "tb", "cvxif_cdfg", "cdfg_ref_pkg.sv")
DEFAULT_MACROS = os.path.join(REPO, "verif", "tests", "custom", "cv_xif", "cvxif_cdfg_macros.h")
DEFAULT_C_REF = os.path.join(REPO, "verif", "tests", "custom", "cv_xif", "cvxif_cdfg_ref.h")
PROVIDER_DIR = os.path.join(REPO, "core", "cvxif_example")

SCHEMA_VERSION = 1
XLENS_FOR_CHECKS = (32, 64)   # the validator evaluates the expressions at both
# A latency outside 1..MAX_LATENCY at a sampled point is rejected. Latency is
# register arithmetic (modulo 2^XLEN, like the reference), so a negative value
# wraps to a large one; the bound catches it.
MAX_LATENCY = 65535
M64 = (1 << 64) - 1

# The CVA6 decoder routes instr[31:27] to the CV-X-IF rs3 port only for these
# opcodes (core/decoder.sv, imm_select); any other opcode gets the rd field.
R4_OPCODES = {"MADD": 0b1000011, "MSUB": 0b1000111, "NMSUB": 0b1001011, "NMADD": 0b1001111}

ID_FIELD = (14, 12)      # funct3
PARAM_FIELD = (31, 25)   # funct7 (funct2 = [26:25] when rs3 is an operand)
PARAM_BITS_WITH_RS3 = 2
REGS = ("rs1", "rs2", "rs3")
RESERVED_NAMES = ("rd",) + REGS
OPCODE_MASK = 0x7F

IDENT_LOWER = re.compile(r"^[a-z][a-z0-9_]*$")
IDENT_UPPER = re.compile(r"^[A-Z][A-Z0-9_]*$")
IDENT_SV = re.compile(r"^[A-Za-z_][A-Za-z0-9_$]*$")


class CfgError(Exception):
    """The configuration table is invalid."""


# --------------------------------------------------------------------------
# Small helpers
# --------------------------------------------------------------------------
def _keys(where, node, required, optional=()):
    if not isinstance(node, dict):
        raise CfgError(f"{where}: expected a mapping, got {type(node).__name__}")
    missing = [k for k in required if k not in node]
    if missing:
        raise CfgError(f"{where}: missing key(s) {', '.join(missing)}")
    unknown = [k for k in node if k not in required and k not in optional]
    if unknown:
        raise CfgError(f"{where}: unknown key(s) {', '.join(map(str, unknown))}")


def _int(where, value, lo=None, hi=None):
    if isinstance(value, bool) or not isinstance(value, int):
        raise CfgError(f"{where}: expected an integer, got {value!r}")
    if lo is not None and value < lo or hi is not None and value > hi:
        raise CfgError(f"{where}: {value} is outside {lo}..{hi}")
    return value


def _bits32(where, text):
    if not isinstance(text, str):
        raise CfgError(f"{where}: expected a string of 32 bits (quote it), got {text!r}")
    bits = text.replace("_", "")
    if len(bits) != 32 or set(bits) - {"0", "1"}:
        raise CfgError(f"{where}: expected 32 binary digits, got {text!r}")
    return int(bits, 2)


def fmt32(value):
    """32-bit pattern in the grouping used by cvxif_instr_pkg.sv."""
    b = f"{value:032b}"
    return "32'b" + "_".join((b[0:5], b[5:7], b[7:12], b[12:17], b[17:18], b[18:20], b[20:25],
                              b[25:32]))


def patterns_overlap(a, b):
    """True if some instruction matches both (instr, mask) patterns."""
    return (a[0] ^ b[0]) & a[1] & b[1] == 0


_BINOPS = {
    ast.Add: lambda a, b: a + b, ast.Sub: lambda a, b: a - b, ast.Mult: lambda a, b: a * b,
    ast.BitAnd: lambda a, b: a & b, ast.BitOr: lambda a, b: a | b,
    ast.BitXor: lambda a, b: a ^ b, ast.LShift: lambda a, b: a << b,
    ast.RShift: lambda a, b: a >> b,
}
_UNOPS = {ast.USub: lambda a: -a, ast.Invert: lambda a: ~a}


def _bitlen(v):
    if v < 0:
        raise CfgError(f"bitlen() of a negative value ({v})")
    return v.bit_length()


# Functions an expression may call, each with one positional argument.
# bitlen(x): the number of bits needed to write x, 0 for 0 (Python's
# int.bit_length; C: x ? XLEN - clz(x) : 0; SystemVerilog: $clog2(x + 1)).
_FUNCS = {"bitlen": _bitlen}
_CMPOPS = {
    ast.Lt: lambda a, b: a < b, ast.LtE: lambda a, b: a <= b,
    ast.Gt: lambda a, b: a > b, ast.GtE: lambda a, b: a >= b,
    ast.Eq: lambda a, b: a == b, ast.NotEq: lambda a, b: a != b,
}


def expr_names(where, text):
    """Parse an expression and return the names it uses.

    Allowed: integer constants, names, + - * & | ^ << >>, unary - ~, the
    function bitlen(x) (the number of bits needed to write x; 0 for 0), and the
    conditional `x if a <cmp> b else y` whose condition is exactly one
    comparison (< <= > >= == !=). A comparison is not allowed anywhere else, so
    every expression has an integer value and maps directly onto C and
    SystemVerilog (`cond ? x : y`)."""
    if not isinstance(text, str) or not text.strip():
        raise CfgError(f"{where}: expected a non-empty expression string")
    try:
        tree = ast.parse(text, mode="eval")
    except SyntaxError as exc:
        raise CfgError(f"{where}: cannot parse {text!r}: {exc.msg}") from None
    names = set()

    def check(node):
        if isinstance(node, ast.Expression):
            check(node.body)
        elif isinstance(node, ast.Name):
            names.add(node.id)
        elif isinstance(node, ast.Constant):
            if isinstance(node.value, bool) or not isinstance(node.value, int):
                raise CfgError(f"{where}: only integer constants are allowed in {text!r}")
        elif isinstance(node, ast.BinOp):
            if type(node.op) not in _BINOPS:
                raise CfgError(f"{where}: operator not allowed in {text!r}")
            check(node.left)
            check(node.right)
        elif isinstance(node, ast.UnaryOp):
            if type(node.op) not in _UNOPS:
                raise CfgError(f"{where}: operator not allowed in {text!r}")
            check(node.operand)
        elif isinstance(node, ast.IfExp):
            cond = node.test
            if not (isinstance(cond, ast.Compare) and len(cond.ops) == 1
                    and type(cond.ops[0]) in _CMPOPS):
                raise CfgError(f"{where}: the condition of a conditional must be one comparison"
                               f" (< <= > >= == !=) in {text!r}")
            check(cond.left)
            check(cond.comparators[0])
            check(node.body)
            check(node.orelse)
        elif isinstance(node, ast.Call):
            if not (isinstance(node.func, ast.Name) and node.func.id in _FUNCS):
                raise CfgError(f"{where}: only {', '.join(f + '()' for f in sorted(_FUNCS))}"
                               f" may be called in {text!r}")
            if len(node.args) != 1 or node.keywords:
                raise CfgError(f"{where}: {node.func.id}() takes exactly one positional"
                               f" argument in {text!r}")
            check(node.args[0])
        elif isinstance(node, ast.Compare):
            raise CfgError(f"{where}: a comparison is only allowed as the condition of"
                           f" 'x if a < b else y' in {text!r}")
        else:
            raise CfgError(f"{where}: {type(node).__name__} is not allowed in {text!r}")

    check(tree)
    return names


def eval_expr(text, env, xlen=None):
    """Evaluate a validated expression. With xlen, every intermediate value is
    reduced modulo 2**xlen (register arithmetic), so comparisons are unsigned,
    and a shift by xlen or more gives 0 (as in SystemVerilog). Without xlen,
    integers are unbounded and a shift by more than 64 is an error."""
    wrap = (lambda v: v & ((1 << xlen) - 1)) if xlen else (lambda v: v)

    def ev(node):
        if isinstance(node, ast.Expression):
            return ev(node.body)
        if isinstance(node, ast.Constant):
            return wrap(node.value)
        if isinstance(node, ast.Name):
            return wrap(env[node.id])
        if isinstance(node, ast.UnaryOp):
            return wrap(_UNOPS[type(node.op)](ev(node.operand)))
        if isinstance(node, ast.Call):   # one argument, a known function: expr_names()
            return wrap(_FUNCS[node.func.id](ev(node.args[0])))
        if isinstance(node, ast.IfExp):
            cond = node.test   # one comparison, enforced by expr_names()
            taken = _CMPOPS[type(cond.ops[0])](ev(cond.left), ev(cond.comparators[0]))
            return ev(node.body) if taken else ev(node.orelse)
        lhs, rhs = ev(node.left), ev(node.right)
        if isinstance(node.op, (ast.LShift, ast.RShift)):
            if xlen and rhs >= xlen:
                return 0          # lhs < 2**xlen: every bit leaves the register
            if rhs > 64:
                raise CfgError(f"shift by {rhs} in {text!r}")
        return wrap(_BINOPS[type(node.op)](lhs, rhs))

    return ev(ast.parse(text, mode="eval"))


def eval_latency(c, env, xlen):
    """A CDFG's latency for one job: register arithmetic at xlen, like the
    reference (Phase-2 decision 19)."""
    return eval_expr(c["latency"], env, xlen)


def sv_expr(text, names):
    """SystemVerilog for a validated expression, computing exactly what
    eval_expr(text, env, xlen) computes: every value is a logic [63:0] reduced
    modulo 2**xlen by cdfg_w() (xlen 1..64, a variable in scope), comparisons
    are unsigned, and a shift by xlen or more gives 0. names maps each name to
    an SV expression of type logic [63:0]."""
    def tr(node):
        if isinstance(node, ast.Expression):
            return tr(node.body)
        if isinstance(node, ast.Constant):
            return f"cdfg_w(64'h{node.value & M64:x}, xlen)"
        if isinstance(node, ast.Name):
            return f"cdfg_w({names[node.id]}, xlen)"
        if isinstance(node, ast.UnaryOp):
            op = {ast.USub: "-", ast.Invert: "~"}[type(node.op)]
            return f"cdfg_w({op}{tr(node.operand)}, xlen)"
        if isinstance(node, ast.Call):   # bitlen(), the only function
            return f"cdfg_w(cdfg_{node.func.id}({tr(node.args[0])}), xlen)"
        if isinstance(node, ast.IfExp):
            cond = node.test
            op = {ast.Lt: "<", ast.LtE: "<=", ast.Gt: ">", ast.GtE: ">=", ast.Eq: "==",
                  ast.NotEq: "!="}[type(cond.ops[0])]
            return (f"(({tr(cond.left)} {op} {tr(cond.comparators[0])}) ? {tr(node.body)}"
                    f" : {tr(node.orelse)})")
        op = {ast.Add: "+", ast.Sub: "-", ast.Mult: "*", ast.BitAnd: "&", ast.BitOr: "|",
              ast.BitXor: "^", ast.LShift: "<<", ast.RShift: ">>"}[type(node.op)]
        return f"cdfg_w({tr(node.left)} {op} {tr(node.right)}, xlen)"

    return tr(ast.parse(text, mode="eval"))


def c_expr(text, names):
    """C for a validated expression, computing exactly what eval_expr(text, env,
    CDFG_XLEN) computes: every value is a cdfg_reg_t (uint32_t or uint64_t, so the
    arithmetic is modulo 2**CDFG_XLEN), cast after every operation, comparisons
    are unsigned, and a shift by CDFG_XLEN or more gives 0 (cdfg_shl / cdfg_shr;
    C leaves such a shift undefined). names maps each name to a C expression of
    type cdfg_reg_t."""
    def tr(node):
        if isinstance(node, ast.Expression):
            return tr(node.body)
        if isinstance(node, ast.Constant):
            return f"((cdfg_reg_t)0x{node.value & M64:x}ULL)"
        if isinstance(node, ast.Name):
            return names[node.id]
        if isinstance(node, ast.UnaryOp):
            op = {ast.USub: "-", ast.Invert: "~"}[type(node.op)]
            return f"((cdfg_reg_t){op}{tr(node.operand)})"
        if isinstance(node, ast.Call):   # bitlen(), the only function
            return f"cdfg_{node.func.id}({tr(node.args[0])})"
        if isinstance(node, ast.IfExp):
            cond = node.test
            op = {ast.Lt: "<", ast.LtE: "<=", ast.Gt: ">", ast.GtE: ">=", ast.Eq: "==",
                  ast.NotEq: "!="}[type(cond.ops[0])]
            return (f"(({tr(cond.left)} {op} {tr(cond.comparators[0])}) ? {tr(node.body)}"
                    f" : {tr(node.orelse)})")
        if isinstance(node.op, (ast.LShift, ast.RShift)):
            fn = "cdfg_shl" if isinstance(node.op, ast.LShift) else "cdfg_shr"
            return f"{fn}({tr(node.left)}, {tr(node.right)})"
        op = {ast.Add: "+", ast.Sub: "-", ast.Mult: "*", ast.BitAnd: "&", ast.BitOr: "|",
              ast.BitXor: "^"}[type(node.op)]
        return f"((cdfg_reg_t)({tr(node.left)} {op} {tr(node.right)}))"

    return tr(ast.parse(text, mode="eval"))


def param_values(c):
    """Every legal parameter-field value of a CDFG (the product of each
    parameter's values, packed LSB-first), in a fixed order; [0] without
    parameters."""
    return [sum(v << p["lsb"] for p, v in zip(c["params"], vals))
            for vals in itertools.product(*[p["values"] for p in c["params"]])]


# --------------------------------------------------------------------------
# Validation: raw YAML -> normalized table
# --------------------------------------------------------------------------
def _validate_class(raw):
    _keys("class", raw, ("name", "opcode", "id_field", "param_field"), ("reserved_ids",))
    if not isinstance(raw["name"], str) or not IDENT_UPPER.match(raw["name"]):
        raise CfgError(f"class.name: {raw['name']!r} must be an UPPER_CASE identifier")
    if raw["opcode"] not in R4_OPCODES:
        raise CfgError(
            f"class.opcode: {raw['opcode']!r} is not one of {', '.join(R4_OPCODES)}. The CVA6 "
            "decoder only delivers rs3 from instr[31:27] for these opcodes")
    for key, want in (("id_field", ID_FIELD), ("param_field", PARAM_FIELD)):
        _keys(f"class.{key}", raw[key], ("msb", "lsb"))
        got = (raw[key]["msb"], raw[key]["lsb"])
        if got != want:
            raise CfgError(f"class.{key}: schema version {SCHEMA_VERSION} only supports "
                           f"[{want[0]}:{want[1]}], got [{got[0]}:{got[1]}]")
    id_width = ID_FIELD[0] - ID_FIELD[1] + 1
    reserved = raw.get("reserved_ids", [])
    if not isinstance(reserved, list):
        raise CfgError("class.reserved_ids: expected a list")
    for r in reserved:
        _int("class.reserved_ids", r, 0, (1 << id_width) - 1)
    return {
        "name": raw["name"],
        "opcode_name": raw["opcode"],
        "opcode": R4_OPCODES[raw["opcode"]],
        "id_width": id_width,
        "param_width": PARAM_FIELD[0] - PARAM_FIELD[1] + 1,
        "reserved_ids": sorted(set(reserved)),
    }


def _validate_cdfg(where, raw, cls):
    _keys(where, raw,
          ("id", "name", "mnemonic", "provider", "operands", "params", "result", "latency"),
          ("description", "reference", "legacy_alias"))
    c = {}
    c["id"] = _int(f"{where}.id", raw["id"], 0, (1 << cls["id_width"]) - 1)
    if c["id"] in cls["reserved_ids"]:
        raise CfgError(f"{where}.id: {c['id']} is reserved (class.reserved_ids)")
    for key, rx, what in (("name", IDENT_LOWER, "a lower_snake_case identifier"),
                          ("mnemonic", IDENT_LOWER, "a lower_snake_case identifier"),
                          ("provider", IDENT_SV, "a SystemVerilog identifier")):
        if not isinstance(raw[key], str) or not rx.match(raw[key]):
            raise CfgError(f"{where}.{key}: {raw[key]!r} must be {what}")
        c[key] = raw[key]
    c["description"] = " ".join(str(raw.get("description", "")).split())

    # ---- operands --------------------------------------------------------
    if not isinstance(raw["operands"], list) or len(raw["operands"]) > len(REGS):
        raise CfgError(f"{where}.operands: expected a list of at most {len(REGS)} entries")
    c["operands"] = []
    for i, op in enumerate(raw["operands"]):
        _keys(f"{where}.operands[{i}]", op, ("reg", "name"))
        if op["reg"] not in REGS:
            raise CfgError(f"{where}.operands[{i}].reg: {op['reg']!r} is not one of "
                           f"{', '.join(REGS)}")
        if not isinstance(op["name"], str) or not IDENT_LOWER.match(op["name"]):
            raise CfgError(f"{where}.operands[{i}].name: {op['name']!r} must be a "
                           "lower_snake_case identifier")
        c["operands"].append({"reg": op["reg"], "name": op["name"]})
    regs = [op["reg"] for op in c["operands"]]
    if regs != sorted(set(regs)):
        raise CfgError(f"{where}.operands: registers must be unique and in rs1, rs2, rs3 "
                       f"order (the provider sees operands_i[0..2] = rs1, rs2, rs3), got {regs}")
    c["register_read"] = sum(1 << REGS.index(r) for r in regs)
    c["uses_rs3"] = "rs3" in regs

    # ---- params ----------------------------------------------------------
    budget = PARAM_BITS_WITH_RS3 if c["uses_rs3"] else cls["param_width"]
    if not isinstance(raw["params"], list):
        raise CfgError(f"{where}.params: expected a list (use [] for none)")
    c["params"], lsb = [], 0
    for i, p in enumerate(raw["params"]):
        _keys(f"{where}.params[{i}]", p, ("name", "width"), ("values",))
        if not isinstance(p["name"], str) or not IDENT_LOWER.match(p["name"]):
            raise CfgError(f"{where}.params[{i}].name: {p['name']!r} must be a "
                           "lower_snake_case identifier")
        width = _int(f"{where}.params[{i}].width", p["width"], 1, cls["param_width"])
        values = p.get("values", list(range(1 << width)))
        if not isinstance(values, list) or not values:
            raise CfgError(f"{where}.params[{i}].values: expected a non-empty list")
        for v in values:
            _int(f"{where}.params[{i}].values", v, 0, (1 << width) - 1)
        if len(set(values)) != len(values):
            raise CfgError(f"{where}.params[{i}].values: duplicate value")
        c["params"].append({"name": p["name"], "width": width, "lsb": lsb, "values": values})
        lsb += width
    c["param_width"] = lsb
    if lsb > budget:
        raise CfgError(
            f"{where}.params: {lsb} parameter bits, but only {budget} are available "
            + ("because rs3 is an operand (instr[26:25])" if c["uses_rs3"] else "(instr[31:25])"))
    c["param_mask"] = (1 << lsb) - 1
    names = [op["name"] for op in c["operands"]] + [p["name"] for p in c["params"]]
    if len(set(names)) != len(names):
        raise CfgError(f"{where}: operand and parameter names must be unique, got {names}")
    for nm in names:
        if nm in RESERVED_NAMES or re.match(r"^x[0-9]+$", nm):
            raise CfgError(f"{where}: {nm!r} is a register name and cannot be used as an "
                           "operand or parameter name")

    # ---- result / expressions --------------------------------------------
    _keys(f"{where}.result", raw["result"], ("writeback", "status_width"))
    if not isinstance(raw["result"]["writeback"], bool):
        raise CfgError(f"{where}.result.writeback: expected true or false")
    c["writeback"] = raw["result"]["writeback"]
    c["status_width"] = _int(f"{where}.result.status_width", raw["result"]["status_width"], 0, 8)
    if c["writeback"] and "reference" not in raw:
        raise CfgError(f"{where}: 'reference' is required when result.writeback is true")
    for key in ("reference", "latency"):
        if key not in raw:
            c[key] = None
            continue
        used = expr_names(f"{where}.{key}", raw[key])
        if used - set(names):
            raise CfgError(f"{where}.{key}: unknown name(s) {', '.join(sorted(used - set(names)))}"
                           f" in {raw[key]!r} (known: {', '.join(names) or 'none'})")
        c[key] = raw[key].strip()
    # Latency must be 1..MAX_LATENCY cycles for every legal parameter combination
    # (operands sampled at a few corner values, at XLEN 32 and 64).
    for xlen in XLENS_FOR_CHECKS:
        full = (1 << xlen) - 1
        for pvals in itertools.product(*[p["values"] for p in c["params"]]):
            for sample in (0, 1, full):
                env = {op["name"]: sample for op in c["operands"]}
                env.update({p["name"]: v for p, v in zip(c["params"], pvals)})
                lat = eval_latency(c, env, xlen)
                if lat < 1:
                    raise CfgError(f"{where}.latency: {c['latency']!r} is below 1 cycle for "
                                   f"{env} at XLEN {xlen}")
                if lat > MAX_LATENCY:
                    raise CfgError(f"{where}.latency: {c['latency']!r} is {lat} cycles for {env}"
                                   f" at XLEN {xlen}, above {MAX_LATENCY} (latency is modulo"
                                   " 2^XLEN, so a negative value wraps to a large one)")
                if c["reference"] is not None:
                    eval_expr(c["reference"], env, xlen)

    # ---- class encoding --------------------------------------------------
    # Parameter-field bits the CDFG does not declare must be zero. When rs3 is
    # an operand, instr[31:27] is the register number and stays don't-care.
    owned = PARAM_BITS_WITH_RS3 if c["uses_rs3"] else cls["param_width"]
    must_be_zero = ((1 << owned) - 1) & ~c["param_mask"]
    c["instr"] = cls["opcode"] | (c["id"] << ID_FIELD[1])
    c["mask"] = OPCODE_MASK | (((1 << cls["id_width"]) - 1) << ID_FIELD[1]) \
        | (must_be_zero << PARAM_FIELD[1])

    # ---- legacy alias ----------------------------------------------------
    c["alias"] = None
    if "legacy_alias" in raw:
        aw = f"{where}.legacy_alias"
        _keys(aw, raw["legacy_alias"], ("instr", "mask"))
        a_instr = _bits32(f"{aw}.instr", raw["legacy_alias"]["instr"])
        a_mask = _bits32(f"{aw}.mask", raw["legacy_alias"]["mask"])
        if a_instr & ~a_mask:
            raise CfgError(f"{aw}: instr has bits set outside mask")
        if a_mask & OPCODE_MASK != OPCODE_MASK:
            raise CfgError(f"{aw}: mask must fix the whole opcode, instr[6:0]")
        # The alias must carry the parameters in the same bits as the class
        # encoding, so one extraction rule (instr[31:25] & param_mask) serves both.
        got = (a_mask >> PARAM_FIELD[1]) & ((1 << owned) - 1)
        if got != must_be_zero:
            raise CfgError(
                f"{aw}: mask[{PARAM_FIELD[1] + owned - 1}:{PARAM_FIELD[1]}] is {got:0{owned}b} but "
                f"the declared parameters require {must_be_zero:0{owned}b} (parameter bits "
                "don't-care, all other bits fixed to 0)")
        if c["uses_rs3"] and (a_mask >> 27) & 0x1F:
            raise CfgError(f"{aw}: mask fixes instr[31:27], which is the rs3 operand")
        for reg, lsb_pos in (("rs1", 15), ("rs2", 20)):
            if reg in regs and (a_mask >> lsb_pos) & 0x1F:
                raise CfgError(f"{aw}: mask fixes the {reg} operand field")
        if c["writeback"] and (a_mask >> 7) & 0x1F:
            raise CfgError(f"{aw}: mask fixes the rd field of a writeback instruction")
        c["alias"] = (a_instr, a_mask)
    return c


def validate(raw):
    """Validate the parsed YAML document and return the normalized table."""
    _keys("top level", raw, ("schema_version", "class", "cdfgs"))
    if raw["schema_version"] != SCHEMA_VERSION:
        raise CfgError(f"schema_version: this generator supports {SCHEMA_VERSION}, "
                       f"got {raw['schema_version']!r}")
    cls = _validate_class(raw["class"])
    if not isinstance(raw["cdfgs"], list) or not raw["cdfgs"]:
        raise CfgError("cdfgs: expected a non-empty list")
    cdfgs = [_validate_cdfg(f"cdfgs[{i}]", c, cls) for i, c in enumerate(raw["cdfgs"])]
    cdfgs.sort(key=lambda c: c["id"])
    for key in ("id", "name", "mnemonic"):
        seen = {}
        for c in cdfgs:
            if c[key] in seen:
                raise CfgError(f"duplicate {key} {c[key]!r} ({seen[c[key]]} and {c['name']})")
            seen[c[key]] = c["name"]
    # No instruction may decode to two CDFGs.
    pats = [(f"{c['name']} (class)", (c["instr"], c["mask"])) for c in cdfgs]
    pats += [(f"{c['name']} (legacy alias)", c["alias"]) for c in cdfgs if c["alias"]]
    for (na, pa), (nb, pb) in itertools.combinations(pats, 2):
        if patterns_overlap(pa, pb):
            raise CfgError(f"encodings of {na} and {nb} overlap")
    return {"class": cls, "cdfgs": cdfgs}


def load(path):
    try:
        import yaml
    except ImportError:
        raise CfgError("PyYAML is not installed (activate the repo venv: "
                       "source .venv/bin/activate)") from None
    with open(path, encoding="utf-8") as f:
        try:
            raw = yaml.safe_load(f)
        except yaml.YAMLError as exc:
            raise CfgError(f"{path}: {exc}") from None
    return validate(raw)


def check_providers(table, provider_dir=PROVIDER_DIR):
    """Every provider named by the table must be a module in <provider>.sv.

    Kept out of validate(): validation is about the table alone, while this
    looks at the RTL tree (the generated bank instantiates these modules)."""
    for c in table["cdfgs"]:
        path = os.path.join(provider_dir, c["provider"] + ".sv")
        rel = os.path.relpath(path, REPO)
        if not os.path.isfile(path):
            raise CfgError(f"{c['name']}.provider: {c['provider']!r} has no file {rel}")
        with open(path, encoding="utf-8") as f:
            text = f.read()
        if not re.search(rf"^\s*module\s+{re.escape(c['provider'])}\b", text, re.M):
            raise CfgError(f"{c['name']}.provider: {rel} does not declare "
                           f"module {c['provider']}")


# --------------------------------------------------------------------------
# Rendering
# --------------------------------------------------------------------------
def _insn(c, cls, reg, param):
    """GNU as .insn line of a CDFG's class encoding; reg(r) is the text of
    register r (rd, rs1, rs2, rs3) where the CDFG uses it, param the text of the
    parameter field."""
    regs = {op["reg"] for op in c["operands"]}
    args = [cls["opcode_name"], f"0x{c['id']:x}", param,
            reg("rd") if c["writeback"] else "x0",
            reg("rs1") if "rs1" in regs else "x0", reg("rs2") if "rs2" in regs else "x0"]
    if c["uses_rs3"]:
        args.append(reg("rs3"))
    return ".insn r " + ", ".join(args)


def insn_template(c, cls, prefix=""):
    """GNU as .insn line that assembles the class encoding of a CDFG. prefix goes
    before every register and parameter name ("\\" for the body of a .macro)."""
    param = " | ".join(f"({prefix}{p['name']} << {p['lsb']})" if p["lsb"] else prefix + p["name"]
                       for p in c["params"]) or "0"
    return _insn(c, cls, lambda r: prefix + r, param)


def c_exec_insns(c, cls):
    """The inline-assembly .insn line of each legal parameter value of a CDFG,
    in param_values() order, for cdfg_exec() in cvxif_cdfg_ref.h: rd is %0 (if
    the CDFG writes it), then the registers it reads in rs1, rs2, rs3 order;
    the parameter field is the value itself (an assembler literal)."""
    read = [op["reg"] for op in c["operands"]]
    num = {r: f"%{i + int(c['writeback'])}" for i, r in enumerate(read)}
    num["rd"] = "%0"
    return [_insn(c, cls, num.get, f"0x{pv:x}") for pv in param_values(c)]


def macro_args(c):
    """Arguments of a CDFG's <mnemonic>_cls macro: rd, the operand registers in
    table order, then the parameters (the order of the legacy macros)."""
    return ["rd"] + [op["reg"] for op in c["operands"]] + [p["name"] for p in c["params"]]


def free_ids(table):
    """Class ids that are neither reserved nor used by a CDFG."""
    cls = table["class"]
    used = {c["id"] for c in table["cdfgs"]}
    return [i for i in range(1 << cls["id_width"]) if i not in used and i not in cls["reserved_ids"]]


def render_sv(table, yaml_rel="config/cdfg/cdfg_table.yaml"):
    cls, cdfgs = table["class"], table["cdfgs"]
    n = len(cdfgs)
    idw, pw = cls["id_width"], cls["param_width"]
    idxw = max(1, (n - 1).bit_length())
    statw = max(1, max(c["status_width"] for c in cdfgs))
    out = []
    w = out.append

    w("// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0")
    w("//")
    w("// GENERATED FILE -- DO NOT EDIT.")
    w(f"// Source : {yaml_rel}")
    w("// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)")
    w("//")
    w("// AutoISA Direct-CI CDFG configuration table (Phase 2). One entry per CDFG the")
    w("// Direct-CI engine can execute; decode, dispatch and tracing are driven by it.")
    w("//")
    w(f"// Class encoding: opcode {cls['opcode_name']} (7'b{cls['opcode']:07b}), cdfg_id = "
      f"instr[{ID_FIELD[0]}:{ID_FIELD[1]}],")
    w(f"// parameters = instr[{PARAM_FIELD[0]}:{PARAM_FIELD[1]}] (only instr[26:25] when rs3 is "
      "an operand).")
    if cls["reserved_ids"]:
        w(f"// Reserved ids: {', '.join(map(str, cls['reserved_ids']))}.")
    w("//")
    w("//   id  name        provider          operands       params")
    for c in cdfgs:
        ops = ",".join(op["reg"] for op in c["operands"]) or "-"
        prm = ",".join(f"{p['name']}[{p['width']}]" for p in c["params"]) or "-"
        w(f"//   {c['id']:<3} {c['name']:<11} {c['provider']:<17} {ops:<14} {prm}")
    w("")
    w("package cdfg_cfg_pkg;")
    w("")
    w(f"  localparam int unsigned CdfgIdWidth = {idw};")
    w(f"  localparam int unsigned CdfgParamWidth = {pw};")
    w(f"  localparam int unsigned CdfgStatusWidth = {statw};")
    w(f"  localparam int unsigned NbCdfg = {n};")
    w(f"  localparam int unsigned CdfgIdxWidth = {idxw};")
    w(f"  localparam logic [6:0] CdfgClassOpcode = 7'b{cls['opcode']:07b};  // "
      f"{cls['opcode_name']}")
    w("")
    w("  typedef logic [CdfgIdWidth-1:0] cdfg_id_t;")
    w("  typedef logic [CdfgIdxWidth-1:0] cdfg_idx_t;")
    w("  typedef logic [CdfgParamWidth-1:0] cdfg_param_t;")
    w("")
    w("  // Stable identity of each CDFG (the value of the instruction's id field).")
    for c in cdfgs:
        w(f"  localparam cdfg_id_t CDFG_ID_{c['name'].upper()} = {idw}'d{c['id']};")
    w("")
    w("  // Position of each CDFG in CdfgCfg (dense; used to index the providers).")
    for i, c in enumerate(cdfgs):
        w(f"  localparam int unsigned CDFG_IDX_{c['name'].upper()} = {i};")
    w("")
    w("  typedef struct packed {")
    w("    cdfg_id_t    id;")
    w("    logic [31:0] instr;          // class encoding: (instr_i & mask) == instr")
    w("    logic [31:0] mask;")
    w("    logic        has_alias;      // a Phase-1 encoding also decodes to this CDFG")
    w("    logic [31:0] alias_instr;")
    w("    logic [31:0] alias_mask;")
    w("    logic [2:0]  register_read;  // {rs3, rs2, rs1}")
    w("    logic        writeback;")
    w("    cdfg_param_t param_mask;     // valid bits of instr[31:25]")
    w("    logic [3:0]  param_width;")
    w("    logic [3:0]  status_width;")
    w("  } cdfg_cfg_t;")
    w("")
    w("  localparam cdfg_cfg_t CdfgCfg[NbCdfg] = '{")
    for i, c in enumerate(cdfgs):
        a_instr, a_mask = c["alias"] if c["alias"] else (0, 0)
        w("      '{")
        w(f"          // [{i}] {c['mnemonic']} -> {c['provider']}")
        for line in textwrap.wrap(c["description"], 84):
            w(f"          //   {line}")
        if c["reference"] is not None:
            w(f"          //   rd      = {c['reference']}")
        w(f"          //   latency = {c['latency']}")
        w(f"          //   {insn_template(c, cls)}")
        w(f"          id: {idw}'d{c['id']},")
        w(f"          instr: {fmt32(c['instr'])},")
        w(f"          mask: {fmt32(c['mask'])},")
        w(f"          has_alias: 1'b{int(bool(c['alias']))},")
        w(f"          alias_instr: {fmt32(a_instr)},")
        w(f"          alias_mask: {fmt32(a_mask)},")
        w(f"          register_read: 3'b{c['register_read']:03b},")
        w(f"          writeback: 1'b{int(c['writeback'])},")
        w(f"          param_mask: {pw}'b{c['param_mask']:0{pw}b},")
        w(f"          param_width: 4'd{c['param_width']},")
        w(f"          status_width: 4'd{c['status_width']}")
        w("      }" + ("," if i != n - 1 else ""))
    w("  };")
    w("")
    w("  typedef struct packed {")
    w("    logic        hit;       // the instruction is one of the configured CDFGs")
    w("    logic        is_alias;  // matched through a Phase-1 legacy encoding")
    w("    cdfg_idx_t   idx;       // index into CdfgCfg")
    w("    cdfg_id_t    id;")
    w("    cdfg_param_t param;     // instr[31:25] & param_mask")
    w("  } cdfg_dec_t;")
    w("")
    w("  // Decode an instruction against the table. Encodings never overlap (checked")
    w("  // by the generator), so at most one entry matches.")
    w("  function automatic cdfg_dec_t cdfg_decode(input logic [31:0] instr);")
    w("    cdfg_dec_t d;")
    w("    d = '0;")
    w("    for (int unsigned i = 0; i < NbCdfg; i++) begin")
    w("      if (((instr & CdfgCfg[i].mask) == CdfgCfg[i].instr) ||")
    w("          (CdfgCfg[i].has_alias &&")
    w("           ((instr & CdfgCfg[i].alias_mask) == CdfgCfg[i].alias_instr))) begin")
    w("        d.hit      = 1'b1;")
    w("        d.is_alias = ((instr & CdfgCfg[i].mask) != CdfgCfg[i].instr);")
    w("        d.idx      = cdfg_idx_t'(i);")
    w("        d.id       = CdfgCfg[i].id;")
    w(f"        d.param    = instr[{PARAM_FIELD[0]}:{PARAM_FIELD[1]}] & CdfgCfg[i].param_mask;")
    w("      end")
    w("    end")
    w("    return d;")
    w("  endfunction")
    w("")
    w("`ifndef SYNTHESIS")
    w("  // Name printed by the event trace (matches the Phase-1 opcode names).")
    w("  function automatic string cdfg_name(input cdfg_id_t id);")
    w("    case (id)")
    for c in cdfgs:
        w(f"      CDFG_ID_{c['name'].upper()}: return \"{c['name'].upper()}\";")
    w("      default: return \"UNKNOWN\";")
    w("    endcase")
    w("  endfunction")
    w("`endif")
    w("")
    w("endpackage")
    return "\n".join(out) + "\n"


def render_bank(table, yaml_rel="config/cdfg/cdfg_table.yaml"):
    """The provider bank: one instance of each CDFG's provider, at its index.

    A package cannot instantiate a module by name, so this part of the dispatcher
    is generated. Every provider has the contract ports, so one template serves
    all of them; which index sees start / ack / abort is decided by the
    hand-written cdfg_dispatch.sv."""
    cdfgs = table["cdfgs"]
    out = []
    w = out.append
    w("// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0")
    w("//")
    w("// GENERATED FILE -- DO NOT EDIT.")
    w(f"// Source : {yaml_rel}")
    w("// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)")
    w("//")
    w("// AutoISA Direct-CI provider bank (Phase 2): one instance of each CDFG's provider,")
    w("// at the CDFG's index in cdfg_cfg_pkg::CdfgCfg. Every provider follows the provider")
    w("// contract (AUTOISA_DIRECT_CI_PROVIDER_CONTRACT.md); the bank only wires the")
    w("// contract signals of index i to provider i. Which index sees start, ack and")
    w("// abort is decided by cdfg_dispatch.sv. Operands and parameters go to all")
    w("// providers; a provider reads them only in its start cycle.")
    w("//")
    w("//   idx  id  name        provider")
    for i, c in enumerate(cdfgs):
        w(f"//   {i:<4} {c['id']:<3} {c['name']:<11} {c['provider']}")
    w("")
    w("module cdfg_prov_bank #(")
    w("  parameter int unsigned XLEN     = 32,")
    w("  parameter int unsigned PARAM_W  = cdfg_cfg_pkg::CdfgParamWidth,")
    w("  parameter int unsigned STATUS_W = cdfg_cfg_pkg::CdfgStatusWidth")
    w(") (")
    w("  input  logic                                          clk_i,")
    w("  input  logic                                          rst_ni,")
    w("  // engine side, one bit / entry per index")
    w("  input  logic [cdfg_cfg_pkg::NbCdfg-1:0]               start_i,")
    w("  input  logic [cdfg_cfg_pkg::NbCdfg-1:0]               abort_i,")
    w("  input  logic [cdfg_cfg_pkg::NbCdfg-1:0]               ack_i,")
    w("  input  logic [2:0][XLEN-1:0]                          operands_i,   // rs1, rs2, rs3")
    w("  input  logic [PARAM_W-1:0]                            params_i,")
    w("  output logic [cdfg_cfg_pkg::NbCdfg-1:0]               idle_o,")
    w("  output logic [cdfg_cfg_pkg::NbCdfg-1:0]               done_o,")
    w("  output logic [cdfg_cfg_pkg::NbCdfg-1:0][XLEN-1:0]     result_o,")
    w("  output logic [cdfg_cfg_pkg::NbCdfg-1:0][STATUS_W-1:0] status_o")
    w(");")
    for i, c in enumerate(cdfgs):
        w("")
        w(f"  // [{i}] {c['name']} (id {c['id']}, {c['mnemonic']})")
        w(f"  {c['provider']} #(")
        w("      .XLEN    (XLEN),")
        w("      .PARAM_W (PARAM_W),")
        w("      .STATUS_W(STATUS_W)")
        w(f"  ) i_{c['name']} (")
        w("      .clk_i     (clk_i),")
        w("      .rst_ni    (rst_ni),")
        w(f"      .start_i   (start_i[{i}]),")
        w(f"      .abort_i   (abort_i[{i}]),")
        w(f"      .ack_i     (ack_i[{i}]),")
        w("      .operands_i(operands_i),")
        w("      .params_i  (params_i),")
        w(f"      .idle_o    (idle_o[{i}]),")
        w(f"      .done_o    (done_o[{i}]),")
        w(f"      .result_o  (result_o[{i}]),")
        w(f"      .status_o  (status_o[{i}])")
        w("  );")
    w("")
    w("endmodule")
    return "\n".join(out) + "\n"


def render_ref(table, yaml_rel="config/cdfg/cdfg_table.yaml"):
    """Testbench package: each CDFG's reference and latency as SystemVerilog
    functions (sv_expr), and its legal parameter-field values (param_values)."""
    cdfgs = table["cdfgs"]
    out = []
    w = out.append

    def names_of(c):
        m = {op["name"]: op["reg"] for op in c["operands"]}
        for p in c["params"]:
            m[p["name"]] = f"64'(param[{p['lsb'] + p['width'] - 1}:{p['lsb']}])"
        return m

    def case_fn(ret, fname, what, key):
        w(f"  function automatic {ret} {fname}(")
        w("      input int unsigned idx, input logic [63:0] rs1, rs2, rs3,")
        w("      input cdfg_cfg_pkg::cdfg_param_t param, input int unsigned xlen);")
        w("    case (idx)")
        for c in cdfgs:
            label = f"cdfg_cfg_pkg::CDFG_IDX_{c['name'].upper()}"
            if c[key] is None:
                w(f"      {label}: return '0;  // {c['name']}: no {what}")
                continue
            w(f"      {label}:  // {c['name']}: {c[key]}")
            w(f"        return {sv_expr(c[key], names_of(c))};")
        w("      default: return '0;")
        w("    endcase")
        w("  endfunction")

    w("// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0")
    w("//")
    w("// GENERATED FILE -- DO NOT EDIT.")
    w(f"// Source : {yaml_rel}")
    w("// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)")
    w("//")
    w("// AutoISA Direct-CI CDFG reference model for testbenches (Phase 2, decision 18):")
    w("// each CDFG's `reference` and `latency` expressions from the table as functions.")
    w("// They compute what the generator's eval_expr() computes, register arithmetic")
    w("// modulo 2^xlen (xlen 1..64; latency too, decision 19); a generator test checks")
    w("// them against it in Verilator. Never part of the core build.")
    w("//")
    w("//   idx  name        reference / latency")
    for i, c in enumerate(cdfgs):
        w(f"//   {i:<4} {c['name']:<11} rd = {c['reference'] if c['reference'] else '-'}")
        w(f"//   {'':<4} {'':<11} latency = {c['latency']}")
    w("")
    w("package cdfg_ref_pkg;")
    w("")
    w("  // x modulo 2^xlen.")
    w("  function automatic logic [63:0] cdfg_w(input logic [63:0] x, input int unsigned xlen);")
    w("    return (xlen >= 64) ? x : (x & ((64'd1 << xlen) - 64'd1));")
    w("  endfunction")
    w("")
    w("  // The number of bits needed to write x, 0 for 0 (the table's bitlen()).")
    w("  function automatic logic [63:0] cdfg_bitlen(input logic [63:0] x);")
    w("    for (int i = 63; i >= 0; i--) if (x[i]) return 64'(i + 1);")
    w("    return 64'd0;")
    w("  endfunction")
    w("")
    w("  // The value a CDFG writes to rd, modulo 2^xlen. rs1..rs3 are the operand")
    w("  // registers, param the parameter field as the engine passes it to the provider.")
    case_fn("logic [63:0]", "cdfg_ref_result", "writeback", "reference")
    w("")
    w("  // Engine cycles from dispatch to done for one job; the same arguments.")
    case_fn("logic [63:0]", "cdfg_ref_latency", "latency", "latency")
    w("")
    w("  // The legal parameter-field values of a CDFG: cdfg_param_val(idx, k) for")
    w("  // k < cdfg_nb_param_vals(idx) (the product of each parameter's values).")
    w("  function automatic int unsigned cdfg_nb_param_vals(input int unsigned idx);")
    w("    case (idx)")
    for c in cdfgs:
        w(f"      cdfg_cfg_pkg::CDFG_IDX_{c['name'].upper()}: return {len(param_values(c))};")
    w("      default: return 0;")
    w("    endcase")
    w("  endfunction")
    w("")
    w("  function automatic cdfg_cfg_pkg::cdfg_param_t cdfg_param_val(input int unsigned idx,")
    w("                                                               input int unsigned k);")
    w("    case (idx)")
    pw = table["class"]["param_width"]
    for c in cdfgs:
        vals = param_values(c)
        w(f"      cdfg_cfg_pkg::CDFG_IDX_{c['name'].upper()}: begin")
        w(f"        cdfg_cfg_pkg::cdfg_param_t v[{len(vals)}];")
        items = [f"{pw}'h{v:x}" for v in vals]
        rows = [items[i:i + 8] for i in range(0, len(items), 8)]
        sep = ",\n" + " " * 14
        w("        v = '{" + sep.join(", ".join(r) for r in rows) + "};")
        w("        return v[k];")
        w("      end")
    w("      default: return '0;")
    w("    endcase")
    w("  endfunction")
    w("")
    w("endpackage")
    return "\n".join(out) + "\n"


def render_macros(table, yaml_rel="config/cdfg/cdfg_table.yaml"):
    """Assembler macros of the class encoding, for the full-core tests (included by
    cvxif_macros.h, so it goes through cpp: comments are // lines only)."""
    cls, cdfgs = table["class"], table["cdfgs"]
    ids = free_ids(table)
    out = []
    w = out.append
    w("// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0")
    w("//")
    w("// GENERATED FILE -- DO NOT EDIT.")
    w(f"// Source : {yaml_rel}")
    w("// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)")
    w("//")
    w("// AutoISA Direct-CI class-encoded CDFG instructions for assembly tests (Phase 2).")
    w("// Included by cvxif_macros.h. One macro per CDFG, <mnemonic>_cls with the")
    w("// arguments rd, the operand registers, the parameters; its .insn line is the")
    w("// template `python3 util/gen_cdfg_cfg.py --list` prints, and")
    w("// util/test_gen_cdfg_cfg.py checks that it assembles to the class encoding:")
    w(f"// opcode {cls['opcode_name']}, the CDFG id in instr[{ID_FIELD[0]}:{ID_FIELD[1]}], the parameters in "
      f"instr[{PARAM_FIELD[0]}:{PARAM_FIELD[1]}]")
    w("// (instr[26:25] when rs3 is an operand). For a CDFG that does not read rs3,")
    w("// instr[31:27] holds parameter bits or zero; the coprocessor reports rs3 as not")
    w("// read, so the core does not wait for that register.")
    w("//")
    w("//   id  macro                arguments")
    for c in cdfgs:
        w(f"//   {c['id']:<3} {c['mnemonic'] + '_cls':<20} {', '.join(macro_args(c))}")
    w("")
    w("#ifndef CVXIF_CDFG_MACROS_H")
    w("#define CVXIF_CDFG_MACROS_H")
    for c in cdfgs:
        w("")
        w(f"// {c['mnemonic']}_cls {', '.join(macro_args(c))} -> CDFG {c['id']} ({c['name']})")
        for line in textwrap.wrap(c["description"], 80):
            w(f"//   {line}")
        if c["reference"] is not None:
            w(f"//   rd      = {c['reference']}")
        w(f"//   latency = {c['latency']}")
        w(f".macro {c['mnemonic']}_cls {', '.join(macro_args(c))}")
        w(f"    {insn_template(c, cls, prefix=chr(92))}")
        w(".endm")
    w("")
    w("// Class ids that no CDFG uses (neither reserved nor in the table): an instruction")
    w("// with one of them is illegal (cvxif_cdfg_class_illegal.S checks each).")
    w(f"#define CDFG_NB_FREE_IDS {len(ids)}")
    w("#define CDFG_FREE_IDS" + ("" if not ids else " " + ", ".join(f"0x{i:x}" for i in ids)))
    w("")
    w("#endif  // CVXIF_CDFG_MACROS_H")
    return "\n".join(out) + "\n"


def render_c_ref(table, yaml_rel="config/cdfg/cdfg_table.yaml"):
    """C header for the full-core tests: each CDFG's reference and latency (c_expr,
    modulo 2^CDFG_XLEN), its legal parameter values, and cdfg_exec(), which issues
    it with one of them (RISC-V only)."""
    cls, cdfgs = table["class"], table["cdfgs"]
    out = []
    w = out.append

    def label(c):
        return f"CDFG_IDX_{c['name'].upper()}"

    def names_of(c):
        m = {op["name"]: op["reg"] for op in c["operands"]}
        for p in c["params"]:
            m[p["name"]] = (f"((cdfg_reg_t)((param >> {p['lsb']}) & "
                            f"0x{(1 << p['width']) - 1:x}u))")
        return m

    def case_fn(fname, what, key):
        w(f"static inline cdfg_reg_t {fname}(unsigned idx, cdfg_reg_t rs1, cdfg_reg_t rs2,")
        w(f"{' ' * (len(fname) + 26)}cdfg_reg_t rs3, unsigned param) {{")
        w("    (void)rs1; (void)rs2; (void)rs3; (void)param;")
        w("    switch (idx) {")
        for c in cdfgs:
            if c[key] is None:
                w(f"    case {label(c)}: return 0;  /* {c['name']}: no {what} */")
                continue
            w(f"    case {label(c)}:  /* {c['name']}: {c[key]} */")
            w(f"        return {c_expr(c[key], names_of(c))};")
        w("    default: return 0;")
        w("    }")
        w("}")

    w("// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0")
    w("//")
    w("// GENERATED FILE -- DO NOT EDIT.")
    w(f"// Source : {yaml_rel}")
    w("// Tool   : util/gen_cdfg_cfg.py   (python3 util/gen_cdfg_cfg.py --check verifies it)")
    w("//")
    w("// AutoISA Direct-CI CDFG reference model in C for the full-core tests (Phase 2,")
    w("// decision 22): the table's `reference` and `latency` expressions as functions,")
    w("// with the API of the testbench package cdfg_ref_pkg.sv (without its xlen")
    w("// argument), and cdfg_exec(), which issues a CDFG through the core. Register")
    w("// arithmetic modulo 2^CDFG_XLEN (default __riscv_xlen), latency too (decision 19);")
    w("// util/test_gen_cdfg_cfg.py compares it with the generator's eval_expr() at XLEN")
    w("// 32 and 64, and the encodings of cdfg_exec() with the table.")
    w("//")
    w("//   idx  name        reference / latency")
    for i, c in enumerate(cdfgs):
        w(f"//   {i:<4} {c['name']:<11} rd = {c['reference'] if c['reference'] else '-'}")
        w(f"//   {'':<4} {'':<11} latency = {c['latency']}")
    w("")
    w("#ifndef CVXIF_CDFG_REF_H")
    w("#define CVXIF_CDFG_REF_H")
    w("")
    w("#include <stdint.h>")
    w("")
    w("#ifndef CDFG_XLEN")
    w("#  ifdef __riscv_xlen")
    w("#    define CDFG_XLEN __riscv_xlen")
    w("#  else")
    w("#    error \"define CDFG_XLEN (32 or 64)\"")
    w("#  endif")
    w("#endif")
    w("#if CDFG_XLEN == 64")
    w("typedef uint64_t cdfg_reg_t;")
    w("#elif CDFG_XLEN == 32")
    w("typedef uint32_t cdfg_reg_t;")
    w("#else")
    w("#  error \"CDFG_XLEN must be 32 or 64\"")
    w("#endif")
    w("")
    w(f"#define CDFG_NB {len(cdfgs)}")
    for i, c in enumerate(cdfgs):
        w(f"#define {label(c)} {i}")
    w("")
    w("// x << s and x >> s, 0 for a shift by CDFG_XLEN or more (as eval_expr and SV).")
    w("static inline cdfg_reg_t cdfg_shl(cdfg_reg_t x, cdfg_reg_t s) {")
    w("    return s >= CDFG_XLEN ? 0 : (cdfg_reg_t)(x << s);")
    w("}")
    w("static inline cdfg_reg_t cdfg_shr(cdfg_reg_t x, cdfg_reg_t s) {")
    w("    return s >= CDFG_XLEN ? 0 : (cdfg_reg_t)(x >> s);")
    w("}")
    w("// The number of bits needed to write x, 0 for 0 (the table's bitlen()).")
    w("static inline cdfg_reg_t cdfg_bitlen(cdfg_reg_t x) {")
    w("    cdfg_reg_t n = 0;")
    w("    while (x) { n++; x >>= 1; }")
    w("    return n;")
    w("}")
    w("")
    w("// The trace name of a CDFG (what the [cdfg] event lines print).")
    w("static inline const char *cdfg_name(unsigned idx) {")
    w("    switch (idx) {")
    for c in cdfgs:
        w(f"    case {label(c)}: return \"{c['name'].upper()}\";")
    w("    default: return \"UNKNOWN\";")
    w("    }")
    w("}")
    w("")
    w("// The registers a CDFG reads, {rs3, rs2, rs1} (bit 0 = rs1).")
    w("static inline unsigned cdfg_register_read(unsigned idx) {")
    w("    switch (idx) {")
    for c in cdfgs:
        w(f"    case {label(c)}: return 0x{c['register_read']:x}u;")
    w("    default: return 0u;")
    w("    }")
    w("}")
    w("")
    w("// The legal parameter-field values of a CDFG: cdfg_param_val(idx, k) for")
    w("// k < cdfg_nb_param_vals(idx) (the product of each parameter's values).")
    w("static inline unsigned cdfg_nb_param_vals(unsigned idx) {")
    w("    switch (idx) {")
    for c in cdfgs:
        w(f"    case {label(c)}: return {len(param_values(c))}u;")
    w("    default: return 0u;")
    w("    }")
    w("}")
    w("static inline unsigned cdfg_param_val(unsigned idx, unsigned k) {")
    w("    switch (idx) {")
    for c in cdfgs:
        vals = param_values(c)
        w(f"    case {label(c)}: {{")
        items = [f"0x{v:x}u" for v in vals]
        rows = [items[i:i + 8] for i in range(0, len(items), 8)]
        w(f"        static const unsigned v[{len(vals)}] = {{" +
          (",\n" + " " * 41).join(", ".join(r) for r in rows) + "};")
        w(f"        return k < {len(vals)}u ? v[k] : 0u;")
        w("    }")
    w("    default: return 0u;")
    w("    }")
    w("}")
    w("")
    w("// The value a CDFG writes to rd, modulo 2^CDFG_XLEN. rs1..rs3 are the operand")
    w("// registers, param the parameter field as the engine passes it to the provider.")
    case_fn("cdfg_ref_result", "writeback", "reference")
    w("")
    w("// Engine cycles from dispatch to done for one job; the same arguments.")
    case_fn("cdfg_ref_latency", "latency", "latency")
    w("")
    w("#ifdef __riscv")
    w("// Issue CDFG idx with its k-th legal parameter value (cdfg_param_val(idx, k))")
    w("// through the core and return rd (0 for an unknown idx or k). Registers the")
    w(f"// CDFG does not read are not used. Opcode {cls['opcode_name']}: the class runs on targets")
    w("// without the F extension (Phase-2 decision 12).")
    w("static inline cdfg_reg_t cdfg_exec(unsigned idx, unsigned k, cdfg_reg_t rs1,")
    w("                                   cdfg_reg_t rs2, cdfg_reg_t rs3) {")
    w("    cdfg_reg_t rd = 0;")
    w("    (void)rs1; (void)rs2; (void)rs3;")
    w("    switch (idx) {")
    for c in cdfgs:
        read = [op["reg"] for op in c["operands"]]
        outs = '"=r"(rd)' if c["writeback"] else ""
        ins = ", ".join(f'"r"({r})' for r in read)
        w(f"    case {label(c)}:")
        w("        switch (k) {")
        for k, line in enumerate(c_exec_insns(c, cls)):
            w(f"        case {k}: __asm__ volatile(\"{line}\" : {outs} : {ins} : \"memory\"); break;"
              .replace(" :  : ", " : : "))
        w("        default: break;")
        w("        }")
        w("        break;")
    w("    default: break;")
    w("    }")
    w("    return rd;")
    w("}")
    w("#endif  // __riscv")
    w("")
    w("#endif  // CVXIF_CDFG_REF_H")
    return "\n".join(out) + "\n"


def render_list(table):
    cls = table["class"]
    lines = [f"class {cls['name']}: opcode {cls['opcode_name']} (7'b{cls['opcode']:07b}), "
             f"id = instr[{ID_FIELD[0]}:{ID_FIELD[1]}], reserved ids {cls['reserved_ids']}"]
    for c in table["cdfgs"]:
        lines.append(f"  id {c['id']}  {c['mnemonic']:<16} provider {c['provider']}")
        lines.append(f"        {insn_template(c, cls)}")
        if c["alias"]:
            lines.append(f"        legacy alias {fmt32(c['alias'][0])}")
            lines.append(f"                mask {fmt32(c['alias'][1])}")
    return "\n".join(lines)


# --------------------------------------------------------------------------
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--yaml", default=DEFAULT_YAML, help="configuration table")
    ap.add_argument("--sv-out", default=DEFAULT_SV, help="generated SystemVerilog package")
    ap.add_argument("--bank-out", default=DEFAULT_BANK, help="generated provider bank")
    ap.add_argument("--ref-out", default=DEFAULT_REF,
                    help="generated testbench reference package")
    ap.add_argument("--macros-out", default=DEFAULT_MACROS,
                    help="generated assembler macros for the full-core tests")
    ap.add_argument("--c-out", default=DEFAULT_C_REF,
                    help="generated C reference header for the full-core tests")
    ap.add_argument("--check", action="store_true",
                    help="do not write; exit 1 if a generated file is missing or stale")
    ap.add_argument("--list", action="store_true", help="print the table and exit")
    args = ap.parse_args(argv)

    try:
        table = load(args.yaml)
        check_providers(table)
    except (CfgError, OSError) as exc:
        print(f"gen_cdfg_cfg: error: {exc}", file=sys.stderr)
        return 2

    if args.list:
        print(render_list(table))
        return 0

    yaml_rel = os.path.relpath(os.path.abspath(args.yaml), REPO)
    if yaml_rel.startswith(".."):
        yaml_rel = os.path.basename(args.yaml)
    n = len(table["cdfgs"])
    rc = 0
    for path, text in ((args.sv_out, render_sv(table, yaml_rel)),
                       (args.bank_out, render_bank(table, yaml_rel)),
                       (args.ref_out, render_ref(table, yaml_rel)),
                       (args.macros_out, render_macros(table, yaml_rel)),
                       (args.c_out, render_c_ref(table, yaml_rel))):
        rel = os.path.relpath(path, REPO)
        old = None
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                old = f.read()
        if args.check:
            if old == text:
                print(f"gen_cdfg_cfg: {rel} is up to date ({n} CDFGs)")
                continue
            print(f"gen_cdfg_cfg: {path} is {'missing' if old is None else 'stale'}; "
                  "run python3 util/gen_cdfg_cfg.py", file=sys.stderr)
            if old is not None:
                sys.stderr.writelines(difflib.unified_diff(
                    old.splitlines(True), text.splitlines(True), "committed", "generated", n=1))
            rc = 1
            continue
        if old != text:
            with open(path, "w", encoding="utf-8") as f:
                f.write(text)
        print(f"gen_cdfg_cfg: {'wrote' if old != text else 'unchanged'} {rel} ({n} CDFGs)")
    return rc


if __name__ == "__main__":
    sys.exit(main())
