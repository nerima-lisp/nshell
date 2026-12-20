#!/usr/bin/env python3
"""Judge the six P5 budgets from a perfharness ABBA raw result."""

import argparse
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys

import perfstats

RSS_TOLERANCE = (0.005, 256.0)  # Absorb run-to-run RSS measurement variation in KiB.
QUIET_LOAD_PER_CPU = 0.5

REQUIRED = [
    ("startup.interactive_warm", "startup", "p95"),
    ("startup.interactive_cold", "startup", "p95"),
    *((f"key.{name}", "key", "p99") for name in
      ("bare_1", "bare_200", "bare_1000", "sexp_200", "path_20k")),
    *((f"tab.{name}", "tab", "p99") for name in ("path_small", "path_20k")),
    ("prompt.empty_enter", "prompt", "p95"),
    ("rss.idle_kb", "rss", "median"),
    *((f"rss.peak_kb.{name}", "rss", "median") for name in
      ("bare_1", "bare_200", "bare_1000", "sexp_200", "path_20k")),
]


def validate_accepted_update(old, new):
    for name, entry in new.get("metrics", {}).items():
        previous = old.get("metrics", {}).get(name)
        if previous and (entry.get("stat") != previous.get("stat") or entry.get("unit") != previous.get("unit")):
            raise ValueError(f"{name}: ceiling statistic and unit cannot change")
        if previous and not name.startswith("rss.") and entry["value"] > previous["value"]:
            raise ValueError(f"{name}: timing ceilings can only be lowered")
        if previous is None or entry["value"] > previous["value"]:
            reason = entry.get("increase_reason", "").strip()
            if not reason or (previous and reason == previous.get("increase_reason", "")):
                raise ValueError(f"{name}: a new reason is required for an increased ceiling")


def load_context(raw, cpu_count):
    values = {}
    for key in ("before", "after"):
        match = re.search(r"load averages?:\s*([0-9]+(?:\.[0-9]+)?)", raw.get("uptime", {}).get(key, ""))
        values[key] = float(match.group(1)) if match else None
    limit = cpu_count * QUIET_LOAD_PER_CPU if isinstance(cpu_count, int) and cpu_count > 0 else None
    quiet = limit is not None and all(value is not None and value <= limit for value in values.values())
    return {"before": values["before"], "after": values["after"], "logical_cpus": cpu_count,
            "quiet_limit": limit, "quiet": quiet}


def judge(raw, baseline=None, accepted=None, load=None):
    rows = []
    metrics = raw.get("metrics", [])
    for name, kind, stat in REQUIRED:
        matches = [metric for metric in metrics if metric.get("name") == name]
        row = {"metric": name, "stat": stat}
        rows.append(row)
        entry = baseline.get(name) if baseline is not None else None
        if isinstance(entry, dict) and isinstance(entry.get("base"), (int, float)):
            row["recorded_baseline"] = entry["base"]
        chosen = (accepted or {}).get(name)
        if isinstance(chosen, dict) and isinstance(chosen.get("value"), (int, float)):
            row["accepted_ceiling"] = chosen["value"]
        if len(matches) != 1 or matches[0].get("kind") != kind:
            row.update(verdict="inconclusive", reason="missing, duplicate or wrong-kind metric")
            continue
        metric = matches[0]
        if not isinstance(metric.get("planned_groups_per_arm"), int) or metric["planned_groups_per_arm"] <= 0:
            row.update(verdict="inconclusive", reason="missing sample plan")
            continue
        problem = perfstats.unjudgeable(metric)
        if problem:
            row.update(verdict="inconclusive", reason=problem[1])
            continue
        result = perfstats.bootstrap_difference(perfstats.valid_blocks(metric), stat)
        row.update(result)
        row["verdict"] = ("fail" if result["ci_low"] > 0 else
                          "pass" if result["ci_high"] <= 0 else "inconclusive")
        row["resolved"] = result["ci_high"] <= 0
        superset = name == "startup.interactive_cold" and metric.get("comparable") == "superset"
        if superset:
            row["comparable"] = "superset"
        if baseline is not None:
            ceiling = entry.get("base") if isinstance(entry, dict) else None
            if (not isinstance(ceiling, (int, float)) or not math.isfinite(ceiling) or ceiling <= 0 or
                    entry.get("stat") != stat or entry.get("unit") != metric.get("unit")):
                if superset or row["verdict"] != "fail":
                    row.update(verdict="inconclusive", reason="recorded baseline is missing or incompatible")
            else:
                row["v070_delta_pct"] = (result["cand"] / ceiling - 1) * 100
                if chosen is not None:
                    value = chosen.get("value") if isinstance(chosen, dict) else None
                    if (not isinstance(value, (int, float)) or not math.isfinite(value) or value <= 0 or
                            chosen.get("stat") != stat or chosen.get("unit") != metric.get("unit")):
                        row.update(verdict="inconclusive", reason="accepted ceiling is incompatible")
                        continue
                    row["accepted_ceiling"] = value
                    ceiling = value
                if kind == "rss":
                    row["tolerance_kib"] = max(ceiling * RSS_TOLERANCE[0], RSS_TOLERANCE[1])
                    ceiling += row["tolerance_kib"]
                if superset:
                    row["verdict"] = "pass" if result["cand"] <= ceiling else "inconclusive"
                    row["resolved"] = result["cand"] <= ceiling
                    row["reason"] = "cold executable cools more than the baseline core"
                else:
                    row["verdict"] = "fail" if result["cand"] > ceiling else "pass"
                    row["resolved"] = result["cand"] <= ceiling
                    if row["verdict"] == "fail":
                        row["reason"] = "candidate exceeds the applicable ceiling"
        if kind != "rss" and load is not None and not load["quiet"]:
            row.update(verdict="inconclusive", resolved=False,
                       reason="load exceeds quiet limit or is unavailable")
    if any(row["verdict"] == "fail" for row in rows):
        verdict = "fail"
    elif raw.get("fatal_error") or any(row["verdict"] == "inconclusive" for row in rows):
        verdict = "inconclusive"
    else:
        verdict = "pass"
    return verdict, rows


