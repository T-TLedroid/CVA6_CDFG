#!/usr/bin/env python3
# Copyright 2026 Man To Tam
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
"""Open-source timing comparison of the AutoISA Direct-CI CDFG providers.

Synthesizes each design with Yosys (slang frontend) onto the Nangate45 open
cell library and lets ABC report, for every register group (all flip-flops of
one named register) and for the output ports, the longest combinational path
that ends there. Run with no arguments; see pd/cdfg_timing/README.md.

The numbers are delays of logic between flip-flops in one library, not a chip
sign-off: compare designs with each other, and with the core's multiplier,
which must finish in one cycle and so bounds the core's clock period from
below.

With --max-ratio R it is also a check: the exit status is 1 unless every
provider and the engine, in every variant run, has a worst register path of at
most R times the core multiplier's. The regression runs it with R = 0.9
(verif/regress/autoisa_direct_ci_timing.sh).

Designs with role "report" (cvxif_issue_path: the coprocessor's issue path
back to the core) are measured and reported, but never checked.
"""

import argparse
import concurrent.futures
import csv
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
CORE = REPO / "core"
CVX = CORE / "cvxif_example"

DEFAULT_YOSYS = REPO / "tools" / "oss-cad-suite" / "bin" / "yosys"
DEFAULT_LIBERTY = REPO / "tools" / "nangate45" / "NangateOpenCellLibrary_typical.lib"

CDFG_TABLE = REPO / "config" / "cdfg" / "cdfg_table.yaml"
CDFG_PKG = CVX / "include" / "cdfg_cfg_pkg.sv"

CORE_PKGS = [
    CORE / "cvfpu/src/fpnew_pkg.sv",
    CORE / "include/config_pkg.sv",
    CORE / "include/cv32a65x_config_pkg.sv",
    CORE / "include/riscv_pkg.sv",
    CORE / "include/ariane_pkg.sv",
    CORE / "include/build_config_pkg.sv",
]


def table_providers():
    """Provider modules named by the CDFG table, in id order, via the
    generator's own loader (util/gen_cdfg_cfg.py; needs PyYAML: use the venv)."""
    sys.path.insert(0, str(REPO / "util"))
    import gen_cdfg_cfg  # noqa: E402
    table = gen_cdfg_cfg.load(str(CDFG_TABLE))
    gen_cdfg_cfg.check_providers(table)
    seen = []
    for c in table["cdfgs"]:
        if c["provider"] not in seen:
            seen.append(c["provider"])
    return seen, {c["provider"]: c["mnemonic"] for c in table["cdfgs"]}


def provider_params():
    """XLEN / PARAM_W / STATUS_W as cdfg_prov_bank.sv passes them in the core
    build, read from the generated package."""
    text = CDFG_PKG.read_text()
    out = {"XLEN": 32}
    for sv, key in (("CdfgParamWidth", "PARAM_W"), ("CdfgStatusWidth", "STATUS_W")):
        m = re.search(rf"localparam\s+int\s+unsigned\s+{sv}\s*=\s*(\d+)\s*;", text)
        if not m:
            raise RuntimeError(f"{CDFG_PKG}: no localparam {sv}")
        out[key] = int(m.group(1))
    return out


