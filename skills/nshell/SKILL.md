---
name: nshell
description: Operate nshell through its command, JSON Lines, or MCP interfaces and interpret its diagnostics.
---

# Operating nshell

Choose the interface for the task. `--json` with `--command` executes one nshell submission and returns one JSON envelope. `--serve` starts a JSON Lines server with a persistent session; `--mcp` exposes the machine methods to an MCP client. Use `--attach` with either server when connecting to an existing interactive session. `-c` delegates to `/bin/sh`; it is not the nshell language.

The following submission prints `hello`:

```nshell
(echo hello)
```

Pass a submission to `--command` as one argument. S-expressions begin with a parenthesis; bare-line input provides shell-style commands, pipes and redirects. In a command form, unquoted words are command arguments; use Lisp forms where a value is required. Prefer explicit quoting for literal data and inspect the result before relying on shell expansion.

An execution envelope includes `nshell_api`, `ok`, `status`, `duration_ms`, `stdout`, `stderr`, `effects`, `safety`, and `state`. Output objects contain `text`, `bytes`, `lines`, and `truncated`. Failures can include `error.code`; warnings can include their own codes. Use the code and status instead of interpreting human-readable wording. `E_COMMAND_NOT_FOUND`, `E_PARSE`, `E_TIMEOUT`, `E_NEEDS_APPROVAL`, and `E_BLOCKED_BY_POLICY` identify distinct failures. See the error-code reference for the complete list.

Use `explain` to classify input without running it. Safety levels are `safe`, `confirm`, and `block`. A single `--json` execution reports classification but does not request approval. The server interfaces enforce approval: a `confirm` operation needs human approval, and `block` is refused. MCP requests elicitation only when the negotiated protocol and client capability support it; otherwise it returns `E_NEEDS_APPROVAL`. Do not treat classification as authorization.

Use `migrate` with a file to report migration warnings without executing it. Use `doctor` to check configuration, terminal keys, and AI providers. Its `--json` output is a `checks` array of `level`, `message`, and `fix` objects, not an execution envelope. `import` imports fish command history. Consult the command help for options before invoking these subcommands.
