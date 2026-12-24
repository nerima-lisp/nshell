# AGENTS.md — nshell

This file is the entry point for coding agents (Claude Code, Codex, …) working on nshell.
Humans are welcome to read it too.

## What nshell is

An interactive Unix shell written in Common Lisp (SBCL). S-expressions are the
command language; a "bare-line" shorthand covers simple commands, pipes and
redirections. It ships a fish-style line editor, completion, history, job
control, and AI assistance (`?` / `Ctrl-]`, `ai`, `agent`, `--mcp`).

## Where the plan lives

The v0.8 design is in `docs/design/` (Japanese). Read in this order:

1. `docs/design/README.org` — index, status of decisions, how to use the docs
2. `docs/design/00-overview.org` — goals, principles, key decisions
3. `docs/design/proposal/05-roadmap-and-decisions.org` — phases P0–P6
4. `docs/design/tasks/` — the work broken into tasks with acceptance criteria
5. The spec chapters a task points to (`language/`, `ux/`, `proposal/`, `inventory/`)

The design is normative where it says so (language spec "〜する" = MUST).
If code and design disagree, do not silently pick one: follow the design, and
note the disagreement in the PR description. If the design is ambiguous or
wrong, stop and ask instead of guessing.

## Repository map

| Path | What |
|---|---|
| `packages/core/runtime/src/domain/` | pure logic: parsing (sexp + bare-line), expansion, prompting |
| `packages/core/runtime/src/application/` | evaluator and pipeline execution |
| `packages/platform/` | terminal, persistence, signals, and process adapters |
| `packages/feature/repl/` | REPL, line editor (`input-state-*`, pure reducer), rendering |
| `packages/` | `core/kernel` and `feature/*` (assistant, builtins, command-line, completion, history, machine, kb, repl) |
| `data/` | declarative tables (builtin spec, key bindings, themes, completion catalogs) |
| `t/` | `unit/`, `integration/`, `e2e/`, `perf/`, `scenarios/` (JSON), `weave/`, `mutations/` (patches a named test must catch, run by `scripts/check-mutations.py`) |
| `scripts/` | test runners, coverage, the `perf/` A/B performance gate, NFR-03/08/09 measurement scripts |
| `docs/src/` | orgsite user docs · `docs/design/` v0.8 design (not published) |

Layer rule: `domain` ← `infrastructure` ← `application` ← `presentation`.
A layer may use the layers to its left, never the ones to its right. The static
checks in the test suite (`t/unit/test-static-checks.lisp`) enforce this. Every
package under `packages/` keeps the same `src/<layer>/` directories, and the
check takes the layer from the path.

## Build and test

```sh
nix develop                     # interactive shell with SBCL and pinned toolkits
nix build                       # ./result/bin/nshell
nix fmt
nix flake check --print-build-logs # CI gate: all configured flake checks
```

Run the complete test suite locally with the isolated full-suite command shown below; it runs `sbcl --script run-tests.lisp` through `nix develop -c env`.
CI uses `nix flake check --print-build-logs` as its full gate; its generated `checks.default` includes `run-tests.lisp` and it runs the other configured flake checks.
The PTY scenarios in `t/scenarios/` run in a separate workflow, `scenarios.yml`, which starts only for pull requests and pushes to `main`.
For a branch without a PR, start both workflows and wait for both to succeed before the change reaches `main`:

```sh
gh workflow run ci.yml -R <owner>/<repo> --ref <branch>
gh workflow run scenarios.yml -R <owner>/<repo> --ref <branch>
```

Run long commands in the background, keep their output, and wait for them to finish.
Do not stop a build after a fixed time limit.
If its log has not grown for 30 minutes, check whether the process is still active before deciding it is stuck.
If it is stuck, signal only the PID you started, for example `kill -TERM "$pid"`.

Create a temporary state directory before testing:

```sh
test_root="$(mktemp -d)"
mkdir -p "$test_root/home" "$test_root/config" "$test_root/data" \
  "$test_root/state" "$test_root/cache"
```

Set test state inside `nix develop -c env`, as in this full-suite command:

```sh
nix develop -c env \
  HOME="$test_root/home" \
  XDG_CONFIG_HOME="$test_root/config" \
  XDG_DATA_HOME="$test_root/data" \
  XDG_STATE_HOME="$test_root/state" \
  XDG_CACHE_HOME="$test_root/cache" \
  NSHELL_AI_COMMAND=/nonexistent \
  sbcl --script run-tests.lisp
```

Set `HOME` inside `nix develop -c env`; setting it outside changes which Nix config and cache directories Nix uses.
Run the other Lisp scripts from the repository root through `nix develop -c env` with the same isolated variables:

```sh
nix develop -c env HOME="$test_root/home" XDG_CONFIG_HOME="$test_root/config" \
  XDG_DATA_HOME="$test_root/data" XDG_STATE_HOME="$test_root/state" \
  XDG_CACHE_HOME="$test_root/cache" NSHELL_AI_COMMAND=/nonexistent \
  sbcl --script scripts/test-fast.lisp # unit, main and static checks (nshell/test-unit)
nix develop -c env HOME="$test_root/home" XDG_CONFIG_HOME="$test_root/config" \
  XDG_DATA_HOME="$test_root/data" XDG_STATE_HOME="$test_root/state" \
  XDG_CACHE_HOME="$test_root/cache" NSHELL_AI_COMMAND=/nonexistent \
  sbcl --script scripts/weave.lisp # completion knowledge-base suite (nshell/weave)
nix develop -c env HOME="$test_root/home" XDG_CONFIG_HOME="$test_root/config" \
  XDG_DATA_HOME="$test_root/data" XDG_STATE_HOME="$test_root/state" \
  XDG_CACHE_HOME="$test_root/cache" NSHELL_AI_COMMAND=/nonexistent \
  sbcl --script scripts/check-warnings.lisp # fails on any warning in the nshell system
nix develop -c env HOME="$test_root/home" XDG_CONFIG_HOME="$test_root/config" \
  XDG_DATA_HOME="$test_root/data" XDG_STATE_HOME="$test_root/state" \
  XDG_CACHE_HOME="$test_root/cache" NSHELL_AI_COMMAND=/nonexistent \
  NSHELL_COVERAGE_DIR="$test_root/cache/nshell/coverage" \
  sbcl --script scripts/coverage.lisp
```

