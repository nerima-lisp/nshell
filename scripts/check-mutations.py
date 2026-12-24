#!/usr/bin/env python3
"""Break the product with each patch in t/mutations and check that a named test notices.

Each patch starts with a line `Kills: SUITE > TEST`. The checks run in a
temporary copy of the repository; the working tree is never changed.

killed    the named test failed
survived  the named test did not fail, was not run, or the run did not finish
stale     the patch does not apply, changes something other than product code,
          or leaves code that does not compile

Exit status: 0 when every mutation is killed, 1 when one is not, 2 when the
tests already fail without a mutation or the arguments select nothing.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PATCHES = Path("t/mutations")
SKIPPED = shutil.ignore_patterns(".git", ".jj", ".worktrees", ".reinloom", "result", "result-*", "__pycache__")
RESULT = re.compile(r"^\[([A-Z]+)\] (.+) \(\d+\.\d+s\)$", re.MULTILINE)
END = re.compile(r"^NSHELL_TESTS selected=\d+ passed=(T|NIL)$", re.MULTILINE)
COMPILE = """(require :asdf)
(load "scripts/asdf-runtime.lisp")
(nshell-configure-writable-asdf-output)
(asdf:initialize-source-registry
 (list :source-registry (list :directory (truename "./")) :inherit-configuration))
(setf asdf:*compile-file-warnings-behaviour* :warn
      asdf:*compile-file-failure-behaviour* :error)
(asdf:load-system "nshell")
"""


class Stale(Exception):
    pass


@dataclass(frozen=True)
class Mutation:
    name: str
    patch: Path
    test: str
    files: tuple


def read_mutation(patch):
    text = patch.read_text(encoding="utf-8")
    header = text.partition("\n--- ")[0]
    tests = re.findall(r"^Kills: (\S.*)$", header, re.MULTILINE)
    if len(tests) != 1:
        raise ValueError(f"{patch}: expected one 'Kills: SUITE > TEST' line, found {len(tests)}")
    targets = re.findall(r"^\+\+\+ (.+)$", text, re.MULTILINE)
    if not all(re.fullmatch(r"b/\S+", target) for target in targets):
        raise ValueError(f"{patch}: every changed file must be written as b/PATH")
    return Mutation(patch.stem, patch, tests[0], tuple(target[2:] for target in targets))


def product_file(path):
    parts = Path(path).parts
    return ".." not in parts and (parts[:1] in (("src",), ("data",))
                                  or parts[:1] == ("packages",) and "src" in parts)


def apply(mutation, tree):
    if not mutation.files:
        raise Stale("the patch names no file")
    for path in mutation.files:
        if not product_file(path):
            raise Stale(f"{path} is not product code")
        if not (tree / path).is_file():
            raise Stale(f"{path} does not exist")
    before = {path: (tree / path).read_bytes() for path in mutation.files}
    run = subprocess.run(["patch", "-p1", "-F0", "-N", "-t", "-s", "-i", str(mutation.patch)],
                         cwd=tree, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if run.returncode:
        raise Stale("the patch does not apply")
    if any((tree / path).read_bytes() == content for path, content in before.items()):
        raise Stale("the patch changes nothing")


def verdict(output, test):
    results = {}
    for status, name in RESULT.findall(output):
        results.setdefault(name, set()).add(status)
    if not END.search(output):
        return "survived", "the test run did not finish"
    if test not in results:
        return "survived", f"no test is named: {test}"
    if results[test] & {"FAIL", "ERROR"}:
        return "killed", ""
    return "survived", f"still passes: {test}"


def baseline_problem(status, output):
    end = END.search(output)
    if status or not end or end.group(1) != "T":
        return "the tests fail without a mutation"
    return ""


def check(mutation, tree, compile_product, run_tests):
    """Return the state and its reason, leaving the files of TREE as they were."""
    saved = {path: (tree / path).read_bytes()
             for path in mutation.files if product_file(path) and (tree / path).is_file()}
    try:
        apply(mutation, tree)
        status, output = compile_product(tree)
        if status:
            sys.stderr.write(tail(output))
            raise Stale("the changed product does not compile")
        state, reason = verdict(run_tests(tree)[1], mutation.test)
    except Stale as stale:
        state, reason = "stale", str(stale)
    finally:
        for path, content in saved.items():
            (tree / path).write_bytes(content)
            for suffix in (".orig", ".rej"):
                (tree / (path + suffix)).unlink(missing_ok=True)
    return state, reason


def tail(output, lines=60):
    return "".join(output.splitlines(keepends=True)[-lines:])


class Sbcl:
    def __init__(self, scratch):
        self.environment = dict(os.environ, NSHELL_AI_COMMAND="/nonexistent",
                                NSHELL_ASDF_OUTPUT_DIR=str(scratch / "asdf"))
        for name in ("HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"):
            directory = scratch / name.lower()
            directory.mkdir()
            self.environment[name] = str(directory)
        self.compile_script = scratch / "compile.lisp"
        self.compile_script.write_text(COMPILE, encoding="utf-8")

    def _run(self, script, tree):
        run = subprocess.run(["sbcl", "--script", str(script)], cwd=tree, env=self.environment,
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, errors="replace")
        return run.returncode, run.stdout

    def compile_product(self, tree):
        return self._run(self.compile_script, tree)

    def run_tests(self, tree):
        return self._run("scripts/test-fast.lisp", tree)


def run_all(mutations, tree, compile_product, run_tests, write=print):
    status, output = run_tests(tree)
    problem = baseline_problem(status, output)
    if problem:
        sys.stderr.write(tail(output))
        write(f"error: {problem}")
        return 2
    states = []
    for mutation in mutations:
        state, reason = check(mutation, tree, compile_product, run_tests)
        write(f"{state} {mutation.name}" + (f": {reason}" if reason else ""))
        states.append(state)
    return 0 if all(state == "killed" for state in states) else 1


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--only", action="append", metavar="NAME", help="check this mutation; may be repeated")
    options = parser.parse_args(arguments)
    mutations = [read_mutation(patch) for patch in sorted((ROOT / PATCHES).glob("*.patch"))]
    if options.only:
        unknown = set(options.only) - {mutation.name for mutation in mutations}
        if unknown:
            parser.error(f"no such mutation: {', '.join(sorted(unknown))}")
        mutations = [mutation for mutation in mutations if mutation.name in options.only]
    if not mutations:
        parser.error("no mutation to check")
    with tempfile.TemporaryDirectory(prefix="nshell-mutations-") as directory:
        scratch = Path(directory).resolve()
        tree = scratch / "tree" / "nshell"
        shutil.copytree(ROOT, tree, symlinks=True, ignore=SKIPPED)
        sbcl = Sbcl(scratch)
        return run_all(mutations, tree, sbcl.compile_product, sbcl.run_tests,
                       write=lambda line: print(line, flush=True))


if __name__ == "__main__":
    sys.exit(main())
