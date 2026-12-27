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
import json
import os
import sys
import tempfile
import unittest
from unittest.mock import patch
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


def fake_binary(directory: Path, json_action: str, name: str = "nshell", shape: str = "0") -> Path:
    path = directory / name
    path.write_text((FAKE_NSHELL % {"json": json_action}).replace("[0 q", f"[{shape} q"), encoding="utf-8")
    path.chmod(0o755)
    return path


def harness_args(binary: Path, candidate: Path | None = None) -> argparse.Namespace:
    # Startup only: one warm-up and one measured block.
    return argparse.Namespace(a=str(binary), b=str(candidate or binary), startup_blocks=1, key_blocks=0, path_key_blocks=0,
                              keys=2, warmup_keys=0, tab_blocks=0, tab_samples=1, prompt_blocks=0,
                              prompt_samples=1, extra_series=[], only_extra_series=False, idle_seconds=0.2)


def judged_rows(raw: dict) -> dict:
    report = perfstats.build_report(raw, None, None, [], None)
    return {row["metric"]: row for row in report["rows"] if row["stat"] == "median"}


class ColdAndJsonTests(unittest.TestCase):
    def test_cursor_shapes_finish_frames_from_fake_binary(self):
        directory = Path(tempfile.mkdtemp(prefix="nshell-frame-test-"))
        print(f"frame test directory: {directory}", file=sys.stderr)
        for shape in ("0", "6", "12"):
            with self.subTest(shape=shape):
                binary = fake_binary(directory, JSON_OK, f"nshell-{shape}", shape)
                session = perfharness.Session([str(binary)], directory, dict(os.environ, NSHELL_PROMPT="PROMPT> "))
                try:
                    session.wait_for(session.prompt_frame_after(b"PROMPT> "), 0, 2)
                    self.assertTrue(session.frame_after(0))
                    self.assertTrue(session.frame_showing("PROMPT> ")(0))
                    self.assertEqual(session.frames_between(0, len(session.data)), 1)
                finally:
                    session.close()

    def test_frame_matching_requires_complete_cursor_shape(self):
        session = object.__new__(perfharness.Session)
        session.data = bytearray(b"first\x1b[0 qsecond\x1b[6 ")
        self.assertFalse(session.frame_showing("second")(0))
        session.data.extend(b"q")
        self.assertTrue(session.frame_showing("second")(0))
        self.assertEqual(session.frames_between(0, len(session.data)), 2)
        self.assertFalse(session.frame_showing("first", "second")(0))
        session.data.extend(b"first second\x1b[0 q")
        self.assertTrue(session.frame_showing("first", "second")(0))
        session.data = bytearray(b"\x1b[ q\x1b[6q")
        self.assertFalse(session.frame_after(0))

    def test_cold_requires_less_than_one_percent_resident(self):
        class Launcher:
            launcher = Path("/unused")

            def prepare(self):
                return 0.01

        with patch.object(perfharness, "measure_interactive", return_value={"value": 1}):
            result = perfharness.measure_cold(Launcher(), {}, Path("/unused"))
        self.assertIn("guard_failure", result)

    def test_cold_launcher_distinguishes_script_macho_and_elf(self):
        directory = Path(tempfile.mkdtemp(prefix="nshell-cold-test-"))
        print(f"cold test directory: {directory}", file=sys.stderr)
        for name, header in (("macho", b"\xcf\xfa\xed\xfe"), ("elf", b"\x7fELF")):
            with self.subTest(name=name):
                inner = directory / name
                inner.write_bytes(header + b"--core /wrong\x00path")
                outer = directory / (name + "-wrapper")
                outer.write_text(f'#!/bin/sh\nexec -a "$0" "{inner}" "$@"\n')
                launcher = perfharness.ColdLauncher(outer, directory)
                self.assertEqual(launcher.comparable, "superset")
                self.assertEqual(launcher.core, inner)
                self.assertIn(str(launcher.core_copy), launcher.launcher.read_text())
                direct = perfharness.ColdLauncher(inner, directory)
                self.assertEqual(direct.comparable, "superset")
                self.assertEqual(direct.core, inner)
                self.assertEqual(direct.launcher, direct.core_copy)
        core = directory / "original.core"
        core.write_bytes(b"core")
        inner = directory / "script-inner"
        inner.write_text(f"#!/bin/sh\nexec sbcl --core {core} \"$@\"\n")
        outer = directory / "script-wrapper"
        outer.write_text(f'#!/bin/sh\nexec -a "$0" "{inner}" "$@"\n')
        launcher = perfharness.ColdLauncher(outer, directory)
        self.assertEqual(launcher.comparable, "same")
        self.assertEqual(launcher.core, core)

    def test_cold_launcher_follows_native_delivery_to_uncached_core(self):
        with tempfile.TemporaryDirectory(prefix="nshell-native-cold-") as temporary:
            root = Path(temporary)
            for inner_is_script in (False, True):
                with self.subTest(inner_is_script=inner_is_script):
                    package = root / str(inner_is_script)
                    package.mkdir()
                    core = package / "real-core"
                    core.write_bytes(b"core contents")
                    inner = package / "inner"
                    if inner_is_script:
                        inner.write_text(f"#!/bin/sh\nexec sbcl --core {core} \"$@\"\n")
                    else:
                        inner.write_bytes(b"\x7fELFcore contents")
                    wrapper = package / ".nshell-login-wrapper"
                    wrapper.write_text(f'#!/bin/sh\nexec -a "$0" "{inner}" "$@"\n')
                    binary = package / "nshell"
                    binary.write_bytes(b"\x7fELF\x00" + os.fsencode(wrapper.resolve()) + b"\x00")

                    launcher = perfharness.ColdLauncher(binary, root)
                    self.assertEqual(launcher.comparable, "same" if inner_is_script else "superset")
                    self.assertEqual(launcher.core, core if inner_is_script else inner)
                    outer_copy = launcher.root / "wrapper"
                    relative_wrapper = os.fsencode(os.path.relpath(outer_copy, root / "work")) + b"\0"
                    self.assertIn(relative_wrapper, launcher.launcher.read_bytes())
                    self.assertNotIn(os.fsencode(wrapper.resolve()) + b"\0", launcher.launcher.read_bytes())
                    expected_inner = launcher.root / "nshell-wrapped" if inner_is_script else launcher.core_copy
                    self.assertIn(str(expected_inner), outer_copy.read_text())
                    if inner_is_script:
                        self.assertIn(str(launcher.core_copy), expected_inner.read_text())
                    with patch.object(perfharness, "uncached_copy",
                                      side_effect=lambda source, target: target.write_bytes(source.read_bytes())) as copy, \
                         patch.object(perfharness, "resident_fraction", return_value=0.0):
                        self.assertEqual(launcher.prepare(), 0.0)
                    copy.assert_called_once_with(launcher.core, launcher.core_copy)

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