The coverage report is written to `$test_root/cache/nshell/coverage` in this isolated setup.
The `test`, `test-fast`, `weave` and `cov` aliases exist in the interactive shell hook; automation uses the explicit script commands above.

`test-fast` excludes tests tagged `:slow`; the full suite keeps them.
Its target is 30 seconds for cached SBCL elapsed time; the reported time excludes Nix startup.
To measure it, set `NSHELL_ASDF_OUTPUT_DIR` to a new directory and run the command twice, recording cold and cached elapsed times separately.
With the isolated environment above, the compilation cache is written to `$test_root/cache/nshell/asdf`.

```sh
nix develop -c env HOME="$test_root/home" XDG_CONFIG_HOME="$test_root/config" \
  XDG_DATA_HOME="$test_root/data" XDG_STATE_HOME="$test_root/state" \
  XDG_CACHE_HOME="$test_root/cache" NSHELL_AI_COMMAND=/nonexistent \
  NSHELL_ASDF_OUTPUT_DIR="$test_root/cache/nshell/asdf" \
  sbcl --script scripts/test-fast.lisp
```

Without Nix (e.g. a cloud sandbox where the Nix cache is unreachable):

The procedure requires network access, `jq`, `git`, `cc` (a C compiler), and SBCL >= 2.6.0 and < 2.6.10. SBCL 2.6.10 removed `sb-unix:unix-ioctl`, which `cl-tty-kit` uses.
It builds an nshell binary and a fixed bin of GNU coreutils, bash and findutils for the `t/golden` cases under its temporary root; on macOS it stops unless GNU coreutils is installed with g-prefixed names (`gwc`, as Homebrew `coreutils` installs them).

Run the complete no-Nix setup and test procedure from the repository root:

```sh
./scripts/bootstrap-without-nix.sh
```

On macOS and Linux, an unprivileged-user run is expected to finish with `0 failed` and `0 errored`, followed by the final `NSHELL_TESTS ... passed=T` marker.
When running as root inside a container, these environment-only tests may fail:
`complete-path-like-command-arguments-from-filesystem`,
`regular-file-preview-reader-rejects-permission-denied-files`,
`spawn-pipeline-reaped-leader-still-terminates-descendants`, and
`run-external-timeout-terminates-descendant-processes`.

After `nix build`, run a script with `./result/bin/nshell FILE.nsh` or a command
with `./result/bin/nshell --command '(echo ,(+ 1 2))'`; the command prints `3`.
The `t/golden` cases run that binary: add `NSHELL_BIN="$PWD/result/bin/nshell"` and `NSHELL_SPEC_BIN_DIR=<dir>` to the `nix develop -c env` command, where `<dir>` is the absolute `bin` directory of `nix build .#spec-bin` (coreutils, bash, findutils and a `last` stub), which a case without `env.PATH` gets on its PATH after `$WORK/bin`; without them these tests skip, and with `CI` set they fail.

The flake checks run in a Nix build sandbox, where PTY integration tests are skipped.
To run them on the host, set `NSHELL_TEST_PTY=1` and `CI=1` in the `nix develop -c env` command, as in this example:

```sh
nix develop -c env \
  HOME="$test_root/home" \
  XDG_CONFIG_HOME="$test_root/config" \
  XDG_DATA_HOME="$test_root/data" \
  XDG_STATE_HOME="$test_root/state" \
  XDG_CACHE_HOME="$test_root/cache" \
  NSHELL_AI_COMMAND=/nonexistent \
  NSHELL_TEST_PTY=1 CI=1 \
  sbcl --script run-tests.lisp
```

With `CI=1`, an unavailable PTY is a test failure instead of a skip.

## Working rules

- One task per branch/PR. Name branches `p<phase>/<task-id>-<slug>`, e.g. `p0/p0-2-test-fast`.
- Write the test first when the task has acceptance criteria; keep tests in the
  existing cl-weave style and register new files in `nshell.asd`.
- The line editor is a pure reducer over `input-state` values: test it with
  key-sequence → state assertions, no terminal needed.
- Keep behaviour changes behind the migration rules in
  `docs/design/language/L7-diff-and-migration.org`. L7 decides per row whether
  v0.8 switches to the new behaviour or keeps the old one with a warning and a
  suggested rewrite until v0.9.0.
- Never run commands that write outside the repository or a temp directory.
  Never commit secrets, history files or `result/`.
- Commit messages: Conventional Commits (`feat:`, `fix:`, `refactor:`, `test:`, `docs:`, `chore:`).
- Update `docs/design/` when an implementation decision changes the design, in the same PR.

## Things that are easy to get wrong

- Lisp symbols in host forms are read in uppercase (`:test` = `:TEST`); escaped symbols preserve case (L1/L2).
- In S-expressions, head resolution currently checks PATH before Common Lisp,
  so `(sort …)`, `(last …)` may run external programs. L2 fixes the order.
- `-c` is delegated to `/bin/sh` on purpose (editors call `$SHELL -c`). Keep it.
- The assistant sidecar must run with no tools and no MCP servers; this is
  verified at startup. Do not weaken it when adding providers (proposal/09).
