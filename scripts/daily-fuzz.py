#!/usr/bin/env python3
"""Run the parser, reader and line-editor fuzz loops in the configured development shell."""

import argparse
import datetime
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("nfr", ROOT / "scripts/measure-nfr-07-09.py")
nfr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nfr)


def source(seed, count):
    if not 0 < seed < 2**32 or count <= 0:
        raise ValueError("seed must be a nonzero 32-bit integer and count positive")
    return nfr.lisp_fuzz_source(seed, count, {"reader", "scanner", "input-state"})


def success(status, output, seed, count):
    markers = re.findall(r"^NFR08_COUNTS reader=(\d+) scanner=(\d+) input_state=(\d+) seed=(\d+)$", output, re.MULTILINE)
    return status == 0 and markers == [(str(count), str(count), str(count), str(seed))]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", type=int, default=int(datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%d")))
    parser.add_argument("--count", type=int, default=100000)
    parser.add_argument("--timeout", type=float, default=1800)
    args = parser.parse_args()
    try:
        program = source(args.seed, args.count)
        if args.timeout <= 0:
            raise ValueError("timeout must be positive")
    except ValueError as error:
        parser.error(str(error))
    with tempfile.TemporaryDirectory(prefix="nshell-daily-fuzz-") as directory:
        runner = Path(directory) / "fuzz.lisp"
        runner.write_text(program, encoding="utf-8")
        env = dict(os.environ, NSHELL_ROOT=str(ROOT))
        try:
            result = subprocess.run(["sbcl", "--script", str(runner)], env=env,
                                    capture_output=True, text=True, timeout=args.timeout)
        except subprocess.TimeoutExpired:
            print(f"fuzz timed out: seed={args.seed} count={args.count}", file=sys.stderr)
            return 1
        print(result.stdout, end="")
        print(result.stderr, end="", file=sys.stderr)
        return 0 if success(result.returncode, result.stdout, args.seed, args.count) else 1


if __name__ == "__main__":
    sys.exit(main())
