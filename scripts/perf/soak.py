#!/usr/bin/env python3
"""Exercise an interactive shell and its machine output store in linked runs."""

import argparse
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import time

import perfharness


def validate_script(actions):
    if not isinstance(actions, list) or not actions:
        raise ValueError("script must be a nonempty array")
    for action in actions:
        if (not isinstance(action, dict) or set(action) != {"type", "input"} or
                action["type"] not in ("keys", "machine") or
                not isinstance(action["input"], str) or not action["input"]):
            raise ValueError("each action needs a known type and nonempty input")
    return len(actions)


def validate_duration(duration):
    if not math.isfinite(duration) or duration <= 0:
        raise ValueError("duration must be finite and positive")


def run_input(text, number):
    return text.replace("{run}", str(number))


def next_run(root):
    for number in range(1, 5):
        path = root / f"run-{number}.json"
        if not path.exists():
            if any((root / f"run-{later}.json").exists() for later in range(number + 1, 5)):
                raise ValueError("run sequence has a gap")
            return number
        data = json.loads(path.read_text(encoding="utf-8"))
        if data.get("run") != number or data.get("complete") is not True:
            raise ValueError(f"run {number} is incomplete")
    raise ValueError("four runs already exist")


def directory_size(root):
    if not root.exists():
        return 0, 0
    files = [path for path in root.rglob("*") if path.is_file() and not path.is_symlink()]
    return len(files), sum(path.stat().st_size for path in files)


def history_count(text):
    position = 0
    count = 0
    while position < len(text):
        end = text.find("\n", position)
        if end < 0:
            raise ValueError("incomplete history header")
        header = text[position:end]
        if re.fullmatch(r"#nshell-history schema_version=[0-9]+", header):
            position = end + 1
            continue
        prefixes = ("# nshell-history-v2 ", "# nshell-history-v3 ")
        prefix = next((item for item in prefixes if header.startswith(item)), None)
        length = header[len(prefix):] if prefix else ""
        if not length.isascii() or not length.isdecimal():
            raise ValueError("invalid history header")
        position = end + 1 + int(length)
        if position >= len(text) or text[position] != "\n":
            raise ValueError("incomplete history record")
        position += 1
        count += 1
    return count


def verdict(reports):
    if len(reports) != 4 or any(not report.get("complete") or
                                report.get("elapsed_seconds", 0) < 21600 or
                                not report.get("end_rss_kb") for report in reports):
        return "incomplete"
    if any(report.get("crashes") != 0 for report in reports):
        return "fail"
    return "pass" if reports[3]["end_rss_kb"] <= reports[0]["end_rss_kb"] * 1.1 else "fail"


def snapshot(root, session):
    history = root / "data/nshell/history"
    content = history.read_bytes() if history.exists() else b""
    count, size = directory_size(root / "cache/nshell/out")
    rss = session.rss_kb()
    if rss is None:
        raise RuntimeError("could not read interactive process RSS")
    return {"rss_kb": rss, "history_count": history_count(content.decode("utf-8")),
            "history_bytes": len(content), "output_files": count, "output_bytes": size}


def run(root, binary, actions, duration):
    validate_script(actions)
    validate_duration(duration)
    root.mkdir(parents=True, exist_ok=True)
    number = next_run(root)
    for part in ("home", "config", "data", "state", "cache", "tmp"):
        (root / part).mkdir(exist_ok=True)
    env = dict(os.environ, HOME=str(root / "home"), XDG_CONFIG_HOME=str(root / "config"),
               XDG_DATA_HOME=str(root / "data"), XDG_STATE_HOME=str(root / "state"),
               XDG_CACHE_HOME=str(root / "cache"), TMPDIR=str(root / "tmp"),
               NSHELL_AI_COMMAND="/nonexistent", NSHELL_PROMPT="SOAK_PROMPT> ", TERM="xterm-256color")
    session = perfharness.Session([str(binary)], root, env)
    complete = False
    end_rss = None
    samples = 0
    start_time = time.monotonic()
    sample_path = root / f"run-{number}.jsonl"
    if sample_path.exists():
        session.close()
        raise ValueError("sample file already exists")
    try:
        session.wait_for(session.prompt_frame_after(b"SOAK_PROMPT> "), 0, 60)
        start_time = time.monotonic()
        with sample_path.open("x", encoding="utf-8") as stream:
            while time.monotonic() - start_time < duration:
                for action in actions:
                    before = time.monotonic_ns()
                    key_latencies = []
                    if action["type"] == "keys":
                        for byte in run_input(action["input"], number).encode("utf-8"):
                            start, sent_ns = session.send(bytes([byte]))
                            predicate = session.prompt_frame_after(b"SOAK_PROMPT> ") if byte in (10, 13) else session.frame_after
                            finished_ns = session.wait_for(predicate, start, 60)
                            key_latencies.append((finished_ns - sent_ns) / 1e6)
                            session.data.clear()
                            session.answered = 0
                    else:
                        result = subprocess.run([str(binary), "--json", "--command", run_input(action["input"], number)],
                                                cwd=root, env=env, capture_output=True, timeout=60, check=True)
                        envelope = json.loads(result.stdout)
                        if not envelope.get("ok") or not envelope.get("stdout", {}).get("path"):
                            raise RuntimeError("machine command did not save output")
                    latency = (time.monotonic_ns() - before) / 1e6
                    sample = snapshot(root, session)
                    sample.update(elapsed_seconds=time.monotonic() - start_time,
                                  action=action["type"], latency_ms=latency)
                    if key_latencies:
                        sample["key_latencies_ms"] = key_latencies
                    stream.write(json.dumps(sample) + "\n")
                    stream.flush()
                    samples += 1
                    if time.monotonic() - start_time >= duration:
                        break
        end_rss = session.rss_kb()
        if end_rss is None:
            raise RuntimeError("could not read final RSS")
        complete = True
    finally:
        session.close()
        report = {"run": number, "complete": complete, "samples": samples,
                  "crashes": 0 if complete else None, "end_rss_kb": end_rss,
                  "elapsed_seconds": time.monotonic() - start_time}
        (root / f"run-{number}.json").write_text(json.dumps(report) + "\n", encoding="utf-8")
    reports = [json.loads((root / f"run-{index}.json").read_text(encoding="utf-8"))
               for index in range(1, number + 1)]
    report["verdict"] = verdict(reports)
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--script", type=Path, default=Path(__file__).with_name("soak-script.json"))
    parser.add_argument("--seconds", type=float, default=21600)
    args = parser.parse_args()
    try:
        result = run(args.root.resolve(), args.binary.resolve(),
                     json.loads(args.script.read_text(encoding="utf-8")), args.seconds)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        return 1
    print(json.dumps(result))
    return {"pass": 0, "fail": 1, "inconclusive": 3, "incomplete": 3}[result["verdict"]]


if __name__ == "__main__":
    sys.exit(main())
