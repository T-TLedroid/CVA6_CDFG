#!/usr/bin/env python3
"""
cdfg_events_to_csv.py -- AutoISA Direct-CI report generator (Task 6).

Turns two kinds of simulation output into CSV reports:

  1. Engine event trace: lines like
         [cdfg] ACCEPT  cyc=938 id=1 rd=13 op=DELAY lat=4 cdfg_id=1 job_seq=57
         [cdfg] DISPAT  cyc=939 id=1 cdfg_id=1 job_seq=57
         [cdfg] DONE    cyc=955 id=1 engine_lat=16 cdfg_id=1 job_seq=57
         [cdfg] RESULT  cyc=956 id=1 cdfg_id=1 job_seq=57
     (printed by cdfg_engine.sv when built with +define+CDFG_EVENT_TRACE; they
     land in the Verilator stdout captured in <test>.cv32a65x.log.iss). Since
     Phase-2 step 10 every line ends with cdfg_id and job_seq; job_seq numbers
     the ACCEPT lines and, unlike id (the core's transaction id), is never reused.
     -> events.csv   (one row per event: event,cycle,hartid,id,rd,op,lat,engine_lat)
     -> latency.csv  (one row per job: op,lat,engine_lat,queue_wait,end_to_end)
     The trace is checked first (see check_trace); nothing is written if it fails.

  2. Overlap / distance-to-consumer sweep: the results[] array written by
     autoisa_direct_ci_overlap.S, read back from the commit trace via nm+grep.
     -> overlap.csv  (K, total_cycles) demonstrating T(K) ~ max(producer, K*scalar)

Usage:
  cdfg_events_to_csv.py events  <sim.log.iss> [events.csv] [latency.csv]
  cdfg_events_to_csv.py overlap <test.o> <commit-trace.log> [overlap.csv]
  cdfg_events_to_csv.py check   <log> [--complete]   check the trace (exit 1 if not)
  cdfg_events_to_csv.py lines   <log> [--strip]      the [cdfg] lines, split lines
                                                     rejoined; --strip drops the
                                                     cdfg_id / job_seq suffix

The commit-trace lines look like:  "mem 0x80001234 0x00000014"
"""
import argparse
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

# [cdfg] ACCEPT  cyc=938 id=1 rd=13 op=DELAY lat=4
EV_RE = re.compile(
    r"\[cdfg\]\s+(ACCEPT|DISPAT|DONE|RESULT)\s+cyc=(\d+)\s+id=(\d+)"
    r"(?:\s+rd=(\d+))?(?:\s+op=(\w+))?(?:\s+lat=(\d+))?(?:\s+engine_lat=(\d+))?"
)
MEM_RE = re.compile(r"mem\s+0x([0-9a-fA-F]+)\s+0x([0-9a-fA-F]+)")
# A complete event line, nothing else on it.
# The cdfg_id / job_seq suffix (Phase-2 step 10) is optional here so that logs of
# the Phase-1 RTL rejoin too (the step-8 differential); check_trace requires it.
EV_FULL_RE = re.compile(
    r"\[cdfg\]\s+(?:ACCEPT|DISPAT|DONE|RESULT)\s+cyc=\d+\s+id=\d+"
    r"(?:\s+rd=\d+\s+op=\w+\s+lat=\d+)?(?:\s+engine_lat=\d+)?"
    r"(?:\s+cdfg_id=\d+\s+job_seq=\d+)?\s*")
# One event line of the current format, from its "[cdfg] " tag to the end.
EV_LINE_RE = re.compile(
    r"\[cdfg\] (ACCEPT|DISPAT|DONE|RESULT) +cyc=(\d+) id=(\d+)"
    r"(?: rd=(\d+) op=(\w+) lat=(\d+))?(?: engine_lat=(\d+))?"
    r" cdfg_id=(\d+) job_seq=(\d+)")
# The suffix, as the equivalence stage and the differential strip it.
SUFFIX_RE = re.compile(r" cdfg_id=\d+ job_seq=\d+$")
STAGES = ("ACCEPT", "DISPAT", "DONE", "RESULT")   # a job's events, in this order
# The testbench's end-of-run message (corev_apu/tb/ariane_tb.cpp, on stderr):
# "<elf> *** SUCCESS *** (tohost = 0) after N cycles". The [cdfg] lines go to
# stdout, which is block-buffered into the same log, so once a test prints more
# than one buffer of them the message lands wherever the last flush stopped,
# possibly inside an event line: "...engine_<elf> *** SUCCESS *** ...\nlat=4".
TB_MSG_RE = re.compile(r" \*\*\* (?:SUCCESS|FAILED) \*\*\* \(tohost = [^)]*\) after \d+ cycles\s*$")


