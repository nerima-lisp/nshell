import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("bash_expansion", Path(__file__).with_name("test_bash_expansion.py"))
subject = importlib.util.module_from_spec(spec)
spec.loader.exec_module(subject)


class DifferencePolicyTests(unittest.TestCase):
    def test_error_result_checks_status_and_message_presence(self):
        self.assertEqual(subject.error_result(1, b"", b"error"), [1, True])
        self.assertEqual(subject.error_result(1, b"", b""), [1, False])
        self.assertEqual(subject.error_result(2, b"output", b""), [2, True])

    def test_only_the_actual_script_path_is_normalized(self):
        self.assertEqual(subject.normalize_output("source: /tmp/a/case.nsh: error\n", Path("/tmp/a/case.nsh")),
                         "source: $SCRIPT: error\n")
        self.assertEqual(subject.normalize_output("source: /other/case.nsh: error\n", Path("/tmp/a/case.nsh")),
                         "source: /other/case.nsh: error\n")

    def test_difference_and_resolution_are_both_checked(self):
        expected = {"bash": [0, "a\n"], "nshell": [0, "b\n"], "reason": "known"}
        self.assertIsNone(subject.difference_problem([0, "a\n"], [0, "a\n"], None))
        self.assertIsNone(subject.difference_problem([0, "a\n"], [0, "b\n"], expected))
        self.assertIsNotNone(subject.difference_problem([0, "a\n"], [0, "b\n"], None))
        self.assertIsNotNone(subject.difference_problem([0, "a\n"], [0, "a\n"], expected))
        self.assertIsNotNone(subject.difference_problem([0, "a\n"], [1, "b\n"], expected))
        self.assertIsNotNone(subject.difference_problem([0, "changed\n"], [0, "b\n"], expected))


if __name__ == "__main__":
    unittest.main()
