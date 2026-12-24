import contextlib
import importlib.util
import io
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("check_mutations", HERE / "check-mutations.py")
mutations = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mutations)

SOURCE = "packages/x/src/a.lisp"
ORIGINAL = "one\ntwo\nthree\n"
TEST = "suite > notices"


def patch_text(path=SOURCE, context="one", test=TEST):
    return (f"Kills: {test}\n\n--- a/{path}\n+++ b/{path}\n"
            f"@@ -1,3 +1,3 @@\n {context}\n-two\n+2\n three\n")


def report(*results, passed="NIL"):
    lines = [f"[{status}] {name} (0.001s)" for status, name in results]
    return "\n".join([*lines, f"NSHELL_TESTS selected={len(results)} passed={passed}", ""])


GOOD = (0, report(("PASS", TEST), passed="T"))
CAUGHT = (1, report(("FAIL", TEST)))


class CheckMutationsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tree = Path(directory.name) / "tree"
        for path in (SOURCE, "t/unit/a.lisp"):
            (self.tree / path).parent.mkdir(parents=True)
            (self.tree / path).write_text(ORIGINAL)
        self.patch = Path(directory.name) / "change.patch"

    def check(self, text=None, compiled=(0, ""), tested=CAUGHT):
        self.patch.write_text(text or patch_text())
        self.seen = []

        def compile_product(tree):
            self.seen.append((tree / SOURCE).read_text())
            return compiled

        with contextlib.redirect_stderr(io.StringIO()):
            state = mutations.check(mutations.read_mutation(self.patch), self.tree,
                                    compile_product, lambda tree: tested)[0]
        self.assertEqual((self.tree / SOURCE).read_text(), ORIGINAL)
        self.assertEqual([path.name for path in (self.tree / SOURCE).parent.iterdir()], ["a.lisp"])
        return state

    def test_killed_when_the_named_test_fails_on_the_changed_product(self):
        self.assertEqual(self.check(), "killed")
        self.assertEqual(self.seen, ["one\n2\nthree\n"])
        self.assertEqual(self.check(tested=(1, report(("ERROR", TEST)))), "killed")

    def test_survived_unless_the_named_test_itself_fails(self):
        for output in (report(("PASS", TEST), passed="T"),
                       report(("PASS", TEST), ("FAIL", "suite > other")),
                       report(("FAIL", "suite > other")),
                       report(("FAIL", TEST + " more")),
                       report(("SKIP", TEST), passed="T"),
                       f"[FAIL] {TEST} (0.001s)\n",
                       ""):
            with self.subTest(output=output):
                self.assertEqual(self.check(tested=(1, output)), "survived")

    def test_stale_when_the_patch_does_not_fit_the_product(self):
        for text in (patch_text(context="moved"),
                     patch_text(path="packages/x/src/gone.lisp"),
                     patch_text(path="t/unit/a.lisp"),
                     patch_text(path="packages/x/src/../../../t/unit/a.lisp"),
                     f"Kills: {TEST}\n"):
            with self.subTest(text=text):
                self.assertEqual(self.check(text), "stale")
                self.assertEqual(self.seen, [])

    def test_stale_when_the_product_does_not_compile(self):
        self.assertEqual(self.check(compiled=(1, "error")), "stale")

    def test_each_patch_names_one_test(self):
        for text in (patch_text().replace("Kills: ", "Kill: "), f"Kills: a > b\n{patch_text()}"):
            self.patch.write_text(text)
            with self.subTest(text=text), self.assertRaises(ValueError):
                mutations.read_mutation(self.patch)

    def run_all(self, *runs):
        self.patch.write_text(patch_text())
        runs = iter(runs)
        lines = []
        with contextlib.redirect_stderr(io.StringIO()):
            status = mutations.run_all([mutations.read_mutation(self.patch)], self.tree,
                                       lambda tree: (0, ""), lambda tree: next(runs), lines.append)
        return status, lines

    def test_exit_status(self):
        self.assertEqual(self.run_all(GOOD, CAUGHT), (0, ["killed change"]))
        self.assertEqual(self.run_all(GOOD, GOOD),
                         (1, [f"survived change: still passes: {TEST}"]))
        for baseline in (CAUGHT, (1, GOOD[1]), (0, "")):
            with self.subTest(baseline=baseline):
                self.assertEqual(self.run_all(baseline),
                                 (2, ["error: the tests fail without a mutation"]))

    def test_every_listed_patch_applies_to_the_product(self):
        patches = sorted((HERE.parent / mutations.PATCHES).glob("*.patch"))
        self.assertGreaterEqual(len(patches), 5)
        for patch in patches:
            mutation = mutations.read_mutation(patch)
            with self.subTest(patch=patch.name), tempfile.TemporaryDirectory() as directory:
                for path in mutation.files:
                    target = Path(directory) / path
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes((HERE.parent / path).read_bytes())
                mutations.apply(mutation, Path(directory))


if __name__ == "__main__":
    unittest.main()