def _log_lines(log_path):
    """The log's lines, with an event line that the end-of-run message split in
    two joined again. The part before the message is the event's start followed
    by the elf path; the next line is the event's end. The event is the longest
    start that, with that end, forms a complete event line."""
    with open(log_path, errors="replace") as f:
        lines = f.read().split("\n")
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        m = TB_MSG_RE.search(line)
        if m:
            head = line[:m.start()]            # [event start] + elf path
            nxt = lines[i + 1] if i + 1 < len(lines) else ""
            for k in range(len(head), -1, -1):
                if EV_FULL_RE.fullmatch(head[:k] + nxt):
                    out.append(head[:k] + nxt)
                    i += 2
                    break
            else:
                if head.startswith("["):
                    raise ValueError(f"{log_path}:{i + 1}: cannot rejoin the event line "
                                     f"split by the end-of-run message: {line!r} / {nxt!r}")
                i += 1                         # the message on a line of its own
            continue
        out.append(line)
        i += 1
    return out


def parse_events(log_path):
    """Return (events_rows, jobs) from a sim log.

    events_rows: list of dicts (one per [cdfg] line).
    jobs: dict id -> {accept, dispat, done, result, engine_lat, op, lat, rd}.
    """
    events = []
    jobs = defaultdict(dict)
    for line in _log_lines(log_path):
        m = EV_RE.search(line)
        if not m:
            continue
        ev, cyc, jid, rd, op, lat, elat = m.groups()
        row = {
            "event": ev,
            "cycle": int(cyc),
            "id": int(jid),
            "rd": rd if rd else "",
            "op": op if op else "",
            "lat": lat if lat else "",
            "engine_lat": elat if elat else "",
        }
        events.append(row)
        key = {"ACCEPT": "accept", "DISPAT": "dispat",
               "DONE": "done", "RESULT": "result"}[ev]
        jobs[int(jid)][key] = int(cyc)
        if op:
            jobs[int(jid)]["op"] = op
        if lat is not None:
            jobs[int(jid)]["lat"] = int(lat)
        if elat is not None:
            jobs[int(jid)]["engine_lat"] = int(elat)
        if rd:
            jobs[int(jid)]["rd"] = int(rd)
    return events, jobs


def cdfg_lines(log_path):
    """The log's [cdfg] event lines (split lines rejoined), from the tag on."""
    out = []
    for line in _log_lines(log_path):
        k = line.find("[cdfg] ")
        if k >= 0:
            out.append(line[k:].rstrip())
    return out


def check_trace(lines, complete=False):
    """Check the cdfg_id / job_seq fields of an event trace (Phase-2 plan §4.5).

    Rules, on any trace (random stimulus with kills, duplicate live ids and
    issue into a full queue included):
      1. every line is a complete event line ending with cdfg_id and job_seq;
      2. ACCEPT job_seqs are 0, 1, 2, ... in line order;
      3. each DISPAT, DONE and RESULT names an accepted job_seq, and a job's
         events come in the order ACCEPT, DISPAT, DONE, RESULT, at most once
         each (a killed or dropped job stops early);
      4. id and cdfg_id equal those of the job's ACCEPT;
      5. DONE's engine_lat is its cycle minus the cycle of the job's DISPAT;
      6. DISPAT, DONE and RESULT job_seqs each strictly increase (one engine
         slot, in order).
    With complete=True (full-core latency tests: no kills) also:
      7. every job reached RESULT;
      8. pairing by job_seq gives the same jobs as in-order pairing per id.
    Returns (errors, number of jobs)."""
    errors = []
    jobs = {}                       # job_seq -> {"id", "cdfg_id", "stage", <event>: cycle}
    last = {ev: -1 for ev in STAGES[1:]}
    fifo = defaultdict(list)        # id -> job_seqs accepted, oldest first (rule 8)
    for n, line in enumerate(lines, 1):
        m = EV_LINE_RE.fullmatch(line)
        if not m:
            errors.append(f"line {n}: not a complete event line with cdfg_id and job_seq: {line!r}")
            continue
        ev, cyc, jid, _rd, _op, _lat, elat, cid, seq = m.groups()
        cyc, jid, cid, seq = int(cyc), int(jid), int(cid), int(seq)
        if ev == "ACCEPT":
            if seq != len(jobs):
                errors.append(f"line {n}: ACCEPT job_seq={seq}, expected {len(jobs)}")
                continue
            jobs[seq] = {"id": jid, "cdfg_id": cid, "stage": 0, "ACCEPT": cyc}
            fifo[jid].append(seq)
            continue
        j = jobs.get(seq)
        if j is None:
            errors.append(f"line {n}: {ev} names job_seq={seq}, never accepted")
            continue
        stage = STAGES.index(ev)
        if j["stage"] != stage - 1:
            errors.append(f"line {n}: {ev} of job_seq={seq} after {STAGES[j['stage']]}")
        j["stage"] = max(j["stage"], stage)
        j[ev] = cyc
        if (jid, cid) != (j["id"], j["cdfg_id"]):
            errors.append(f"line {n}: {ev} of job_seq={seq} has id={jid} cdfg_id={cid}, "
                          f"its ACCEPT id={j['id']} cdfg_id={j['cdfg_id']}")
        if ev == "DONE" and "DISPAT" in j and int(elat) != cyc - j["DISPAT"]:
            errors.append(f"line {n}: DONE of job_seq={seq} engine_lat={elat}, "
                          f"DISPAT {j['DISPAT']} -> {cyc}")
        if seq <= last[ev]:
            errors.append(f"line {n}: {ev} job_seq={seq} not after the previous {ev} ({last[ev]})")
        last[ev] = seq
        if complete:
            # rule 8: in-order pairing per id names the oldest job of this id that
            # has not had this event yet (this job's own event is already recorded)
            want = next((q for q in fifo[jid] if q == seq or ev not in jobs[q]), None)
            if want != seq:
                errors.append(f"line {n}: {ev} job_seq={seq}, in-order pairing per id "
                              f"gives job_seq={want}")
    if complete:
        for seq, j in jobs.items():
            if j["stage"] != len(STAGES) - 1:
                errors.append(f"job_seq={seq} (id={j['id']}) ends at {STAGES[j['stage']]}")
    return errors, len(jobs)