def build_designs():
    """role: provider | engine | reference | report (measured, never checked). 'inputs' says what drives the
    design's input ports in the core: 'registers' if a path that starts at an
    input is a whole register-to-register path, 'partial' if it is only the
    end of one."""
    provs, mnem = table_providers()
    params = provider_params()
    designs = {}
    for p in provs:
        designs[p] = {"role": "provider", "top": p, "files": [CDFG_PKG, CVX / f"{p}.sv"],
                      "params": params, "inputs": "partial", "what": f"{mnem[p]} provider"}
    designs["cdfg_engine"] = {
        "role": "engine", "top": "cdfg_engine_synth_top",
        "files": [CDFG_PKG] + [CVX / f"{p}.sv" for p in provs] + [
            CVX / "cdfg_prov_bank.sv", CVX / "cdfg_dispatch.sv", CVX / "cdfg_engine.sv",
            HERE / "wrappers/cdfg_engine_synth_top.sv"],
        "params": {}, "inputs": "partial",
        "what": "engine + dispatch + provider bank + cdfg_decode(), as in the coprocessor"}
    designs["cvxif_issue_path"] = {
        "role": "report", "top": "cvxif_copro_synth_top",
        "files": CORE_PKGS + [CVX / "include/cvxif_instr_pkg.sv", CDFG_PKG]
        + [CVX / f"{p}.sv" for p in provs] + [
            CVX / "cdfg_prov_bank.sv", CVX / "cdfg_dispatch.sv", CVX / "cdfg_engine.sv",
            CVX / "instr_decoder.sv", CVX / "compressed_instr_decoder.sv", CVX / "copro_alu.sv",
            CVX / "cvxif_example_coprocessor.sv", HERE / "wrappers/cvxif_copro_synth_top.sv"],
        "params": {}, "inputs": "partial",
        "what": "the coprocessor's issue path (cdfg_decode, instr_decoder -> issue_ready, "
                "issue_resp), cv32a65x types; report only"}
    designs["core_multiplier"] = {
        "role": "reference", "top": "core_mult_synth_top",
        "files": CORE_PKGS + [CORE / "multiplier.sv", HERE / "wrappers/core_mult_synth_top.sv"],
        "params": {}, "inputs": "registers",
        "what": "cv32a65x core multiplier with its EX-stage operand select (reference)"}
    return designs


DESIGNS = {}  # filled in main() from the CDFG table


VARIANTS = {
    # Booth-encoded multipliers with an adder tree, and Kogge-Stone carry
    # lookahead in every adder: the fast architectures commercial synthesis
    # picks under a tight clock. The headline variant.
    "booth_ks": "-booth -extra-map +/choices/kogge-stone.v",
    # Booth multipliers, Yosys's default Brent-Kung adders.
    "booth": "-booth",
    # Yosys defaults: array multipliers, Brent-Kung adders.
    "array": "",
}

INCDIRS = [CORE / "include", REPO / "vendor/pulp-platform/common_cells/include"]

# ABC recipe for mapping onto the library, the same for every design and
# variant. It is Yosys's default liberty script without the SAT sweeping
# (&fraig, scorr), which does not finish on the core multiplier once its
# adders are Kogge-Stone; synth runs with -noabc for the same reason. AIG
# rewriting (dc2), structural choices (&dch), delay-oriented mapping (&nf),
# then buffering and gate sizing, and stime -p reports the worst path.
ABC_SCRIPT = """strash
dc2
&get -n
&dch -f
&nf
&put
buffer
upsize
dnsize
stime -p
"""

DELAY_RE = re.compile(r"Delay\s*=\s*([0-9.]+)\s*ps")
AREA_RE = re.compile(r"Chip area for (?:top )?module '\\?([^']+)':\s*([0-9.]+)")
START_RE = re.compile(r"Start-point = \S+ \((.*?)\)\.\s+End-point = \S+ \((.*?)\)\.")
EXTRACT_RE = re.compile(r"Extracted (\d+) gates")

FF_PREFIXES = ("DFF", "SDFF", "DLH", "DLL")


def is_ff(cell_type):
    return cell_type.startswith(FF_PREFIXES)