# A line editor just big enough for the history-command and cd series: it
# redraws the typed line, runs echo, records it and lists directories on Tab.
# With `pager`, a list opens the filter of v0.7.0: it takes pasted text and
# ignores Ctrl-U until Ctrl-G closes it.
FAKE_EDITOR = r"""#!%(python)s
import os, sys, tty
tty.setraw(0)
prompt = os.environ["NSHELL_PROMPT"].encode()
history = os.path.join(os.environ["XDG_DATA_HOME"], "nshell", "history")
END = b"\x1b[0 q"
def write(data):
    os.write(1, data)
line, pending, query, saved = b"", b"", None, 0
write(prompt + END)
while True:
    chunk = os.read(0, 4096)
    if not chunk:
        sys.exit(0)
    pending += chunk
    while pending:
        if pending.startswith(b"\x1b[200~"):
            stop = pending.find(b"\x1b[201~")
            if stop < 0:
                break
            text, pending = pending[6:stop], pending[stop + 6:]
            if query is not None:
                query += text
                if %(command_list)s:
                    names = sorted(os.fsencode(name) for name in os.listdir(os.environ["PATH"]))
                    write(b"search: " + query + b"\r\n" + b"  ".join(
                        [name for name in names if name.startswith(query)][:4]) + END)
                else:
                    write(b"No matches\r\nFilter: " + query + END)
                continue
            line += text
            ghost = b"NSHELL_P07_RECORD_" if line.startswith(b"echo NSHELL") else b""
            write(prompt + line + ghost + END)
            continue
        key, pending = pending[:1], pending[1:]
        if key == b"\x07":
            query = None
            write(prompt + line + END)
        elif key == b"\x13" and %(command_list)s and not line:
            query = b""
            write(b"search: " + END)
        elif query is not None:
            continue
        elif key == b"\x15":
            line = b""
            write(prompt + END)
        elif key == b"\t":
            if %(command_list)s and not line:
                write(b"abbr  agent" + END)
            else:
                directory = os.environ["PATH"] if not line else "."
                write(b"  ".join(sorted(os.fsencode(name) for name in os.listdir(directory))[:%(listed)d]) + END)
            query = b"" if %(pager)s else None
        elif key == b"\r":
            write(prompt + line + END + b"\r\n" + b" ".join(line.split()[1:]) + b"\r\n")
            if %(save)s:
                with open(history, "ab") as stream:
                    stream.write(line + b"\n")
                saved += 1
            line = b""
            write(prompt + END)
"""