def cmd_check(args):
    lines = cdfg_lines(args.log)
    errors, njobs = check_trace(lines, args.complete)
    if errors:
        for e in errors[:20]:
            print(f"[cdfg_check] {args.log}: {e}")
        print(f"[cdfg_check] FAIL: {len(errors)} error(s) in {len(lines)} lines")
        return 1
    print(f"[cdfg_check] PASS: {len(lines)} lines, {njobs} jobs"
          f"{', all complete' if args.complete else ''}")
    return 0


def cmd_lines(args):
    for line in cdfg_lines(args.log):
        print(SUFFIX_RE.sub("", line) if args.strip else line)
    return 0


def cmd_events(args):
    lines = cdfg_lines(args.log)
    errors, _ = check_trace(lines, complete=True)
    if errors:
        for e in errors[:20]:
            print(f"[cdfg_report] {args.log}: {e}", file=sys.stderr)
        sys.exit(f"[cdfg_report] trace check failed ({len(errors)} error(s)); nothing written")
    events, jobs = parse_events(args.log)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    events_csv = out_dir / (args.events_csv or "events.csv")
    latency_csv = out_dir / (args.latency_csv or "latency.csv")

    with open(events_csv, "w") as f:
        f.write("event,cycle,hartid,id,rd,op,lat,engine_lat\n")
        for r in events:
            f.write(f"{r['event']},{r['cycle']},0,{r['id']},{r['rd']},"
                    f"{r['op']},{r['lat']},{r['engine_lat']}\n")
    print(f"[cdfg_report] wrote {len(events)} event rows -> {events_csv}")

    # per-job latency summary. The engine's `id` is the scoreboard transaction
    # id, which the core REUSES as instructions retire, so a dict keyed by id
    # alone would collide. Correlate via the ordered event stream: remember the
    # most recent ACCEPT for each id, and attribute each DONE's engine_lat to
    # that (op, lat).
    by_op = defaultdict(list)
    last_accept = {}  # id -> (op, lat, accept_cycle)
    for r in events:
        if r["event"] == "ACCEPT" and r["op"]:
            last_accept[r["id"]] = (r["op"], r["lat"], r["cycle"])
        elif r["event"] == "DONE" and r["engine_lat"] != "" and r["id"] in last_accept:
            op, lat, _ = last_accept[r["id"]]
            by_op[(op, lat)].append(int(r["engine_lat"]))
    with open(latency_csv, "w") as f:
        f.write("op,lat,engine_lat,queue_wait,end_to_end,n\n")
        for jid, j in sorted(jobs.items()):
            op = j.get("op", "?")
            lat = j.get("lat", "")
            eng = j.get("engine_lat", "")
            qw = (j["dispat"] - j["accept"]) if ("dispat" in j and "accept" in j) else ""
            e2e = (j["result"] - j["accept"]) if ("result" in j and "accept" in j) else ""
            f.write(f"{op},{lat},{eng},{qw},{e2e},1\n")
        # aggregated means
        f.write("# aggregated (op,lat,mean_engine_lat,n)\n")
        for (op, lat), vals in sorted(by_op.items(), key=lambda kv: (str(kv[0][0]), kv[0][1])):
            f.write(f"# {op},{lat},{sum(vals)/len(vals):.1f},{len(vals)}\n")
    print(f"[cdfg_report] wrote latency summary -> {latency_csv}")
    # brief stdout summary
    for (op, lat), vals in sorted(by_op.items(), key=lambda kv: (str(kv[0][0]), kv[0][1])):
        print(f"  {op:10s} lat={lat}  engine_lat mean={sum(vals)/len(vals):.1f}  n={len(vals)}")


