#!/usr/bin/env python3
"""Tests of how perfharness.py records metrics it cannot measure.

A fake nshell (a bash script that prints the prompt and a frame end) stands in
for the binary, so no nshell build is needed. Needs a PTY.

Run: python3 -B scripts/perf/test_perfharness.py
"""

from __future__ import annotations

import argparse
import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import perfharness  # noqa: E402
import perfstats  # noqa: E402

FAKE_NSHELL = r"""#!/bin/bash
case "${1-}" in
  --json) %(json)s ;;
  -c|--command) exit 0 ;;
esac
printf '%%s\033[0 q' "$NSHELL_PROMPT"
while IFS= read -r -n1 _; do printf 'NSHELL_P07_RECORD_\033[0 q'; done
"""
JSON_USAGE_ERROR = "printf 'Usage: nshell [OPTIONS]\\n' >&2; exit 1"
JSON_GARBLED = "printf 'not json\\n'; exit 0"
JSON_SLOW = "sleep 5; exit 0"
JSON_OK = "printf '{\"ok\":true}\\n'; exit 0"


def fake_binary(directory: Path, json_action: str, name: str = "nshell") -> Path:
    path = directory / name
    path.write_text(FAKE_NSHELL % {"json": json_action}, encoding="utf-8")
    path.chmod(0o755)
    return path


def harness_args(binary: Path, candidate: Path | None = None) -> argparse.Namespace:
    # Startup only: one warm-up and one measured block.
    return argparse.Namespace(a=str(binary), b=str(candidate or binary), startup_blocks=1, key_blocks=0, path_key_blocks=0,
                              keys=2, warmup_keys=0, tab_blocks=0, tab_samples=1, prompt_blocks=0,
                              prompt_samples=1)


def judged_rows(raw: dict) -> dict:
    report = perfstats.build_report(raw, None, None, [], None)
    return {row["metric"]: row for row in report["rows"] if row["stat"] == "median"}


class ColdAndJsonTests(unittest.TestCase):
    def test_cold_launcher_copies_a_separate_core(self):
        root = Path(tempfile.mkdtemp(prefix="cold-launcher-test-"))
        print(f"cold launcher test directory: {root}")
        core = root / "original.core"
        core.write_bytes(b"separate core")
        inner = root / "nshell-inner"
        inner.write_text(f'#!/bin/sh\nexec sbcl --core "{core}" "$@"\n', encoding="utf-8")
        wrapper = root / "nshell-wrapper"
        wrapper.write_text(f'#!/bin/sh\nexec -a "$0" "{inner}" "$@"\n', encoding="utf-8")
        launcher = perfharness.ColdLauncher(wrapper, root)
        with mock.patch.object(perfharness, "uncached_copy", side_effect=lambda src, dst: dst.write_bytes(src.read_bytes())), \
             mock.patch.object(perfharness, "resident_fraction", return_value=0.0):
            self.assertEqual(launcher.prepare(), 0.0)
        self.assertEqual(launcher.core_copy.read_bytes(), core.read_bytes())
        inner_copy = launcher.root / "nshell-wrapped"
        self.assertIn(str(launcher.core_copy), inner_copy.read_text(encoding="utf-8"))
        self.assertIn(str(inner_copy), launcher.launcher.read_text(encoding="utf-8"))

    def test_cold_launcher_copies_a_standalone_macho(self):
        root = Path(tempfile.mkdtemp(prefix="cold-launcher-test-"))
        print(f"cold launcher test directory: {root}")
        executable = root / "nshell-executable"
        executable.write_bytes(b"\xcf\xfa\xed\xfe" + b"embedded core")
        wrapper = root / "nshell-wrapper"
        wrapper.write_text(f'#!/bin/sh\nexec -a "$0" "{executable}" "$@"\n', encoding="utf-8")
        launcher = perfharness.ColdLauncher(wrapper, root)
        with mock.patch.object(perfharness, "uncached_copy", side_effect=lambda src, dst: dst.write_bytes(src.read_bytes())), \
             mock.patch.object(perfharness, "resident_fraction", return_value=0.0):
            self.assertEqual(launcher.prepare(), 0.0)
        self.assertEqual(launcher.core_copy.read_bytes(), executable.read_bytes())
        self.assertTrue(os.access(launcher.core_copy, os.X_OK))
        self.assertIn(str(launcher.core_copy), launcher.launcher.read_text(encoding="utf-8"))

    def test_cold_launcher_rejects_unknown_binary_format(self):
        root = Path(tempfile.mkdtemp(prefix="cold-launcher-test-"))
        print(f"cold launcher test directory: {root}")
        executable = root / "unknown"
        executable.write_bytes(b"\x00--core /invalid\x00")
        wrapper = root / "nshell-wrapper"
        wrapper.write_text(f'#!/bin/sh\nexec -a "$0" "{executable}" "$@"\n', encoding="utf-8")
        with self.assertRaisesRegex(perfharness.HarnessError, "unsupported inner executable format"):
            perfharness.ColdLauncher(wrapper, root)

    def test_cold_setup_failure_and_garbled_json_are_inconclusive(self):
        # The fake is not a Nix wrapper, so the cold launcher cannot be built;
        # its --json prints non-JSON. Neither proves the feature is absent.
        with tempfile.TemporaryDirectory() as directory:
            raw = perfharness.run(harness_args(fake_binary(Path(directory), JSON_GARBLED)))
        self.assertNotIn("fatal_error", raw)
        rows = judged_rows(raw)
        cold = rows["startup.interactive_cold"]
        self.assertEqual(cold["verdict"], "inconclusive", cold)
        self.assertIn("exec -a", cold["reason"])
        json_row = rows["startup.json_command_true"]
        self.assertEqual(json_row["verdict"], "inconclusive", json_row)
        self.assertIn("JSON", json_row["reason"])
        self.assertEqual(rows["startup.command_true"]["groups"], {"A": 2, "B": 2})

    def test_json_usage_error_is_unsupported_with_reason(self):
        with tempfile.TemporaryDirectory() as directory:
            raw = perfharness.run(harness_args(fake_binary(Path(directory), JSON_USAGE_ERROR)))
        json_row = judged_rows(raw)["startup.json_command_true"]
        self.assertEqual(json_row["verdict"], "n/a", json_row)
        self.assertIn("usage error", json_row["reason"])

    def test_measurement_failure_on_one_arm_outweighs_unsupported_on_the_other(self):
        # Arm A rejects --json (an older binary); arm B prints non-JSON, which
        # is a measurement failure and must not be hidden behind A's n/a.
        with tempfile.TemporaryDirectory() as directory:
            base = fake_binary(Path(directory), JSON_USAGE_ERROR, "nshell-a")
            cand = fake_binary(Path(directory), JSON_GARBLED, "nshell-b")
            raw = perfharness.run(harness_args(base, cand))
        json_row = judged_rows(raw)["startup.json_command_true"]
        self.assertEqual(json_row["verdict"], "inconclusive", json_row)
        self.assertIn("JSON", json_row["reason"])