def fake_editor(directory: Path, save: str = "True", listed: int = 4, pager: bool = False,
                name: str = "editor", command_list: bool = False) -> Path:
    path = directory / name
    path.write_text(FAKE_EDITOR % {"python": sys.executable, "save": save, "listed": listed, "pager": pager,
                                   "command_list": command_list},
                    encoding="utf-8")
    path.chmod(0o755)
    return path


# Answers the keys of the opt-in series. PER_RECORD seconds are spent for each
# history record on every history operation.
EXTRA_EDITOR = r"""#!%(python)s
import os, select, shutil, subprocess, sys, time, tty
tty.setraw(0)
prompt = os.environ["NSHELL_PROMPT"].encode()
history = os.path.join(os.environ["XDG_DATA_HOME"], "nshell", "history")
records = []
if os.path.exists(history):
    with open(history, "rb") as stream:
        records = [line.split(b'"')[1] for line in stream if line.startswith(b"(:TEXT ")]
END = b"\x1b[0 q"
def write(data):
    os.write(1, data)
def scan():
    time.sleep(%(per_record)r * len(records))
def prompt_hooks():
    if %(hooks)r:
        program = shutil.which("direnv")
        if program:
            subprocess.check_output([program, "export", "json"])
def redraw():
    if line.startswith(b"perf-lookup") and shutil.which(os.fsdecode(line)):
        time.sleep(%(lookup)r)
    write(b"\r\x1b[2K" + prompt + line + END)
line, pending, search = b"", b"", False
# nshell's rule: Ctrl-U leaves an empty line that gets no suggestion, a paste on
# such a line carries that over, and typing ends it.
suppressed = None
prompt_hooks()
write(prompt + END)
while True:
    %(idle)s
    chunk = os.read(0, 4096)
    if not chunk:
        sys.exit(0)
    pending += chunk
    while pending:
        if pending.startswith(b"\x1b[200~"):
            stop = pending.find(b"\x1b[201~")
            if stop < 0:
                break
            carried = suppressed == line
            line, pending = pending[6:stop], pending[stop + 6:]
            suppressed = line if carried else None
            write(line + END)
            if line == b"cat small/uniq" and not carried:
                # The suggestion worker answers in a later frame.
                time.sleep(%(worker)r)
                write(line + b"ue-target.txt" + END)
            elif line == b"echo n" and not carried:
                matching = [record for record in records if record.lower().startswith(line)]
                if matching and len(matching) == len(records) and not any(record.startswith(line) for record in matching):
                    write(line + matching[-1][len(line):] + END)
            continue
        if pending.startswith(b"\x1b[A"):
            pending = pending[3:]
            scan()
            write(records[-1] + END)
        elif pending.startswith(b"\x1bt"):
            pending = pending[2:]
            write(b" ".join(os.fsencode(name) for name in sorted(os.listdir("."))) + END)
        else:
            key, pending = pending[:1], pending[1:]
            if key == b"\x12":
                search = True
                scan()
                write(b"search: \r\n" + records[-1] + END)
            elif key in (b"\x07", b"\x15"):
                if key == b"\x15" and line:
                    suppressed = b""
                search, line = False, b""
                write(prompt + END)
            elif key == b"\x03":
                suppressed = b"" if line and suppressed == line else None
                line = b""
                write(b"\r\n" + prompt + END)
            elif key == b"\r":
                scan()
                output = b" ".join(line.split()[1:])
                prompt_hooks()
                line = b""
                write(b"\r\n" + output + b"\r\n" + prompt + END)
            elif search:
                scan()
                write(b"search: " + key + END)
            else:
                if key != b"\x7f":
                    suppressed = None
                line = line[:-1] if key == b"\x7f" else line + key
                redraw()
"""