def _symbol_addr(elf, symbol):
    nm = shutil_which_nm()
    res = subprocess.run([nm, "-n", str(elf)], capture_output=True, text=True)
    for line in res.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[2] == symbol:
            return int(parts[0], 16)
    return None


def shutil_which_nm():
    riscv = Path("/home/tt/cva6toolchain")
    cand = riscv / "bin" / "riscv-none-elf-nm"
    if cand.exists():
        return str(cand)
    return "riscv-none-elf-nm"


def cmd_overlap(args):
    base = _symbol_addr(args.elf, args.symbol)
    if base is None:
        print(f"[cdfg_report] ERROR: symbol '{args.symbol}' not found in {args.elf}",
              file=sys.stderr)
        return 1
    # read up to args.count words from the commit trace at base, base+4, ...
    last = {}
    with open(args.trace, errors="replace") as f:
        for line in f:
            m = MEM_RE.search(line)
            if not m:
                continue
            addr = int(m.group(1), 16)
            val = int(m.group(2), 16)
            if base <= addr < base + 4 * args.count:
                last[addr] = val  # keep the last write (the stored delta)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / (args.out_csv or "overlap.csv")
    # K labels mirror autoisa_direct_ci_overlap.S results[]
    k_labels = [0, 1, 2, 4, 8, 16, 32, "producer_only"]
    with open(out, "w") as f:
        f.write("index,K,total_cycles\n")
        for i in range(args.count):
            addr = base + 4 * i
            val = last.get(addr)
            k = k_labels[i] if i < len(k_labels) else i
            f.write(f"{i},{k},{val if val is not None else ''}\n")
    print(f"[cdfg_report] wrote overlap sweep -> {out}")
    for i in range(min(args.count, len(k_labels))):
        val = last.get(base + 4 * i)
        if val is not None:
            print(f"  K={k_labels[i]!s:>13}  T={val} cycles")
    return 0


def main():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    pe = sub.add_parser("events", help="parse [cdfg] event lines -> events.csv + latency.csv")
    pe.add_argument("log", help="sim log (.log.iss) containing [cdfg] lines")
    pe.add_argument("events_csv", nargs="?", help="output events.csv name")
    pe.add_argument("latency_csv", nargs="?", help="output latency.csv name")
    pe.add_argument("--out-dir", default="results/autoisa_direct_ci")

    po = sub.add_parser("overlap", help="parse overlap results[] -> overlap.csv")
    po.add_argument("elf", help="test .o / .elf (for nm symbol lookup)")
    po.add_argument("trace", help="commit-trace .log (mem <addr> <val> lines)")
    po.add_argument("out_csv", nargs="?", help="output overlap.csv name")
    po.add_argument("--symbol", default="results")
    po.add_argument("--count", type=int, default=8)
    po.add_argument("--out-dir", default="results/autoisa_direct_ci")

    pc = sub.add_parser("check", help="check the cdfg_id / job_seq fields of a trace")
    pc.add_argument("log", help="log with [cdfg] lines (core .log.iss or testbench log)")
    pc.add_argument("--complete", action="store_true",
                    help="also require every job complete and id pairing = job_seq pairing")

    pl = sub.add_parser("lines", help="print the [cdfg] lines, split lines rejoined")
    pl.add_argument("log")
    pl.add_argument("--strip", action="store_true", help="drop the cdfg_id / job_seq suffix")

    args = p.parse_args()
    if args.cmd == "events":
        cmd_events(args)
    elif args.cmd == "overlap":
        sys.exit(cmd_overlap(args))
    elif args.cmd == "check":
        sys.exit(cmd_check(args))
    elif args.cmd == "lines":
        sys.exit(cmd_lines(args))


if __name__ == "__main__":
    main()
