import unittest
from unittest.mock import patch
from types import SimpleNamespace

import ratchet
from test_perfstats import startup_metric, raw


def measurement(shift=0):
    metrics = []
    for name, kind, statistic in ratchet.REQUIRED:
        metric = startup_metric([10.0] * 4, [10.0 + shift] * 4, name=name)
        metric["kind"] = kind
        metric["unit"] = "KiB" if kind == "rss" else "ms"
        metrics.append(metric)
    return raw(*metrics)


class RatchetTests(unittest.TestCase):
    def test_load_gate_preserves_rss_and_quiet_timing_failures(self):
        baseline = {name: {"base": 10.0, "stat": stat, "unit": "KiB" if kind == "rss" else "ms"}
                    for name, kind, stat in ratchet.REQUIRED}
        data = measurement()
        data["uptime"] = {"before": "load averages: 8.00 4.0 3.0", "after": "load averages: 8.01 4.0 3.0"}
        for block in data["metrics"][0]["blocks"]:
            block["B"] = [[20.0], [20.0]]
        load = ratchet.load_context(data, 16)
        verdict, rows = ratchet.judge(data, baseline, {}, load)
        self.assertEqual(verdict, "inconclusive")
        self.assertTrue(all(row["verdict"] == "inconclusive" and "load" in row["reason"]
                            for row in rows if not row["metric"].startswith("rss.")))
        self.assertTrue(all(row["verdict"] == "pass" for row in rows if row["metric"].startswith("rss.")))
        self.assertIn("8.01", ratchet.format_table(verdict, rows, load))
        rss = next(m for m in data["metrics"] if m["name"] == "rss.idle_kb")
        for block in rss["blocks"]:
            block["B"] = [[267.0], [267.0]]
        self.assertEqual(ratchet.judge(data, baseline, {}, load)[0], "fail")
        for block in rss["blocks"]:
            block["B"] = [[10.0], [10.0]]
        data["uptime"]["after"] = "load average: 8.00, 4.0, 3.0"
        quiet = ratchet.load_context(data, 16)
        self.assertEqual(ratchet.judge(data, baseline, {}, quiet)[0], "fail")
        data["uptime"]["before"] = "unavailable"
        self.assertEqual(ratchet.judge(data, baseline, {}, ratchet.load_context(data, 16))[0], "inconclusive")

    def test_rss_tolerance_boundary_and_time_is_unchanged(self):
        for ceiling, margin in ((10000.0, 256.0), (100000.0, 500.0)):
            with self.subTest(ceiling=ceiling):
                baseline = {name: {"base": 10.0, "stat": stat, "unit": "KiB" if kind == "rss" else "ms"}
                            for name, kind, stat in ratchet.REQUIRED}
                accepted = {"rss.idle_kb": {"value": ceiling, "stat": "median", "unit": "KiB"}}
                data = measurement()
                metric = next(m for m in data["metrics"] if m["name"] == "rss.idle_kb")
                for block in metric["blocks"]:
                    block["B"] = [[ceiling + margin], [ceiling + margin]]
                verdict, rows = ratchet.judge(data, baseline, accepted)
                self.assertEqual(verdict, "pass")
                rss = next(row for row in rows if row["metric"] == "rss.idle_kb")
                self.assertEqual(rss["accepted_ceiling"], ceiling)
                self.assertEqual(rss["tolerance_kib"], margin)
                for block in metric["blocks"]:
                    block["B"] = [[ceiling + margin + 1], [ceiling + margin + 1]]
                self.assertEqual(ratchet.judge(data, baseline, accepted)[0], "fail")
        data = measurement()
        for block in data["metrics"][0]["blocks"]:
            block["B"] = [[10.01], [10.01]]
        self.assertEqual(ratchet.judge(data, baseline, {})[0], "fail")
        data = measurement()
        rss = next(m for m in data["metrics"] if m["name"] == "rss.idle_kb")
        for block in rss["blocks"]:
            block["B"] = [[266.0], [266.0]]
        self.assertEqual(ratchet.judge(data, baseline, {})[0], "pass")
        for block in rss["blocks"]:
            block["B"] = [[267.0], [267.0]]
        self.assertEqual(ratchet.judge(data, baseline, {})[0], "fail")

    def test_accepted_ceiling_and_v070_difference(self):
        baseline = {name: {"base": 10.0, "stat": stat, "unit": "KiB" if kind == "rss" else "ms"}
                    for name, kind, stat in ratchet.REQUIRED}
        data = measurement()
        for block in data["metrics"][0]["blocks"]:
            block["B"] = [[12.0], [12.0]]
        accepted = {"startup.interactive_warm": {"value": 12.0, "stat": "p95", "unit": "ms"}}
        verdict, rows = ratchet.judge(data, baseline, accepted)
        self.assertEqual(verdict, "pass")
        self.assertEqual(rows[0]["recorded_baseline"], 10.0)
        self.assertEqual(rows[0]["accepted_ceiling"], 12.0)
        self.assertAlmostEqual(rows[0]["v070_delta_pct"], 20.0)
        self.assertIn("+20.0%", ratchet.format_table(verdict, rows))
        accepted["startup.interactive_warm"]["value"] = 11.0
        self.assertEqual(ratchet.judge(data, baseline, accepted)[0], "fail")
        self.assertEqual(ratchet.judge(data, baseline, {})[0], "fail")

    def test_increasing_an_existing_ceiling_requires_new_reason(self):
        old = {"metrics": {"rss.idle_kb": {"value": 10, "increase_reason": "previous"}}}
        new = {"metrics": {"rss.idle_kb": {"value": 11, "increase_reason": "previous"}}}
        with self.assertRaises(ValueError):
            ratchet.validate_accepted_update(old, new)
        new["metrics"]["rss.idle_kb"]["increase_reason"] = "New measurement after a documented change"
        ratchet.validate_accepted_update(old, new)
        new["metrics"]["rss.idle_kb"]["value"] = 9
        new["metrics"]["rss.idle_kb"]["increase_reason"] = ""
        ratchet.validate_accepted_update(old, new)

    def test_timing_ceiling_cannot_increase_even_with_reason(self):
        old = {"metrics": {"startup.interactive_warm": {"value": 10}}}
        new = {"metrics": {"startup.interactive_warm": {"value": 11, "increase_reason": "measured again"}}}
        with self.assertRaises(ValueError):
            ratchet.validate_accepted_update(old, new)

    def test_initial_ceiling_requires_reason(self):
        new = {"metrics": {"startup.interactive_warm": {"value": 11}}}
        with self.assertRaises(ValueError):
            ratchet.validate_accepted_update({"metrics": {}}, new)
        new["metrics"]["startup.interactive_warm"]["increase_reason"] = "Measured v0.9.0"
        ratchet.validate_accepted_update({"metrics": {}}, new)

    def test_historical_timing_fail_is_informational_but_guard_failure_is_not(self):
        report = {"rows": [{"gated": True, "verdict": "fail", "reason": "CI lower bound exceeds threshold"}],
                  "inconclusive_reasons": []}
        self.assertEqual(ratchet.combine_measurement_validity("pass", report), "pass")
        report["rows"].append({"gated": True, "verdict": "inconclusive", "reason": "correctness guard failed"})
        self.assertEqual(ratchet.combine_measurement_validity("pass", report), "inconclusive")
        self.assertEqual(ratchet.combine_measurement_validity("fail", report), "fail")

    def test_superset_uses_accepted_ceiling(self):
        baseline = {name: {"base": 10.0, "stat": stat, "unit": "KiB" if kind == "rss" else "ms"}
                    for name, kind, stat in ratchet.REQUIRED}
        data = measurement()
        cold = data["metrics"][1]
        cold["comparable"] = "superset"
        for block in cold["blocks"]:
            block["B"] = [[12.0], [12.0]]
        accepted = {"startup.interactive_cold": {"value": 12, "stat": "p95", "unit": "ms"}}
        self.assertEqual(ratchet.judge(data, baseline, accepted)[0], "pass")
        accepted["startup.interactive_cold"]["value"] = 11
        self.assertEqual(ratchet.judge(data, baseline, accepted)[0], "inconclusive")

    def test_cold_superset_below_ceiling_passes_above_is_inconclusive(self):
        baseline = {name: {"base": 10.0, "stat": stat, "unit": "KiB" if kind == "rss" else "ms"}
                    for name, kind, stat in ratchet.REQUIRED}
        data = measurement()
        cold = data["metrics"][1]
        cold["comparable"] = "superset"
        for block in cold["blocks"]:
            block["A"] = [[8.0], [8.0]]
        verdict, rows = ratchet.judge(data, baseline)
        self.assertEqual(verdict, "pass")
        self.assertEqual(rows[1]["comparable"], "superset")
        for block in cold["blocks"]:
            block["B"] = [[11.0], [11.0]]
        verdict, rows = ratchet.judge(data, baseline)
        self.assertEqual(verdict, "inconclusive")
        self.assertEqual(rows[1]["verdict"], "inconclusive")
        self.assertEqual(rows[0]["verdict"], "pass")
        data["metrics"][0]["blocks"][0]["B"] = [[20.0], [20.0]]
        data["metrics"][0]["blocks"][1]["B"] = [[20.0], [20.0]]
        self.assertEqual(ratchet.judge(data, baseline)[0], "fail")
        data["metrics"][0]["blocks"][0]["B"] = [[10.0], [10.0]]
        data["metrics"][0]["blocks"][1]["B"] = [[10.0], [10.0]]
        del baseline["startup.interactive_cold"]
        verdict, rows = ratchet.judge(data, baseline)
        self.assertEqual(verdict, "inconclusive")
        self.assertEqual(rows[1]["verdict"], "inconclusive")

    def test_report_names_superset_method_and_outcome(self):
        rows = [{"metric": "startup.interactive_cold", "stat": "p95", "cand": 12.0,
                 "recorded_baseline": 10.0, "verdict": "inconclusive", "comparable": "superset",
                 "reason": "cold executable cools more than the baseline core"}]
        text = ratchet.format_table("inconclusive", rows)
        self.assertIn("superset", text)
        self.assertIn("inconclusive", text)
        self.assertIn("12.0", text)
        self.assertIn("10.0", text)

    def test_each_budget_rejects_a_regression(self):
        for index, (name, _, _) in enumerate(ratchet.REQUIRED):
            with self.subTest(metric=name):
                data = measurement()
                data["metrics"][index]["blocks"][0]["B"] = [[20.0], [20.0]]
                data["metrics"][index]["blocks"][1]["B"] = [[20.0], [20.0]]
                self.assertEqual(ratchet.judge(data)[0], "fail")

    def test_missing_and_guarded_metrics_are_inconclusive(self):
        for index in range(len(ratchet.REQUIRED)):
            with self.subTest(index=index):
                data = measurement()
                del data["metrics"][index]
                self.assertEqual(ratchet.judge(data)[0], "inconclusive")
                data = measurement()
                data["metrics"][index]["guard_failures"] = ["bad frame"]
                self.assertEqual(ratchet.judge(data)[0], "inconclusive")

    def test_unknown_sample_plan_is_inconclusive(self):
        data = measurement()
        data["metrics"][0]["planned_groups_per_arm"] = 0
        self.assertEqual(ratchet.judge(data)[0], "inconclusive")

    def test_equal_samples_pass(self):
        self.assertEqual(ratchet.judge(measurement())[0], "pass")

    def test_uncertain_difference_is_inconclusive(self):
        data = measurement()
        data["metrics"][0]["blocks"][0]["B"] = [[9.0], [11.0]]
        data["metrics"][0]["blocks"][1]["B"] = [[9.0], [11.0]]
        self.assertEqual(ratchet.judge(data)[0], "inconclusive")

    def test_baseline_version_must_be_v070(self):
        with patch("ratchet.subprocess.run", return_value=SimpleNamespace(returncode=0, stdout="nshell v0.9.0\n")):
            with self.assertRaises(ValueError):
                ratchet.check_baseline("/baseline")
        with patch("ratchet.subprocess.run", return_value=SimpleNamespace(returncode=0, stdout="nshell v0.7.0 - shell\n")):
            ratchet.check_baseline("/baseline")

    def test_baseline_must_match_the_recorded_build(self):
        with patch("ratchet.subprocess.run", return_value=SimpleNamespace(returncode=0, stdout="nshell v0.7.0 - shell\n")):
            with self.assertRaises(ValueError):
                ratchet.check_baseline("/different-build", "/recorded-build")

    def test_recorded_baseline_is_an_additional_ceiling(self):
        baseline = {name: {"base": 10.0, "stat": stat, "unit": "KiB" if kind == "rss" else "ms"}
                    for name, kind, stat in ratchet.REQUIRED}
        self.assertEqual(ratchet.judge(measurement(), baseline)[0], "pass")
        data = measurement()
        for block in data["metrics"][0]["blocks"]:
            block["A"] = [[11.0], [11.0]]
            block["B"] = [[11.0], [11.0]]
        self.assertEqual(ratchet.judge(data, baseline)[0], "fail")
        del baseline[ratchet.REQUIRED[0][0]]
        self.assertEqual(ratchet.judge(measurement(), baseline)[0], "inconclusive")
        data = measurement()
        for block in data["metrics"][0]["blocks"]:
            block["B"] = [[20.0], [20.0]]
        self.assertEqual(ratchet.judge(data, baseline)[0], "fail")


if __name__ == "__main__":
    unittest.main()