def extra_editor(directory: Path, per_record: float = 0.0, idle: str = "pass", name: str = "extra",
                 worker: float = 0.0, lookup: float = 0.0, hooks: bool = True) -> Path:
    path = directory / name
    path.write_text(EXTRA_EDITOR % {"python": sys.executable, "per_record": per_record, "idle": idle,
                                    "worker": worker, "lookup": lookup, "hooks": hooks},
                    encoding="utf-8")
    path.chmod(0o755)
    return path


class HistoryAndCdSeriesTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.work = self.root / "work"
        self.work.mkdir()
        self.history = self.root / "history"
        perfharness.write_history_fixture(self.history, 3, schema_header=True)

    def test_series_are_added_after_the_existing_ones_and_stay_ungated(self):
        history_variants = [(name, 3, vary) for name, _, vary in perfharness.HISTORY_COMMAND_VARIANTS]
        cd_variants = [(name, count) for (name, _), count in zip(perfharness.CD_TAB_VARIANTS, (16, 24))]
        args = harness_args(fake_editor(self.root))
        args.startup_blocks, args.tab_blocks, args.prompt_blocks = 0, 1, 1
        with patch.object(perfharness, "HISTORY_COMMAND_VARIANTS", history_variants), \
             patch.object(perfharness, "CD_TAB_VARIANTS", cd_variants), \
             patch.object(perfharness, "TAB_VARIANTS", []), \
             patch.object(perfharness, "BIG_DIR_ENTRIES", 2), \
             patch.object(perfharness, "json_support", return_value=None):
            raw = perfharness.run(args)
        self.assertNotIn("fatal_error", raw)
        added = ["prompt.new_command_h10k", "prompt.new_command_h90k", "prompt.new_command_h100k",
                 "prompt.repeat_command_h10k", "tab.cd_1k", "tab.cd_10k"]
        metrics = raw["metrics"]
        self.assertEqual([metric["name"] for metric in metrics][-7:], ["prompt.empty_enter", *added])
        report = perfstats.build_report(raw, None, None, [], None)
        rows = [row for row in report["rows"] if row["metric"] in added]
        self.assertEqual({row["metric"] for row in rows}, set(added))
        for row in rows:
            self.assertFalse(row["gated"], row)
            self.assertEqual(row["verdict"], "info", row)
            self.assertEqual(row["groups"], {"A": 2, "B": 2}, row)
        noise = perfstats.build_noise(raw, [])
        for key in [*noise["metrics"], *noise["missing"]]:
            self.assertNotIn(key.split("|")[0], added)

    def test_unsaved_command_is_a_guard_failure(self):
        fixtures = {"work": self.work, "history": self.history}
        result = perfharness.run_history_command_session(
            fake_editor(self.root, save="False"), fixtures, self.root, True, 0, 1)
        self.assertIn("history file", result["guard_failure"])

    def test_every_new_command_must_reach_the_history_file(self):
        fixtures = {"work": self.work, "history": self.history}
        first_only = fake_editor(self.root, save="saved == 0")
        result = perfharness.run_history_command_session(first_only, fixtures, self.root, True, 1, 2)
        self.assertIn("2 of 3", result["guard_failure"] or "")
        # A repeated command is saved once.
        result = perfharness.run_history_command_session(first_only, fixtures, self.root, False, 1, 2)
        self.assertIsNone(result["guard_failure"])

    def test_cd_tab_leaves_the_filter_that_ignores_ctrl_u(self):
        with patch.object(perfharness, "CD_TAB_VARIANTS", [("tab.cd_1k", 16)]):
            directory = perfharness.make_cd_fixtures(self.root)[16]
        with patch.object(perfharness, "COMMAND_TIMEOUT", 3.0):
            result = perfharness.run_cd_tab_session(fake_editor(self.root, pager=True), directory, self.root, 1, 2)
        self.assertEqual(len(result["values"]), 2)

    def judge_exit_codes(self, metrics: list) -> tuple[int, int, dict]:
        """Exit codes of `noise` and `judge` for METRICS beside one healthy gated metric, and the noise file."""
        healthy = perfharness.Metric("prompt.empty_enter", "prompt", "ms", 1)
        healthy.new_block()
        for arm in ("A", "B"):
            healthy.add(arm, [1.0, 1.0])
        raw, noise = self.root / "raw.json", self.root / "noise.json"
        raw.write_text(json.dumps({"arms": {"A": "a", "B": "b"}, "metrics": [healthy.data, *metrics]}))
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            noise_code = perfstats.main(["noise", str(raw), "--out", str(noise)])
            judge_code = perfstats.main(["judge", str(raw), "--json", str(self.root / "verdict.json"),
                                         "--table", str(self.root / "verdict.txt")])
        return noise_code, judge_code, json.loads(noise.read_text())

    def test_failed_series_cannot_end_as_success(self):
        failure = perfharness.HarnessError("no frame")
        args = harness_args(fake_editor(self.root))
        args.startup_blocks, args.tab_blocks, args.prompt_blocks = 0, 1, 1
        with patch.object(perfharness, "HISTORY_COMMAND_VARIANTS",
                          [(name, 3, vary) for name, _, vary in perfharness.HISTORY_COMMAND_VARIANTS]), \
             patch.object(perfharness, "CD_TAB_VARIANTS", [("tab.cd_1k", 16), ("tab.cd_10k", 24)]), \
             patch.object(perfharness, "TAB_VARIANTS", []), \
             patch.object(perfharness, "BIG_DIR_ENTRIES", 2), \
             patch.object(perfharness, "json_support", return_value=None), \
             patch.object(perfharness, "run_history_command_session", side_effect=failure), \
             patch.object(perfharness, "run_cd_tab_session", side_effect=failure):
            raw = perfharness.run(args)
        failed = raw["metrics"][-6:]
        self.assertTrue(all(metric["errors"] for metric in failed))
        for metrics in ([metric] for metric in failed):
            with self.subTest(metric=metrics[0]["name"]):
                noise_code, judge_code, noise = self.judge_exit_codes(metrics)
                self.assertEqual((noise_code, judge_code), (perfstats.EXIT_INCONCLUSIVE,) * 2)
                self.assertFalse(noise["complete"])
                self.assertIn(metrics[0]["name"], " ".join(noise["incomplete_reasons"]))
        guarded = perfharness.Metric("prompt.new_command_h10k", "prompt_history", "ms", 1, required=True)
        guarded.data["guard_failures"].append("A: not saved")
        self.assertEqual(self.judge_exit_codes([guarded.data])[:2], (perfstats.EXIT_INCONCLUSIVE,) * 2)

    def test_failed_informational_series_keeps_its_outcome(self):
        tab = perfharness.Metric("tab.path_small", "tab", "ms", 1)
        tab.data["errors"].append("A block 0: no frame")
        noise_code, judge_code, noise = self.judge_exit_codes([tab.data])
        self.assertEqual((noise_code, judge_code), (perfstats.EXIT_PASS,) * 2)
        self.assertTrue(noise["complete"])

    def test_extra_series_follow_standard_metrics_and_stay_ungated(self):
        args = harness_args(extra_editor(self.root))
        args.startup_blocks, args.tab_blocks, args.prompt_blocks, args.key_blocks = 0, 1, 1, 1
        args.extra_series = ["p4", "p10"]
        with patch.object(perfharness, "HISTORY_COMMAND_VARIANTS", []), \
             patch.object(perfharness, "CD_TAB_VARIANTS", []), \
             patch.object(perfharness, "TAB_VARIANTS", []), \
             patch.object(perfharness, "KEY_SCENARIOS", []), \
             patch.object(perfharness, "json_support", return_value=None), \
             patch.object(perfharness, "HISTORY_OPERATION_SIZES", [("h100", 3)]), \
             patch.object(perfharness, "PICKER_ENTRIES", 4), \
             patch.object(perfharness, "HISTORY_ENTRIES", 3), \
             patch.object(perfharness, "BIG_DIR_ENTRIES", 2):
            raw = perfharness.run(args)
        self.assertNotIn("fatal_error", raw)
        added = [f"hist.{name}_h100" for name in perfharness.HISTORY_OPERATIONS]
        if sys.platform == "darwin":
            added += [f"{name}.instr" for name in added]
        added += [f"key.env{count}_{label}" for label in ("h0", "h10k") for count in (50, 500)]
        added += ["suggest.miss_h0", "suggest.miss_h10k"]
        added += ["key.relative_path", "picker.open_10k", "idle.cpu_60s", "idle.switches_60s",
                  "prompt.long_path", "prompt.direnv"]
        self.assertIn("prompt.empty_enter", [metric["name"] for metric in raw["metrics"][:-len(added)]])
        metrics = raw["metrics"][-len(added):]
        self.assertEqual([metric["name"] for metric in metrics], added)
        for metric in metrics:
            self.assertEqual((metric["errors"], metric["guard_failures"]), ([], []), metric["name"])
        rows = [row for row in perfstats.build_report(raw, None, None, [], None)["rows"]
                if row["metric"] in added]
        self.assertEqual({row["metric"] for row in rows}, set(added))
        for row in rows:
            self.assertEqual((row["gated"], row["verdict"]), (False, "info"), row)

    def test_history_operations_grow_with_a_per_record_delay(self):
        fixtures = {"work": self.work, "history": self.history}
        medians = {}
        for delay in (0.0, 0.05):
            editor = extra_editor(self.root, per_record=delay, name=f"slow-{delay}")
            result = perfharness.run_history_operation_session(editor, fixtures, self.root, 3, 0, 1)
            medians[delay] = {name: values[0] for name, values in result["times"].items()}
        for name in perfharness.HISTORY_OPERATIONS:
            self.assertGreater(medians[0.05][name] - medians[0.0][name], 100, name)

    def test_suggestion_time_grows_with_a_worker_delay(self):
        fixtures = {"work": self.work, "history": self.history}
        medians = {}
        for delay in (0.0, 0.2):
            editor = extra_editor(self.root, worker=delay, name=f"worker-{delay}")
            # Later samples get a suggestion only if clearing the line between
            # them leaves suggestions on.
            with patch.object(perfharness, "COMMAND_TIMEOUT", 3.0):
                result = perfharness.run_suggestion_session(editor, fixtures, self.root, 1, 2)
            self.assertEqual(len(result["values"]), 2)
            medians[delay] = min(result["values"])
        self.assertGreater(medians[0.2] - medians[0.0], 100)

    def test_zero_instruction_delta_fails(self):
        session = mock.MagicMock()
        session.pid = 123
        session.send.return_value = (0, 0)
        session.wait_for.return_value = 1
        with patch.object(perfharness, "start_session", return_value=(session, mock.MagicMock(), "marker", None)), \
             patch.object(perfharness, "instructions", return_value=10):
            with self.assertRaisesRegex(perfharness.HarnessError, "instruction"):
                perfharness.run_history_operation_session(Path("binary"), {}, self.root, 3, 0, 1)

    def test_long_path_reaches_session(self):
        path = perfharness.long_path(self.root)
        with patch.object(perfharness, "Session", side_effect=RuntimeError("captured")) as session:
            with self.assertRaisesRegex(RuntimeError, "captured"):
                perfharness.run_hook_session(Path("binary"), {"work": self.work}, self.root, path, 0, 0)
        self.assertEqual(session.call_args.args[2]["PATH"], path)

    def test_long_path_has_fifty_elements(self):
        elements = perfharness.long_path(self.root).split(":")
        self.assertEqual(len(elements), 50)
        self.assertEqual(elements[-2:], perfharness.PATH_VALUE.split(":"))

    def test_relative_path_time_grows_with_a_lookup_delay(self):
        times = []
        for delay in (0.0, 0.2):
            editor = extra_editor(self.root, lookup=delay, name=f"lookup-{delay}")
            values = perfharness.run_relative_path_session(editor, self.work, self.root, 2, 2)
            self.assertEqual(len(values), 2)
            times.append(min(values))
        self.assertGreater(times[1] - times[0], 100)

    def test_relative_path_keeps_the_executable_directory_relative(self):
        def check_path(binary, fixtures, root, initial, key, warmup, samples, *, extra_env):
            element = Path(extra_env["PATH"].split(os.pathsep)[-1])
            self.assertFalse(element.is_absolute())
            self.assertTrue(os.access(fixtures["work"] / element / initial, os.X_OK))
            return {"latencies": [], "guard_failure": None}

        with patch.object(perfharness, "run_key_session", side_effect=check_path) as run:
            perfharness.run_relative_path_session(extra_editor(self.root), self.work, self.root, 0, 2)
        run.assert_called_once()

    def test_direnv_time_includes_every_export(self):
        fixtures = {"work": self.work}
        editor = extra_editor(self.root)
        path, program = perfharness.make_direnv_fixture(self.root)
        fast = perfharness.run_hook_session(editor, fixtures, self.root, path, 1, 2, verify_direnv=True)
        source = program.read_text()
        program.write_text(source.replace("#!/bin/sh\n", "#!/bin/sh\nsleep 0.2\n"))
        slow = perfharness.run_hook_session(editor, fixtures, self.root, path, 1, 2, verify_direnv=True)
        self.assertEqual((len(fast), len(slow)), (2, 2))
        self.assertGreater(min(slow) - max(fast), 100)
        missing_hook = extra_editor(self.root, name="no-hook", hooks=False)
        with self.assertRaisesRegex(perfharness.HarnessError, "direnv export"):
            perfharness.run_hook_session(missing_hook, fixtures, self.root, path, 1, 2, verify_direnv=True)

    def test_idle_cpu_and_switches_see_busy_and_sleeping_processes(self):
        fixtures = {"work": self.work}
        quiet = perfharness.run_idle_session(extra_editor(self.root), fixtures, self.root, 1.0)
        busy = perfharness.run_idle_session(
            extra_editor(self.root, idle="while not select.select([0], [], [], 0)[0]: pass", name="busy"),
            fixtures, self.root, 1.0)
        polling = perfharness.run_idle_session(
            extra_editor(self.root, idle="while not select.select([0], [], [], 0.001)[0]: pass", name="poll"),
            fixtures, self.root, 1.0)
        self.assertLess(quiet["cpu_percent"], 10)
        self.assertGreater(busy["cpu_percent"], 30)
        self.assertGreater(polling["switches_per_second"], quiet["switches_per_second"] + 100)

    def test_cd_tab_finishes_only_when_the_list_shows_two_names(self):
        with patch.object(perfharness, "CD_TAB_VARIANTS", [("tab.cd_1k", 16)]):
            directory = perfharness.make_cd_fixtures(self.root)[16]
        result = perfharness.run_cd_tab_session(fake_editor(self.root), directory, self.root, 0, 2)
        self.assertEqual(len(result["values"]), 2)
        # One name is what an inline suggestion or a lone insertion shows.
        single = fake_editor(self.root, listed=1, name="single")
        with patch.object(perfharness, "COMMAND_TIMEOUT", 1.0), self.assertRaises(perfharness.HarnessError):
            perfharness.run_cd_tab_session(single, directory, self.root, 0, 1)

    def test_empty_command_tab_requires_path_entries_after_the_first_page(self):
        directory = self.root / "commands"
        directory.mkdir()
        editor = fake_editor(self.root, command_list=True)

        def run():
            return perfharness.run_completion_list_session(
                editor, self.work, self.root, 0, 2, b"", ("abbr", "agent"),
                extra_env={"PATH": str(directory)}, check_command_path=True)

        (directory / "perf-cmd-00000").touch()
        with patch.object(perfharness, "COMMAND_TIMEOUT", 1.0), \
             self.assertRaisesRegex(perfharness.HarnessError, "PATH entries"):
            run()
        (directory / "perf-cmd-00001").touch()
        values = run()
        self.assertEqual(len(values), 2)

    def test_extra_only_run_dispatches_q10_and_bundle_d(self):
        for series, editor, names in (
            ("q10", fake_editor(self.root, command_list=True),
             ["tab.empty_command_2k", "tab.empty_word_10k"]),
            ("bundle-d", extra_editor(self.root), ["suggest.history_case_h10k"]),
        ):
            with self.subTest(series=series), \
                 patch.object(perfharness, "BIG_DIR_ENTRIES", 2), \
                 patch.object(perfharness, "COMMAND_TIMEOUT", 3.0):
                args = harness_args(editor)
                args.extra_series, args.only_extra_series, args.tab_blocks = [series], True, 1
                raw = perfharness.run(args)
                self.assertNotIn("fatal_error", raw)
                self.assertEqual([metric["name"] for metric in raw["metrics"]], names)
                for metric in raw["metrics"]:
                    self.assertEqual((metric["errors"], metric["guard_failures"]), ([], []), metric["name"])

    def test_q10_checks_path_entries_only_for_empty_command_completion(self):
        args = argparse.Namespace(tab_blocks=1, tab_samples=1)
        editor = fake_editor(self.root)
        with patch.object(perfharness, "run_completion_list_session", return_value=[1.0]) as run:
            perfharness.run_q10_series([], {"A": editor, "B": editor}, self.root, args)
        checks = [(call.args[5], call.kwargs.get("check_command_path", False))
                  for call in run.call_args_list]
        self.assertEqual(checks, [(b"", True)] * 4 + [(b"cat ", False)] * 4)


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
