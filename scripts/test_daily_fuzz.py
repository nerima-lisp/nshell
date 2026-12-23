import importlib.util
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("daily_fuzz", HERE / "daily-fuzz.py")
daily = importlib.util.module_from_spec(spec)
spec.loader.exec_module(daily)


class DailyFuzzTests(unittest.TestCase):
    def test_counts_and_process_status_are_required(self):
        good = "NFR08_COUNTS reader=13 scanner=13 input_state=13 seed=42\n"
        for status, output, expected in [(0, good, True), (1, good, False),
                                         (0, good.replace("scanner=13", "scanner=0"), False),
                                         (0, good.replace("input_state=13", "input_state=0"), False),
                                         (0, "", False)]:
            with self.subTest(status=status, output=output):
                self.assertEqual(daily.success(status, output, 42, 13), expected)

    def test_rejects_invalid_seed_and_count(self):
        for seed, count in [(0, 1), (2**32, 1), (1, 0), (-1, 2)]:
            with self.subTest(seed=seed, count=count):
                with self.assertRaises(ValueError):
                    daily.source(seed, count)

    def test_source_selects_every_target(self):
        text = daily.source(42, 13)
        self.assertIn("(:input-state :reader :scanner)", text)
        self.assertIn("(nfr-fuzz-reader 13 42)", text)
        self.assertIn("(nfr-fuzz-scanner 13 42)", text)
        self.assertIn("(nfr-fuzz-input-state 13 42)", text)


if __name__ == "__main__":
    unittest.main()