def run_yosys(yosys, script, log, cwd):
    """Run a Yosys script file; fail with the log tail on error."""
    res = subprocess.run([str(yosys), "-q", "-l", str(log), str(script)],
                         cwd=cwd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    if res.returncode != 0:
        tail = Path(log).read_text(errors="replace").splitlines()[-25:] if Path(log).exists() else []
        raise RuntimeError(f"yosys failed on {script} (exit {res.returncode})\n"
                           + "\n".join(tail) + "\n" + res.stderr[-2000:])


def prep_script(design, variant, lib):
    d = DESIGNS[design]
    gparams = " ".join(f"-G {k}={v}" for k, v in d["params"].items())
    incs = " ".join(f"-I {p}" for p in INCDIRS)
    files = " ".join(str(f) for f in d["files"])
    return "\n".join([
        "plugin -i slang",
        f"read_slang -D SYNTHESIS {incs} --top {d['top']} {gparams} {files}",
        f"hierarchy -top {d['top']}",
        f"synth -top {d['top']} -flatten -noabc {VARIANTS[variant]}".rstrip(),
        f"dfflibmap -liberty {lib}",
        "opt_clean",
        # Flip-flops get fixed names (ff_<n>) so the analysis script can select
        # them; the register they belong to is read from prep.json.
        "rename -hide t:DFF* t:SDFF* t:DLH* t:DLL*",
        "rename -enumerate -pattern ff_% t:DFF* t:SDFF* t:DLH* t:DLL*",
        "write_json prep.json",
        "write_rtlil prep.il",
        "",
    ])


def reg_name_key(name):
    """Order the public names of one flip-flop output: a register ('_q' last,
    the codebase's convention) first, then the shortest hierarchical name."""
    last = name.rsplit(".", 1)[-1]
    return (not last.endswith("_q"), name.count("."), len(name), name)


def read_groups(prep_json, top):
    """Group flip-flops by the register name of the wire their Q drives.

    Returns the groups, the flip-flop cell types, the input port names and the
    names of every wire (public or not) a flip-flop output drives directly
    (Q or QN), used to tell register start points from input ports."""
    mod = json.loads(Path(prep_json).read_text())["modules"][top]
    names, all_names = {}, {}
    for nn, info in mod["netnames"].items():
        for b in info["bits"]:
            all_names.setdefault(b, []).append(nn)
            if not info.get("hide_name"):
                names.setdefault(b, []).append(nn)
    groups, ff_types, leftovers, ff_out_names = {}, set(), set(), set()
    for cname, cell in mod["cells"].items():
        t = cell["type"]
        if is_ff(t):
            ff_types.add(t)
            conns = cell["connections"]
            q = (conns.get("Q") or conns.get("QN") or [None])[0]
            cands = sorted(names.get(q, []), key=reg_name_key)
            groups.setdefault(cands[0] if cands else "(unnamed)", []).append(cname)
            for port in ("Q", "QN"):
                for b in conns.get(port, []):
                    ff_out_names.update(all_names.get(b, []))
        elif t.startswith("$_") and ("DFF" in t or "DLATCH" in t or "SR_" in t):
            leftovers.add(t)
    if leftovers:
        raise RuntimeError(f"{top}: storage cells not mapped to the library: {sorted(leftovers)}")
    inputs = {p for p, info in mod["ports"].items() if info["direction"] == "input"}
    return groups, sorted(ff_types), inputs, ff_out_names


def analysis_script(groups, ff_types, lib, constr, abc_script):
    stop = "-" + ",".join(ff_types) + "[Q,QN]" if ff_types else ""
    cone = f"%ci*:{stop}" if stop else "%ci*"
    abc = f"abc -liberty {lib} -constr {constr} -script {abc_script}"
    lines = [f"read_liberty -lib {lib}", "read_rtlil prep.il", "design -save base",
             # Whole design: area and the overall worst path, as a cross-check.
             f"tee -q -o abc_whole.log {abc}",
             f"tee -q -o stat.log stat -liberty {lib}"]
    keys = sorted(groups)
    for i, g in enumerate(keys):
        sel = " ".join(f"c:{c}" for c in sorted(groups[g]))
        lines += ["design -load base", f"select -set ep {sel}", f"select @ep {cone}",
                  f"tee -q -o grp_{i:03d}.log {abc}", "select -clear"]
    if groups:
        lines += ["design -load base", f"select o:* {cone}", f"tee -q -o grp_out.log {abc}",
                  "select -clear"]
    lines.append("")
    return "\n".join(lines), keys


def parse_abc(log):
    text = Path(log).read_text(errors="replace") if Path(log).exists() else ""
    m = DELAY_RE.search(text)
    s = START_RE.search(text)
    return (float(m.group(1)) if m else None), (s.group(1) if s else ""), (s.group(2) if s else "")


def group_measured(log):
    """Whether a register group's ABC log gives its delay. It does if ABC reported
    a delay, or if Yosys gave ABC no gate to map (a register fed by a wire, or
    output ports driven straight by registers: no logic, 0 ps). A missing log, or
    gates extracted and no delay reported, is a failed ABC run."""
    if not Path(log).exists():
        return False
    text = Path(log).read_text(errors="replace")
    return bool(DELAY_RE.search(text)) or not any(int(n) for n in EXTRACT_RE.findall(text))


def base_name(sig):
    """'\\i_x.a_q [10]' -> 'i_x.a_q'"""
    sig = sig.lstrip("\\")
    return re.sub(r"\s*\[\d+\]$", "", sig).strip()


def analyse(design, variant, yosys, lib, out_root):
    d = DESIGNS[design]
    wdir = out_root / variant / design
    wdir.mkdir(parents=True, exist_ok=True)
    for old in wdir.glob("grp_*.log"):
        old.unlink()
    constr = wdir / "constr.txt"
    # Inputs driven by a size-1 buffer, every output and flip-flop D loaded
    # with 3 fF (about two gate inputs). Same for every design.
    constr.write_text("set_driving_cell BUF_X1\nset_load 3.0\n")
    abc_script = wdir / "map.abc"
    abc_script.write_text(ABC_SCRIPT)
    t0 = time.time()
    (wdir / "prep.ys").write_text(prep_script(design, variant, lib))
    run_yosys(yosys, wdir / "prep.ys", wdir / "prep.log", wdir)
    groups, ff_types, inputs, ff_out_names = read_groups(wdir / "prep.json", d["top"])
    script, keys = analysis_script(groups, ff_types, lib, constr, abc_script)
    (wdir / "analysis.ys").write_text(script)
    run_yosys(yosys, wdir / "analysis.ys", wdir / "analysis.log", wdir)

    whole_delay, whole_start, _ = parse_abc(wdir / "abc_whole.log")
    area = None
    for m in AREA_RE.finditer((wdir / "stat.log").read_text(errors="replace")):
        area = float(m.group(2))
    reg_names = {base_name(g) for g in groups} | ff_out_names

    def kind(start):
        b = base_name(start)
        if b in inputs:
            return "input"
        if b in reg_names:
            return "register"
        return "other"

    def row(endpoint, ekind, flops, log, output=False):
        delay, start, end = parse_abc(log)
        return {"design": design, "variant": variant, "endpoint": endpoint, "endpoint_kind": ekind,
                "flops": flops, "delay_ps": delay if delay is not None else 0.0,
                "start": base_name(start) if start else "(no logic)",
                "start_kind": kind(start) if start else "-",
                "output": base_name(end) if (output and end) else "",
                "measured": group_measured(log), "log": Path(log).name}

    rows = [row(g, "register", len(groups[g]), wdir / f"grp_{i:03d}.log") for i, g in enumerate(keys)]
    rows.append(row("(output ports)", "output", 0, wdir / "grp_out.log", output=True))
    summary = {"design": design, "variant": variant, "role": d["role"], "inputs": d["inputs"],
               "flops": sum(len(v) for v in groups.values()), "area_um2": area,
               "whole_delay_ps": whole_delay,
               "whole_start": base_name(whole_start) if whole_start else "",
               "seconds": round(time.time() - t0, 1)}
    return summary, rows


def worst(rows, pred):
    sel = [r for r in rows if pred(r)]
    return max(sel, key=lambda r: r["delay_ps"]) if sel else None


def fmt_ps(v):
    return "-" if v is None else f"{v / 1000:.2f}"


def fmt_area(v):
    return "-" if v is None else f"{v:.0f}"


# Display only (CSV files keep the full flattened names). The bank names each
# provider instance i_<CDFG name> (cdfg_prov_bank.sv), so a register inside a
# provider reads <CDFG name>.<register>. First match wins: the bank rule must
# come before the engine rule.
SHORT = [("i_cdfg_engine.i_provider.i_bank.i_", ""),
         ("i_cdfg_engine.", "engine."),
         ("i_multiplier.", "")]


def short(name):
    for long, s in SHORT:
        if name.startswith(long):
            return s + name[len(long):]
    return name


def short_path(p):
    return " -> ".join(short(x) for x in p.split(" -> ")) if p else ""


def unmeasured(s, rows):
    """Why the summary s cannot be judged, or None if it can. A group whose ABC
    run failed (group_measured) would read as 0 ps and hide its path."""
    if not s.get("whole_delay_ps"):
        return "the whole-design ABC run reported no delay"
    bad = [r for r in rows if r["design"] == s["design"] and r["variant"] == s["variant"]
           and not r["measured"]]
    if bad:
        more = f" and {len(bad) - 1} more group(s)" if len(bad) > 1 else ""
        return (f"ABC reported no delay for group {short(bad[0]['endpoint'])}{more}; "
                f"see out/{s['variant']}/{s['design']}/{bad[0]['log']}")
    if not s.get("worst_reg_ps"):
        return "no register-to-register path was measured"
    return None


def check_fit(summaries, rows, limit):
    """Every provider and the engine against the core multiplier of the same
    variant, on the unrounded ratio. A result that cannot be judged fails.
    Returns the report lines and whether everything fits."""
    ref = {s["variant"]: s for s in summaries if s["role"] == "reference"}
    lines, n, bad = [], 0, 0
    for s in summaries:
        if s["role"] == "report":
            lines.append(f"[cdfg_timing] info {s['variant']:8s} {s['design']:16s} "
                         f"{fmt_ps(s.get('worst_output_ps'))} ns to an output, "
                         f"{short_path(s.get('worst_output_path', ''))} (report only, not checked)")
            continue
        if s["role"] == "reference":
            continue
        n += 1
        tag = f"{s['variant']:8s} {s['design']:16s}"
        rv = ref.get(s["variant"])
        why = "the core multiplier was not run" if rv is None else unmeasured(s, rows)
        if why is None and unmeasured(rv, rows):
            why = "core multiplier: " + unmeasured(rv, rows)
        if why:
            lines.append(f"[cdfg_timing] FAIL {tag} cannot be judged: {why}")
            bad += 1
            continue
        ratio = s["worst_reg_ps"] / rv["worst_reg_ps"]
        fits = ratio <= limit
        bad += not fits
        lines.append(f"[cdfg_timing] {'ok  ' if fits else 'FAIL'} {tag} "
                     f"{s['worst_reg_ps'] / 1000:.2f} / {rv['worst_reg_ps'] / 1000:.2f} ns = "
                     f"{ratio:.3f} of the core multiplier  ({short_path(s['worst_reg_path'])})")
    if bad:
        lines.append(f"[cdfg_timing] FAIL: {bad} of {n} over {limit:.2f} of the core multiplier "
                     "or not measured; see pd/cdfg_timing/README.md, 'When the check fails'")
    else:
        lines.append(f"[cdfg_timing] PASS: all {n} (design, variant) pairs at or below "
                     f"{limit:.2f} of the core multiplier")
    return lines, bad == 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    DESIGNS.update(build_designs())
    ap.add_argument("--designs", nargs="*", default=list(DESIGNS), choices=list(DESIGNS))
    ap.add_argument("--variants", nargs="*", default=list(VARIANTS), choices=list(VARIANTS))
    ap.add_argument("--out", type=Path, default=HERE / "out")
    ap.add_argument("--yosys", type=Path, default=Path(os.environ.get("YOSYS", DEFAULT_YOSYS)))
    ap.add_argument("--liberty", type=Path, default=Path(os.environ.get("LIBERTY", DEFAULT_LIBERTY)))
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("NUM_JOBS", os.cpu_count() or 1)))
    ap.add_argument("--max-ratio", type=float, metavar="R",
                    help="exit 1 unless every provider and the engine has a worst register path "
                         "of at most R times the core multiplier's, in every variant run")
    a = ap.parse_args()
    if a.max_ratio is not None:
        if a.max_ratio <= 0:
            ap.error("--max-ratio must be positive")
        if "core_multiplier" not in a.designs:
            ap.error("--max-ratio needs core_multiplier among --designs")
        if all(DESIGNS[d]["role"] in ("reference", "report") for d in a.designs):
            ap.error("--max-ratio needs at least one provider or cdfg_engine among --designs")

    for p, what in ((a.yosys, "Yosys (set YOSYS or --yosys)"), (a.liberty, "liberty (set LIBERTY or --liberty)")):
        if not p.exists():
            sys.exit(f"error: {what} not found at {p}; see pd/cdfg_timing/README.md")
    a.out.mkdir(parents=True, exist_ok=True)

    jobs = [(dn, v) for v in a.variants for dn in a.designs]
    summaries, rows = [], []
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, a.jobs)) as ex:
        futs = {ex.submit(analyse, dn, v, a.yosys, a.liberty.resolve(), a.out.resolve()): (dn, v)
                for dn, v in jobs}
        for f in concurrent.futures.as_completed(futs):
            dn, v = futs[f]
            s, r = f.result()
            print(f"  done {v:5s} {dn:16s} {s['seconds']:6.1f} s", file=sys.stderr)
            summaries.append(s)
            rows += r

    order = {n: i for i, n in enumerate(DESIGNS)}
    vorder = {n: i for i, n in enumerate(VARIANTS)}
    summaries.sort(key=lambda s: (vorder[s["variant"]], order[s["design"]]))
    rows.sort(key=lambda r: (vorder[r["variant"]], order[r["design"]], -r["delay_ps"], r["endpoint"]))

    with open(a.out / "groups.csv", "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=["design", "variant", "endpoint", "endpoint_kind", "flops",
                                           "delay_ps", "start", "start_kind", "output"],
                           extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)

    # Per design: the worst path that is register-to-register in the core,
    # and the worst one that starts at an input port driven by core logic
    # (only the coprocessor's share of a longer path).
    ref = {s["variant"]: s for s in summaries if s["design"] == "core_multiplier"}
    for s in summaries:
        r = [x for x in rows if x["design"] == s["design"] and x["variant"] == s["variant"]]
        regs_in = s["inputs"] == "registers"
        w_reg = worst(r, lambda x: x["endpoint_kind"] == "register" and
                      (x["start_kind"] == "register" or (regs_in and x["start_kind"] == "input")))
        w_in = worst(r, lambda x: x["start_kind"] == "input" and not regs_in)
        w_out = worst(r, lambda x: x["endpoint_kind"] == "output")
        s["worst_reg_ps"] = w_reg["delay_ps"] if w_reg else None
        s["worst_reg_path"] = f"{w_reg['start']} -> {w_reg['endpoint']}" if w_reg else ""
        s["worst_input_ps"] = w_in["delay_ps"] if w_in else None
        s["worst_input_path"] = f"{w_in['start']} -> {w_in['endpoint']}" if w_in else ""
        s["worst_output_ps"] = w_out["delay_ps"] if w_out else None
        s["worst_output_path"] = f"{w_out['start']} -> {w_out['output']}" if w_out else ""
    for s in summaries:
        rv = ref.get(s["variant"])
        s["vs_multiplier"] = (round(s["worst_reg_ps"] / rv["worst_reg_ps"], 2)
                              if rv and rv.get("worst_reg_ps") and s["worst_reg_ps"] is not None else None)

    fields = ["design", "variant", "role", "flops", "area_um2", "worst_reg_ps", "worst_reg_path",
              "vs_multiplier", "worst_input_ps", "worst_input_path", "worst_output_ps", "worst_output_path",
              "whole_delay_ps", "whole_start", "inputs", "seconds"]
    with open(a.out / "summary.csv", "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        w.writerows(summaries)

    yv = subprocess.run([str(a.yosys), "-V"], capture_output=True, text=True).stdout.strip()
    lines = [f"# CDFG provider timing: Nangate45 typical, {yv}\n",
             "Delays in ns of logic between flip-flops (add about 0.10-0.15 ns for clock-to-Q "
             "and setup). *vs mult*: worst register path / the core multiplier's, same variant. "
             "*From input*: paths that start at a port the core drives, so only the "
             "coprocessor's share of a longer path. summary.csv and groups.csv give delays "
             "in ps (columns ending in _ps).\n"]
    for v in a.variants:
        vs = [s for s in summaries if s["variant"] == v]
        lines += [f"\n## Variant `{v}`\n",
                  "| design | flops | area um2 | worst register path (ns) | from -> to | vs mult "
                  "| worst from input (ns) | from -> to |",
                  "|---|---:|---:|---:|---|---:|---:|---|"]
        for s in vs:
            vm = s["vs_multiplier"]
            lines.append(f"| {s['design']} | {s['flops']} | {fmt_area(s['area_um2'])} | "
                         f"{fmt_ps(s['worst_reg_ps'])} | {short_path(s['worst_reg_path'])} | "
                         f"{'-' if vm is None else f'{vm:.2f}'} | "
                         f"{fmt_ps(s['worst_input_ps'])} | {short_path(s['worst_input_path'])} |")
    rep = [s for s in summaries if s["role"] == "report"]
    if rep:
        lines += ["\n## Report only: the coprocessor's issue path back to the core\n",
                  "Worst path into `issue_ready` / `issue_resp` (the answer the core needs in "
                  "the issue cycle). It starts at a port the core drives or at a coprocessor "
                  "register and ends at a port the core reads, so it is only the coprocessor's "
                  "share of a core path. Not checked against any limit.\n",
                  "| variant | design | worst to output (ns) | from -> to | vs mult |",
                  "|---|---|---:|---|---:|"]
        for s in rep:
            rv = ref.get(s["variant"])
            vm = (s["worst_output_ps"] / rv["worst_reg_ps"]
                  if rv and rv.get("worst_reg_ps") and s.get("worst_output_ps") else None)
            lines.append(f"| {s['variant']} | {s['design']} | {fmt_ps(s['worst_output_ps'])} | "
                         f"{short_path(s['worst_output_path'])} | "
                         f"{'-' if vm is None else f'{vm:.2f}'} |")
    first = a.variants[0]
    lines += [f"\n## Per register group, variant `{first}` (every variant: groups.csv)\n",
              "| design | ends at | flops | delay (ns) | starts at |",
              "|---|---|---:|---:|---|"]
    for r in rows:
        if r["variant"] != first:
            continue
        end = short(r["endpoint"]) if r["endpoint_kind"] == "register" else f"output {r['output']}"
        lines.append(f"| {r['design']} | {end} | {r['flops'] or ''} | {fmt_ps(r['delay_ps'])} | "
                     f"{short(r['start'])} ({r['start_kind']}) |")
    (a.out / "summary.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    print(f"\nwritten: {a.out}/summary.md, summary.csv, groups.csv; logs in {a.out}/<variant>/<design>/",
          file=sys.stderr)

    if a.max_ratio is not None:
        lines, ok = check_fit(summaries, rows, a.max_ratio)
        print("\n" + "\n".join(lines))
        if not ok:
            sys.exit(1)


if __name__ == "__main__":
    main()
