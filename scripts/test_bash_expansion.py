#!/usr/bin/env python3
"""Compare bare-line expansion with the pinned bash and ratchet known differences."""

import itertools
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

EXPRESSIONS = ["$X", '"$X"', "${X:-fallback}", "${X:=fallback}", "${X:?}", "${X:+alternate}",
               "${#X}", "${X#a*}", "${X##a*}", "${X%z*}", "${X%%z*}",
               "${X/a/b}", "{a,b}c", "~", "$((2+3*4))", "$(printf value)"]
VALUES = [None, "", "abcxyz", "alpha beta"]
TABLE = Path(__file__).with_name("bash-expansion-known-differences.json")


def difference_problem(reference, actual, expected):
    if expected is None:
        return None if reference == actual else "new difference"
    if reference == actual:
        return "known difference has resolved"
    if not expected.get("reason") or expected.get("bash") != reference or expected.get("nshell") != actual:
        return "known difference changed"
    return None


def normalize_output(output, script):
    return output.replace(str(script), "$SCRIPT")


def error_result(status, stdout, stderr):
    return [status, bool(stdout or stderr)]


def collect():
    binary = Path(os.environ["NSHELL_BIN"])
    bash = Path(os.environ["NSHELL_SPEC_BIN_DIR"]) / "bash"
    if not binary.is_file() or not bash.is_file():
        raise ValueError("NSHELL_BIN and NSHELL_SPEC_BIN_DIR must point to built programs")
    directory = Path(tempfile.mkdtemp(prefix="nshell-bash-diff-"))
    print(f"difference scratch directory: {directory}", file=sys.stderr)
    script = directory / "case.nsh"
    for expression, value in itertools.product(EXPRESSIONS, VALUES):
        env = dict(os.environ)
        env.pop("X", None)
        if value is not None:
            env["X"] = value
        command = f"printf '<%s>\\n' {expression}"
        script.write_text(command + "\n", encoding="utf-8")
        reference = subprocess.run([str(bash), "-c", command], env=env, capture_output=True, timeout=15)
        actual = subprocess.run([str(binary), str(script)], env=env, capture_output=True, timeout=15)
        if expression == "${X:?}" and value in (None, ""):
            bash_result = error_result(reference.returncode, reference.stdout, reference.stderr)
            nshell_result = error_result(actual.returncode, actual.stdout, actual.stderr)
        else:
            bash_result = [reference.returncode, reference.stdout.decode("utf-8", "replace")]
            nshell_result = [actual.returncode, normalize_output(actual.stdout.decode("utf-8", "replace"), script)]
        yield {"expression": expression, "value": value, "bash": bash_result, "nshell": nshell_result}


class BashExpansionTests(unittest.TestCase):
    def test_shared_expansions(self):
        table = json.loads(TABLE.read_text(encoding="utf-8"))
        expected = {(row["expression"], row["value"]): row for row in table}
        self.assertEqual(len(expected), len(table), "duplicate known differences")
        seen = set()
        for row in collect():
            key = (row["expression"], row["value"])
            with self.subTest(expression=key[0], value=key[1]):
                self.assertIsNone(difference_problem(row["bash"], row["nshell"], expected.get(key)), row)
            seen.add(key)
        self.assertFalse(set(expected) - seen, "known differences refer to missing cases")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--record":
        rows = [row for row in collect() if row["bash"] != row["nshell"]]
        Path(sys.argv[2]).write_text(json.dumps(rows, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"differences={len(rows)}")
    else:
        unittest.main()
