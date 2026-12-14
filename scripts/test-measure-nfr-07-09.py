#!/usr/bin/env python3
"""Tests for NFR source coverage selection."""

import importlib.util
import unittest
from pathlib import Path

path = Path(__file__).with_name("measure-nfr-07-09.py")
spec = importlib.util.spec_from_file_location("measure_nfr_07_09", path)
assert spec is not None and spec.loader is not None
measure = importlib.util.module_from_spec(spec)
spec.loader.exec_module(measure)


class AddedSourceLinesTest(unittest.TestCase):
    def test_selects_runtime_and_package_lisp_only(self):
        diff = """diff --git a/src/main.lisp b/src/main.lisp
--- a/src/main.lisp
+++ b/src/main.lisp
@@ -1,0 +1,2 @@
+; comment
+(main)
diff --git a/packages/core/runtime/src/domain/example.lisp b/packages/core/runtime/src/domain/example.lisp
--- a/packages/core/runtime/src/domain/example.lisp
+++ b/packages/core/runtime/src/domain/example.lisp
@@ -1,0 +1,2 @@
+; comment
+(example)
diff --git a/t/example.lisp b/t/example.lisp
--- a/t/example.lisp
+++ b/t/example.lisp
@@ -1,0 +1 @@
+(test)
"""
        self.assertEqual(measure.parse_added_source_lines(diff), {
            "src/main.lisp": {2: "(main)"},
            "packages/core/runtime/src/domain/example.lisp": {2: "(example)"},
        })


if __name__ == "__main__":
    unittest.main()
