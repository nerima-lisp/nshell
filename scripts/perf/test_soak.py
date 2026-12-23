import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import soak


class SoakTests(unittest.TestCase):
    def test_main_returns_verdict_exit_code(self):
        for verdict, expected in (("pass", 0), ("fail", 1), ("inconclusive", 3), ("incomplete", 3)):
            with self.subTest(verdict=verdict), patch("sys.argv", ["soak", "--root", ".", "--binary", "."]), \
                 patch.object(soak, "run", return_value={"verdict": verdict}):
                self.assertEqual(soak.main(), expected)

    def test_run_placeholder_changes_the_scripted_command(self):
        self.assertEqual(soak.run_input("echo soak-{run}\n", 2), "echo soak-2\n")
        self.assertEqual(soak.run_input("echo {other}\n", 2), "echo {other}\n")

    def test_script_rejects_unknown_or_empty_actions(self):
        for actions in ([], [{"type": "unknown", "input": "x"}],
                        [{"type": "keys", "input": ""}], [{"type": "machine"}]):
            with self.subTest(actions=actions):
                with self.assertRaises(ValueError):
                    soak.validate_script(actions)
        self.assertEqual(soak.validate_script([{"type": "keys", "input": "echo ok\n"},
                                               {"type": "machine", "input": "echo ok"}]), 2)

    def test_chain_requires_all_previous_runs_and_matching_state(self):
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root)
            self.assertEqual(soak.next_run(directory), 1)
            (directory / "run-1.json").write_text(json.dumps({"run": 1, "complete": True}))
            self.assertEqual(soak.next_run(directory), 2)
            (directory / "run-2.json").write_text(json.dumps({"run": 3, "complete": True}))
            with self.assertRaises(ValueError):
                soak.next_run(directory)

    def test_size_counts_only_regular_files(self):
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root)
            (directory / "one").write_bytes(b"abc")
            (directory / "sub").mkdir()
            (directory / "sub" / "two").write_bytes(b"12345")
            self.assertEqual(soak.directory_size(directory), (2, 8))
            self.assertEqual(soak.directory_size(directory / "missing"), (0, 0))

    def test_history_count_uses_record_lengths(self):
        payloads = ['(:text "one\ntwo")', '(:text "é")']
        text = ''.join(f'# nshell-history-v3 {len(p)}\n{p}\n' for p in payloads)
        self.assertEqual(soak.history_count(text), 2)
        with self.assertRaises(ValueError):
            soak.history_count(text[:-2])

    def test_history_count_skips_the_schema_line(self):
        payload = '(:text "one")'
        record = f'# nshell-history-v3 {len(payload)}\n{payload}\n'
        schema = '#nshell-history schema_version='
        self.assertEqual(soak.history_count(f'{schema}4\n'), 0)
        self.assertEqual(soak.history_count(f'{schema}4\n{record}{record}'), 2)
        for line in (schema, f'{schema}x'):
            with self.assertRaises(ValueError):
                soak.history_count(f'{line}\n{record}')

    def test_final_verdict_requires_four_clean_runs_and_bounded_rss(self):
        reports = [{"complete": True, "crashes": 0, "end_rss_kb": value, "elapsed_seconds": 21600}
                   for value in (100, 101, 102, 110)]
        self.assertEqual(soak.verdict(reports), "pass")
        self.assertEqual(soak.verdict(reports[:-1]), "incomplete")
        reports[-1]["end_rss_kb"] = 111
        self.assertEqual(soak.verdict(reports), "fail")
        reports[-1]["end_rss_kb"] = 100
        reports[1]["crashes"] = 1
        self.assertEqual(soak.verdict(reports), "fail")

    def test_invalid_durations_are_rejected_before_starting_process(self):
        for duration in (0, -1, float("nan"), float("inf")):
            with self.subTest(duration=duration):
                with self.assertRaises(ValueError):
                    soak.validate_duration(duration)


if __name__ == "__main__":
    unittest.main()