class JsonProbeTests(unittest.TestCase):
    def probe(self, action: str, timeout: float = perfharness.COMMAND_TIMEOUT):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "work").mkdir()
            return perfharness.json_support(fake_binary(root, action), {"work": root / "work"}, root, timeout)

    def test_supported(self):
        self.assertIsNone(self.probe(JSON_OK))

    def test_usage_error_is_unsupported(self):
        self.assertIn("usage error", self.probe(JSON_USAGE_ERROR))

    def test_garbled_output_is_a_measurement_failure(self):
        with self.assertRaises(perfharness.HarnessError):
            self.probe(JSON_GARBLED)

    def test_timeout_is_a_measurement_failure(self):
        with self.assertRaises(perfharness.HarnessError):
            self.probe(JSON_SLOW, timeout=0.5)

    def test_other_nonzero_exit_is_a_measurement_failure(self):
        with self.assertRaises(perfharness.HarnessError):
            self.probe("printf 'boom\\n' >&2; exit 1")


class LargeHistoryFixtureTests(unittest.TestCase):
    def test_measurement_fixtures_use_current_history_and_output_versions(self):
        root = Path(tempfile.mkdtemp(prefix="perf-schema-test-"))
        print(f"performance schema test directory: {root}")
        with mock.patch.object(perfharness, "BIG_DIR_ENTRIES", 2), \
             mock.patch.object(perfharness, "HISTORY_ENTRIES", 10):
            fixtures = perfharness.make_fixtures(root)
        for key, count in (("history", 10), ("large_history", 100_000)):
            data = fixtures[key].read_bytes()
            self.assertTrue(data.startswith(b"#nshell-history schema_version=4\n"))
            self.assertEqual(data.count(perfharness.HISTORY_PREFIX), count)
        isolation = perfharness.Isolation(root, fixtures["history"])
        version = isolation.home / "cache" / "nshell" / "out" / "VERSION"
        self.assertEqual(version.read_text(encoding="ascii"), "1\n")
        self.assertEqual(version.stat().st_mode & 0o777, 0o600)
        self.assertEqual(version.parent.stat().st_mode & 0o777, 0o700)

    def test_large_history_contains_100000_framed_records(self):
        stream = io.BytesIO()
        with mock.patch.object(Path, "open", return_value=contextlib.nullcontext(stream)):
            perfharness.write_history_fixture(Path("history"), 100_000, schema_header=True)
        data = stream.getvalue()
        self.assertTrue(data.startswith(b"#nshell-history schema_version=4\n"))
        self.assertEqual(data.count(perfharness.HISTORY_PREFIX), 100_000)
        self.assertIn(b"NSHELL_P07_RECORD_99999", data)

    def test_temporary_tree_is_kept_when_requested(self):
        with mock.patch.dict(os.environ, {"NSHELL_PERF_KEEP_TEMP": "1"}), \
             mock.patch.object(perfharness.shutil, "rmtree") as remove:
            perfharness.remove_temporary_tree(Path("/tmp/perf-example"))
            remove.assert_not_called()

    def test_temporary_tree_is_removed_by_default(self):
        with mock.patch.dict(os.environ, {}, clear=True), \
             mock.patch.object(perfharness.shutil, "rmtree") as remove:
            path = Path("/tmp/perf-example")
            perfharness.remove_temporary_tree(path)
            remove.assert_called_once_with(path, ignore_errors=True)


if __name__ == "__main__":
    unittest.main(verbosity=1)
