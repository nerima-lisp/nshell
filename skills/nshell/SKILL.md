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

Use `explain` to classify input without running it. Safety levels are `safe`, `confirm`, and `block`. A single `--json` execution reports classification without requesting approval, unless `NSHELL_AGENT=1`: then it refuses `confirm` with `E_NEEDS_APPROVAL` and `block` with `E_BLOCKED_BY_POLICY` before execution. The server interfaces require human approval for `confirm` and refuse `block`.

When `--attach` connects to a person's shared session, a `confirm` run returns `E_NEEDS_APPROVAL` with `approval.id` and `expires_in_s`. The ID is `ap_` followed by 16 hexadecimal digits and expires after 120 seconds. After the person approves, resend `run` with the ID in `params.approval`, using the same session, cwd, and exact input bytes. The ID is single-use; even a one-byte input change invalidates it. An expired ID produces `E_NEEDS_APPROVAL` with a new ID. Without an attached person, MCP uses elicitation if the negotiated protocol and client capability support it. If neither is available, the run is refused with `E_NEEDS_APPROVAL` and no approval ID. Do not treat classification as authorization.

Use `migrate` with a file to report migration warnings without executing it. Use `doctor` to check configuration, terminal keys, and AI providers. Its `--json` output is a `checks` array of `level`, `message`, and `fix` objects, not an execution envelope. `import` imports fish command history. Consult the command help for options before invoking these subcommands.