def check_baseline(binary, recorded_binary=None):
    if recorded_binary is not None and Path(binary).resolve() != Path(recorded_binary).resolve():
        raise ValueError("baseline must be the build recorded in the v0.7.0 baseline")
    result = subprocess.run([str(binary), "--version"], capture_output=True, text=True, timeout=60)
    if result.returncode or not result.stdout.startswith("nshell v0.7.0 "):
        raise ValueError("baseline must report nshell v0.7.0")


def combine_measurement_validity(verdict, report):
    if verdict == "fail":
        return verdict
    if (report.get("inconclusive_reasons") or
            any(row.get("gated") and row.get("verdict") == "inconclusive" for row in report["rows"])):
        return "inconclusive"
    return verdict


def format_table(verdict, rows, load=None):
    lines = [f"Overall: {verdict}"]
    if load is not None:
        lines.append(f"Load average (1 min): before={load['before']}, after={load['after']}, quiet limit={load['quiet_limit']} ({load['logical_cpus']} logical CPUs)")
    lines += ["| Metric | Statistic | v0.7.0 | Accepted ceiling | RSS tolerance KiB | Candidate | v0.7.0 difference | Verdict | Comparison |",
             "|---|---|---:|---:|---:|---:|---:|---|---|"]
    for row in rows:
        comparison = row.get("comparable", "same")
        if comparison == "superset":
            comparison = "superset: executable cools more than the baseline core"
        delta = f"{row['v070_delta_pct']:+.1f}%" if "v070_delta_pct" in row else "-"
        reason = row.get("reason", "")
        if reason:
            comparison = f"{comparison}; {reason}" if row.get("comparable") == "superset" else reason
        lines.append(f"| {row['metric']} | {row['stat']} | {row.get('recorded_baseline', '-')} | "
                     f"{row.get('accepted_ceiling', '-')} | {row.get('tolerance_kib', '-')} | {row.get('cand', '-')} | {delta} | {row['verdict']} | {comparison} |")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", type=Path)
    parser.add_argument("--candidate", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--check-accepted", nargs=2, type=Path, metavar=("OLD", "NEW"))
    parser.add_argument("--noise", type=Path)
    parser.add_argument("--accepted", type=Path, default=Path(__file__).with_name("baseline") / "accepted-v0.9.0.json")
    args = parser.parse_args()
    try:
        if args.check_accepted:
            old, new = (json.loads(path.read_text(encoding="utf-8")) for path in args.check_accepted)
            validate_accepted_update(old, new)
            return 0
        if not (args.base and args.candidate and args.out):
            parser.error("--base, --candidate and --out are required for measurement")
        baseline_path = Path(__file__).with_name("baseline") / "v0.7.0-m4-max.json"
        recorded = json.loads(baseline_path.read_text(encoding="utf-8"))
        check_baseline(args.base, recorded["raw"]["arms"]["A"])
        command = [str(Path(__file__).with_name("compare.sh")), "--out", str(args.out)]
        if args.noise:
            command.extend(["--noise", str(args.noise)])
        result = subprocess.run(command + [str(args.base), str(args.candidate)], check=False)
        if result.returncode not in (0, 1, 3) or not (args.out / "verdict.json").is_file():
            return result.returncode
        baseline = recorded["budget_statistics"]
        raw = json.loads((args.out / "raw.json").read_text(encoding="utf-8"))
        accepted = json.loads(args.accepted.read_text(encoding="utf-8"))["metrics"] if args.accepted.exists() else {}
        load = load_context(raw, os.cpu_count())
        verdict, rows = judge(raw, baseline, accepted, load)
        report = json.loads((args.out / "verdict.json").read_text(encoding="utf-8"))
        verdict = combine_measurement_validity(verdict, report)
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as error:
        print(error, file=sys.stderr)
        return 2
    result = json.dumps({"verdict": verdict, "load": load, "rows": rows, "historical_comparison": report}, indent=2)
    (args.out / "ratchet.json").write_text(result + "\n", encoding="utf-8")
    table = format_table(verdict, rows, load)
    (args.out / "ratchet.txt").write_text(table, encoding="utf-8")
    print(table, end="")
    return {"pass": 0, "fail": 1, "inconclusive": 3}[verdict]


if __name__ == "__main__":
    sys.exit(main())
