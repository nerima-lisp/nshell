#!/usr/bin/env python3
"""Exercise four short linked runs using the built nshell binary."""

import json
import os
from pathlib import Path
import subprocess
import sys

def main():
    root = Path(os.environ["NSHELL_SOAK_TEST_ROOT"])
    binary = os.environ["NSHELL_BIN"]
    script = Path(__file__).with_name("soak.py")
    actions = json.loads(script.with_name("soak-script.json").read_text())
    for action in actions:
        if action["type"] == "machine":
            action["input"] = "sleep 2; " + action["input"]
    root.mkdir(parents=True, exist_ok=True)
    slow_script = root / "script.json"
    slow_script.write_text(json.dumps(actions))
    last_history = last_output = 0
    for number in range(1, 5):
        result = subprocess.run([sys.executable, "-B", str(script), "--root", str(root),
                                 "--binary", binary, "--seconds", "5", "--script", str(slow_script)],
                                capture_output=True, text=True, timeout=180)
        assert result.returncode == 3, (result.returncode, result.stdout, result.stderr)
        report = json.loads(result.stdout)
        assert report["run"] == number and report["complete"] and report["verdict"] == "incomplete", report
        samples = [json.loads(line) for line in (root / f"run-{number}.jsonl").read_text().splitlines()]
        assert {row["action"] for row in samples} == {"keys", "machine"}
        assert all(row["rss_kb"] > 0 and row["latency_ms"] >= 0 for row in samples)
        assert all(row.get("key_latencies_ms") for row in samples if row["action"] == "keys")
        end = samples[-1]
        assert end["history_count"] > last_history
        sessions = [path for path in (root / "cache/nshell/out").rglob("s_*") if path.is_dir()]
        assert len(sessions) < 50, len(sessions)
        assert end["output_bytes"] >= last_output > 0 or (number == 1 and end["output_bytes"] > 0), (last_output, end)
        last_history, last_output = end["history_count"], end["output_bytes"]
        print(f"run={number} samples={len(samples)} history={last_history} output_bytes={last_output} sessions={len(sessions)}", flush=True)


if __name__ == "__main__":
    main()
