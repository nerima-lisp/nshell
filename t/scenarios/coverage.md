# シナリオと置き換えテスト

`t/scenarios/expected-scenarios.json` に登録されたシナリオと手動手順を UC ごとに示す。複数の UC に対応するシナリオは各 UC に記載し、Total では一度だけ数える。

| UC | シナリオ JSON | 手動手順 |
|---|---|---|
| A01 | — | — |
| A02 | — | — |
| A03 | — | `t/scenarios/A03/manual.md` |
| A04 | `t/scenarios/A04/login-path-handoff.json` | `t/scenarios/A04/manual.md` |
| A05 | `t/scenarios/A04/login-path-handoff.json` | `t/scenarios/A05/manual.md` |
| A06 | — | `t/scenarios/A06/manual.md` |
| A07 | — | `t/scenarios/A07/manual.md` |
| A09 | `t/scenarios/A09/WP-R01-hup-forwards-to-job.json` | `t/scenarios/A09/manual.md` |
| A11 | `t/scenarios/A11/nested-nshell-session.json` | `t/scenarios/A11/manual.md` |
| B01 | — | `t/scenarios/B01/manual.md` |
| B04 | — | `t/scenarios/B04/manual.md` |
| B05 | — | `t/scenarios/B05/manual.md` |
| B07 | — | `t/scenarios/B07/manual.md` |
| B08 | — | `t/scenarios/B08/manual.md` |
| B09 | `t/scenarios/B09/pty-command-uses-nshell-builtins.json` | — |
| B10 | `t/scenarios/B10/login-command-environment.json` | `t/scenarios/B10/manual.md` |
| D01 | — | — |
| D02 | — | — |
| D03 | — | — |
| D04 | — | — |
| D05 | — | — |
| D06 | `t/scenarios/D06/approx-editor-child-tty.json` | — |
| D07 | — | — |
| D08 | — | — |
| D09 | `t/scenarios/D09/tmux-attach-session.json` | `t/scenarios/D09/manual.md` |
| D10 | — | — |
| D11 | `t/scenarios/D11/approx-cooked-mode-after-crash.json` | — |
| E01 | `t/scenarios/E01/ctrl-z-stops-redirected-foreground-job.json` | — |
| E02 | `t/scenarios/E02/T3-fg-resumes-stopped-descendant.json` | — |
| E08 | `t/scenarios/E08/ctrl-c-interrupts-whole-pipeline.json` | — |
| F01 | `t/scenarios/F01/foreground-child-restores-terminal-output.json` | — |
| F02 | `t/scenarios/F02/WP-R08-resize-redraw.json` | `t/scenarios/F02/manual.md` |
| F03 | `t/scenarios/F03/WP-R01-sigterm-exit-status.json` | `t/scenarios/F03/manual.md` |
| F04 | `t/scenarios/F04/ctrl-quit-stops-cat-and-shell-recovers.json` | `t/scenarios/F04/manual.md` |
| F05 | `t/scenarios/F05/approx-terminal-title-cwd.json` | `t/scenarios/F05/manual.md` |
| F06 | `t/scenarios/F06/approx-osc-7-cwd.json` | — |
| F07 | `t/scenarios/F07/approx-osc-133-prompt.json`<br>`t/scenarios/F07/approx-osc-133-ctrl-c-recovery.json` | — |
| F08 | `t/scenarios/F08/approx-large-bracketed-paste.json` | — |
| F09 | — | `t/scenarios/F09/manual.md` |
| F11 | `t/scenarios/F11/truecolor-sgr.json` | `t/scenarios/F11/manual.md` |
| F12 | `t/scenarios/F12/approx-term-dumb-command-line.json` | `t/scenarios/F12/manual.md` |
| F13 | `t/scenarios/F13/startup-cursor-report-is-consumed.json` | `t/scenarios/F13/manual.md` |
| G02 | `t/scenarios/G02/insert-command-cursor-shape.json`<br>`t/scenarios/G02/runtime-vi-toggle.json`<br>`t/scenarios/G02/vi-insert-escape-e-same-write.json` | — |
| G03 | — | `t/scenarios/G03/manual.md` |
| G04 | — | `t/scenarios/G04/manual.md` |
| G06 | — | `t/scenarios/G06/manual.md` |
| G07 | `t/scenarios/G07/nested-continuation-indentation-and-single-execution.json` | `t/scenarios/G07/manual.md` |
| G08 | — | `t/scenarios/G08/manual.md` |
| G10 | `t/scenarios/G10/external-editor.json` | `t/scenarios/G10/manual.md` |
| G14 | — | `t/scenarios/G14/manual.md` |
| H05 | — | `t/scenarios/H05/manual.md` |
| I04 | `t/scenarios/I04/multiline-history-suggestion.json` | — |
| J02 | — | — |
| J05 | `t/scenarios/J05/option-name-and-description.json` | — |
| J13 | `t/scenarios/J13/completion-pager.json` | — |
| J17 | — | — |
| J18 | — | — |
| L02 | `t/scenarios/L02/git-prompt-responsiveness.json` | `t/scenarios/L02/manual.md` |
| M04 | — | `t/scenarios/M04/manual.md` |
| M06 | `t/scenarios/M06/shell-continues-after-current-directory-is-removed.json` | — |
| N06 | — | `t/scenarios/N06/manual.md` |
| P09 | `t/scenarios/P09/hooks-order-arguments-and-error-recovery.json` | `t/scenarios/P09/manual.md` |
| P12 | `t/scenarios/P12/public-api-stability.json` | `t/scenarios/P12/manual.md` |
| Q03 | `t/scenarios/Q03/Q03-real-heap-exhaustion.json` | `t/scenarios/Q03/manual.md` |
| Q06 | `t/scenarios/Q06/approx-Q06-read-only-home-session.json` | — |
| Q07 | `t/scenarios/Q07/history-write-failure-on-bounded-filesystem.json` | `t/scenarios/Q07/manual.md` |
| Q08 | `t/scenarios/Q08/fault-injected-key-handler-preserves-input.json` | `t/scenarios/Q08/manual.md` |
| S02 | `t/scenarios/S02/S02-enter-approves-proposal.json` | `t/scenarios/S02/manual.md` |
| S03 | — | `t/scenarios/S03/manual.md` |
| S04 | — | `t/scenarios/S04/manual.md` |
| S06 | — | `t/scenarios/S06/manual.md` |
| T01 | — | `t/scenarios/T01/manual.md` |
| T02 | — | `t/scenarios/T02/manual.md` |
| T04 | — | `t/scenarios/T04/manual.md` |
| T06 | `t/scenarios/T06/copied-release-bundle-pty-smoke.json` | `t/scenarios/T06/manual.md` |
| U01 | — | `t/scenarios/U01/manual.md` |
| U02 | — | — |
| Total | 41 | 47 |

## 置き換えたシナリオ

P2-6b のジョブ系統の直前 `8849ac66` から L04 の置き換え `a9f2291c` までの削除を対象とする。同じ行にあるシナリオとテストは同じコミットで置き換えた組を示す。複数のシナリオとテストが並ぶ場合、テスト名の順序はシナリオの順序に対応しない。後続コミットでテスト名が変わった場合は現在の名前を示す。

| 削除したシナリオ ID | 置き換えテスト |
|---|---|
| `A03-login-shell-command`<br>`A07-quiet-login-command`<br>`B06-approx-shell-c-command-contract`<br>`B09-command-stdio-and-status`<br>`B09-empty-shell-command`<br>`O16-preserve-case`<br>`O18-alias-eval-and-string-execution`<br>`T03-help-output` | `t/e2e/test-smoke-script.lisp`<br>「preserves O16 case in arguments and glob paths」<br>「executes O18 quoted alias and eval from a script」<br>「prints T03 help for echo from a script」<br>`t/e2e/test-smoke.lisp`<br>「runs a login shell command」<br>「runs a quiet login shell command」<br>「preserves stdout and stderr from a shell command」<br>「preserves stdout stderr and status from a shell command」<br>「accepts arguments following an empty shell command」 |
| `A08-ctrl-d-exits` | `t/e2e/test-smoke.lisp`<br>「A08 ctrl-d and exit warn once for a live job under PTY」 |
| `A08-exit-warns-about-job` | `t/unit/test-repl.lisp`<br>「A08 exit warns then allows a command and exits」 |
| `A10-exec-replaces-shell`<br>`B09-batch-command-uses-nshell-builtins`<br>`B09-shell-command-argv`<br>`C01-batch-command`<br>`C01-batch-stdin`<br>`C16-approx-process-substitution-input`<br>`L07-theme-can-be-selected` | `t/e2e/test-smoke-script.lisp`<br>「reads C16 process substitution from a script」<br>「selects and displays the L07 theme」<br>`t/e2e/test-smoke.lisp`<br>「replaces the process with exec in a batch command」<br>「uses nshell builtins in a batch command」<br>「passes shell command arguments and standard input」<br>「executes a batch command with redirection」<br>「executes a batch command from standard input」 |
| `A13-config-error-keeps-prompt` | `t/integration/test-file-config.lisp`<br>「A13 malformed startup config reports its path」 |
| `B07-B08-interactive-callers`<br>`C18-approx-sigpipe-is-quiet` | `t/e2e/test-smoke-script.lisp`<br>「C18 external SIGPIPE pipeline remains quiet」<br>`t/e2e/test-smoke.lisp`<br>「B07 interactive flag runs caller input under PTY」 |
| `C01-pty-paste` | `t/e2e/test-smoke.lisp`<br>「C01 bracketed paste executes command under PTY」 |
| `C03-path-search-and-absolute-path`<br>`C04-missing-command-suggestion-and-status`<br>`C05-last-exit-status-is-visible`<br>`C06-pipeline-streams-all-stages` | `t/e2e/test-smoke.lisp`<br>「resolves relative PATH entries and absolute executable paths」<br>「reports a missing command and its suggestion」<br>「expands the quoted status of the previous command」<br>「streams output through all three external pipeline stages」 |
| `C07-redirection-family`<br>`C08-here-doc-and-here-string` | `t/e2e/test-smoke-script.lisp`<br>「rejects the C08 quoted heredoc before executing the script」<br>「runs the script redirection family」 |
| `C09-background-command-returns`<br>`C10-short-circuit-followed-by-sequence`<br>`C11-temporary-command-environment` | `t/e2e/test-smoke.lisp`<br>「waits for a background command before the next script command」<br>「executes the sequence after a short circuit」<br>「limits an environment assignment to its command」 |
| `C12-approx-privileged-command-dispatch` | `t/e2e/test-smoke-script.lisp`<br>「C12 dispatches arguments through sudo and doas wrappers」 |
| `C14-tilde-and-brace-expansion`<br>`K07-one-line-source-diagnostic`<br>`O13-script-shebang-and-source`<br>`O14-function-directory-autoload`<br>`O15-asdf-library-load` | `t/e2e/test-smoke-script.lisp`<br>「sources a relative child after the O13 shebang」<br>「autoloads an O14 function from the default HOME directory」<br>「loads the O15 ASDF library from a script」<br>`t/e2e/test-smoke.lisp`<br>「reports the source filename for a script parse error」<br>「expands a home directory and brace arguments in batch commands」 |
| `D12-ctrl-c-stops-foreground-child`<br>`E02-bg-resumes-stopped-descendant`<br>`E02-fg-bg-and-jobs`<br>`E06-completion-notification-and-removal`<br>`E07-pipeline-is-one-stopped-job`<br>`E09-script-job-state-updates` | `t/e2e/test-smoke.lisp`<br>「interrupts a foreground child group and runs the next command」<br>「reports and removes completed background jobs at the prompt」<br>「updates the job list during script execution」<br>`t/integration/test-process.lisp`<br>「registers a stopped pipeline as one job and can continue afterward」<br>`t/unit/test-builtins-jobs.lisp`<br>「resumes a stopped descendant in the background」<br>「lists, resumes, and waits for a stopped job」 |
| `F10-unicode-grapheme-cursor-edit`<br>`G03-undo-redo`<br>`G12-approx-grapheme-cursor-boundary` | `t/e2e/test-smoke-editing.lisp`<br>「G03 undo after redo restores the command」<br>`t/unit/test-east-asian-width.lisp`<br>「F10 G12 moves left across a grapheme before insertion」 |
| `F11-16-color-sgr`<br>`F11-256-color-sgr`<br>`F11-no-color-sgr`<br>`K01-command-existence-colors`<br>`K05-string-highlighting` | `t/unit/test-highlight.lisp`<br>「F11 detects and renders 16 color」<br>「F11 detects and renders 256 color」<br>「F11 detects and renders no color」<br>「K05 renders quoted text in 256 color」<br>「K01 renders an unknown command in error color」 |
| `G01-approx-emacs-case-transform`<br>`G01-case-conversion`<br>`G01-word-transpose` | `t/integration/test-file-config.lisp`<br>「G01 startup configuration installs editing bindings」 |
| `G01-approx-emacs-transpose`<br>`G01-word-forward-motion` | `t/unit/test-input-state-commands.lisp`<br>「G01 transpose at end of line」<br>`t/unit/test-input-state-navigation.lisp`<br>「G01 word forward motion and kill」 |
| `G01-approx-emacs-word-delete` | `t/e2e/test-smoke.lisp`<br>「G01 word deletion executes edited command」 |
| `G01-char-transpose` | `t/e2e/test-smoke.lisp`<br>「G01 character transpose executes edited command」 |
| `G01-word-motion-deletion` | `t/unit/test-repl-rendering.lisp`<br>「G01 redraws line after word deletion」 |
| `G02-approx-vi-mode-editing` | `t/e2e/test-smoke.lisp`<br>「G02 vi append at end executes edited input」 |
| `G02-delete-a-word`<br>`G02-delete-inner-word` | `t/e2e/test-smoke.lisp`<br>「G02 delete around word executes edited command」<br>「G02 delete inner word executes edited command」 |
| `G02-goto-end` | `t/e2e/test-smoke.lisp`<br>「G02 vi goto end executes appended text」 |
| `G02-undo-find-replace-repeat`<br>`G02-yank-put-inner-word` | `t/unit/test-input-state-vi.lisp`<br>「G02 vi repeat after undo」<br>「G02 vi yank inner word and put」 |
| `G02-vi-e-nfd-grapheme-boundary` | `t/e2e/test-smoke.lisp`<br>「G02 vi deletes an entire decomposed grapheme」 |
| `G04-approx-kill-ring-yank`<br>`G04-kill-ring-yank-pop` | `t/e2e/test-smoke-editing.lisp`<br>「G04 yank pop selects the previous killed word」<br>`t/e2e/test-smoke-input.lisp`<br>「G04 inserts killed text after later typing」 |
| `G05-approx-multiline-buffer-navigation` | `t/e2e/test-smoke.lisp`<br>「G05 multiline navigation edits the earlier command under PTY」 |
| `G06-nested-matching-delimiters` | `t/unit/test-input-state-continuation.lisp`<br>「G06 redraw highlights nested matching delimiters」 |
| `G08-structural-editing` | `t/unit/test-input-state-structural-editing.lisp`<br>「G08 nested structural editing restores killed expressions」 |
| `G09-approx-balanced-parentheses-before-enter` | `t/e2e/test-smoke.lisp`<br>「G09 balanced multiline input executes under PTY」 |
| `G11-clear-screen-keeps-prompt`<br>`G11-clear-screen` | `t/e2e/test-smoke.lisp`<br>「G11 ctrl-l clears the terminal under PTY」<br>`t/unit/test-repl-rendering.lisp`<br>「G11 clear screen does not redraw prior output」 |
| `G12-grapheme-boundary`<br>`G13-ctrl-y-yank`<br>`G13-ctrl-y-yanks-killed-text` | `t/e2e/test-smoke.lisp`<br>「G12 backspace deletes an entire grapheme under PTY」<br>「G13 yank executes the restored command under PTY」<br>「G13 yanked expansion runs and accepts another command」 |
| `H01-history-persists-after-exit` | `t/e2e/test-history.lisp`<br>「e2e-history-saves-unexpanded-command-in-default-home」 |
| `H02-approx-seeded-session-history`<br>`H02-live-history-shared-between-sessions` | `t/e2e/test-history.lisp`<br>「e2e-history-searches-seeded-session-history」<br>「e2e-history-shares-live-session-records」 |
| `H03-duplicate-entry-suppression`<br>`H04-leading-space-is-not-saved` | `t/unit/test-repl-history-refresh.lisp`<br>「repl-suppresses-consecutive-duplicate-history」<br>「repl-omits-leading-space-from-history」 |
| `H05-private-mode-does-not-save-history` | `t/unit/test-repl-execution.lisp`<br>「private-history-loads-existing-without-changing-file」 |
| `H06-multiline-reverse-search` | `t/e2e/test-history.lisp`<br>「e2e-vi-multiline-history-search-and-paste」<br>「repl-search-renders-older-multiline-match」 |
| `H07-approx-history-cwd-and-exit-filters` | `t/e2e/test-history.lisp`<br>「e2e-history-filters-loaded-records」 |
| `H08-delete-history-entry` | `t/unit/test-repl.lisp`<br>「run-repl-deletes-history-from-file-and-memory」 |
| `H09-up-arrow-prefix-search` | `t/e2e/test-history.lisp`<br>「e2e-history-up-searches-current-prefix」 |
| `H10-token-history-search` | `t/unit/test-repl.lisp`<br>「run-repl-searches-loaded-history-and-exits-search」 |
| `H11-last-argument-insertion` | `t/e2e/test-history.lisp`<br>「e2e-history-inserts-last-argument」 |
| `H12-history-expansion` | `t/e2e/test-history.lisp`<br>「e2e-history-expands-previous-command-and-argument」 |
| `H13-malformed-history-recovers` | `t/unit/test-repl.lisp`<br>「run-repl-recovers-and-replays-malformed-history」 |
| `H14-approx-history-timestamp-metadata` | `t/e2e/test-history.lisp`<br>「e2e-history-saves-h14-command-in-default-home」 |
| `H14-history-persists-timestamp-metadata` | `t/unit/test-repl-history-refresh.lisp`<br>「execution-persists-generated-history-metadata」 |
| `H14-history-timestamps-display-utc` | `t/e2e/test-history.lisp`<br>「e2e-history-displays-seeded-utc-timestamp」 |
| `H15-history-ignores-xdg-state-home`<br>`H15-history-uses-xdg-data-home` | `t/e2e/test-history.lisp`<br>「e2e-history-ignores-default-state-directory」<br>「e2e-history-uses-default-data-directory」 |
| `I01-history-autosuggestion`<br>`I07-suggestion-keystrokes-remain-responsive` | `t/e2e/test-history.lisp`<br>「e2e-history-suggestion-clears-after-interrupt」<br>「e2e-history-suggestion-keeps-keys-responsive」 |
| `I02-completion-autosuggestion` | `t/e2e/test-history.lisp`<br>「e2e-completion-suggestion-accepts-word」 |
| `I03-partial-word-suggestion-acceptance` | `t/e2e/test-history.lisp`<br>「e2e-suggestion-accepts-only-quoted-argument」<br>`t/unit/test-input-state-suggestion.lisp`<br>「input-state-alt-right-stops-before-suggested-command-separator」 |
| `I05-cwd-ranked-history-suggestion` | `t/e2e/test-history.lisp`<br>「e2e-history-suggestion-prefers-current-directory」 |
| `I06-enter-does-not-accept-suggestion` | `t/e2e/test-history.lisp`<br>「e2e-enter-does-not-run-suggestion」 |
| `I06-enter-typed-text-only`<br>`I06-paste-enter-typed-text-only` | `t/e2e/test-history.lisp`<br>「e2e-enter-executes-typed-text-with-v2-history-suggestion」<br>「e2e-enter-executes-pasted-text-with-v2-history-suggestion」 |
| `J01-command-name`<br>`J02-symlink-target-kind-cache-invalidation`<br>`J02-bare-file-completion`<br>`J02-filename-variants`<br>`J12-large-directory-completion`<br>`J12-twenty-thousand-entry-directory` | `t/e2e/test-smoke.lisp`<br>「completes command names through main」<br>「updates symlink completion after its target changes kind」<br>「completes bare file names through main」<br>「completes file name variants through main」<br>「completes a directory of twenty thousand files through main」 |
| `J06-catalog-subcommands`<br>`J07-ssh-hostname`<br>`J08-make-target`<br>`J09-approx-kill-completion`<br>`J10-environment-variable-name`<br>`J11-wrapper-command-completion`<br>`J14-case-and-fuzzy-match` | `t/unit/test-builtin-shell-extras.lisp`<br>「complete-C-ssh-reads-hosts-from-the-ssh-files-under-home」<br>「completes make targets from the current directory」<br>「completes variables and usernames from the shell environment」<br>`t/unit/test-builtins-core-complete.lisp`<br>「completes registered arguments case insensitively and fuzzily」<br>`t/unit/test-completion-dynamic.lisp`<br>「completes signal names from a bare dash」<br>`t/unit/test-repl-completion-data.lisp`<br>「completes scenario catalog subcommands」<br>「completes scenario wrapped subcommands」 |
| `J14-fuzzy-match-insertion-pty`<br>`J15-sexp-context`<br>`J16-approx-user-defined-completion` | `t/unit/test-completion-context.lisp`<br>「completes a command in an unfinished sexp」<br>`t/unit/test-repl-rendering.lisp`<br>「inserts fuzzy completion before executing the function」<br>「renders registered completion and clears it on ctrl-c」 |
| `J17-ctrl-c-immediate-next-command` | `t/e2e/test-smoke.lisp`<br>「executes the next command after immediate completion cancellation」 |
| `K02-existing-path-is-underlined` | `t/e2e/test-signals.lisp`<br>「K02 highlights a relative path in a PTY」<br>`t/unit/test-highlight.lisp`<br>「K02 underlines only the existing relative path」 |
| `K03-redirection-target-is-not-an-error` | `t/e2e/test-smoke.lisp`<br>「K03 redirects and reads a relative file in a PTY」<br>`t/unit/test-builtins-source-pipeline.lisp`<br>「K03 sources a relative redirection in the current directory」 |
| `K04-unbalanced-parenthesis-diagnostic` | `t/e2e/test-smoke.lisp`<br>「K04 cancels an incomplete form and executes the next command」 |
| `L01-left-and-right-prompt` | `t/e2e/test-signals.lisp`<br>「applies L01 left and right prompts in a PTY」 |
| `L02-slow-git-status-does-not-block-input` | `t/e2e/test-signals.lisp`<br>「accepts L02 input while git status is running」 |
| `L03-status-duration-jobs-prompt-segments` | `t/e2e/test-smoke.lisp`<br>「L03 renders status prompt segments and preserves failure status」 |
| `L04-approx-transient-prompt-keeps-current-prompt` | `t/e2e/test-smoke-input.lisp`<br>「executes L04 commands in order in a PTY」 |
| `L05-approx-custom-prompt-format` | `t/e2e/test-signals.lisp`<br>「applies L05 prompt and retains it after a command」 |
| `L06-approx-narrow-terminal-redraw` | `t/e2e/test-signals.lisp`<br>「executes L06 input after Home and End in a narrow PTY」<br>`t/unit/test-input-state-navigation.lisp`<br>「L06 moves across and redraws a long input at width 20」 |
| `M01-cd-dash`<br>`M02-logical-pwd-and-pwd-variable`<br>`M05-pushd-popd-stack-round-trip`<br>`N01-session-variable`<br>`N02-export-reaches-child-process`<br>`N03-colon-separated-path-list`<br>`N04-unset-removes-variable`<br>`N05-approx-lexical-let-scope`<br>`N07-status-and-pipeline-status`<br>`O11-native-arithmetic` | `t/e2e/test-smoke-script.lisp`<br>「M01 cd dash returns to the previous directory」<br>「M02 logical pwd resolves symlink parent」<br>「M05 pushd popd returns to the first directory」<br>「N05 lexical scope restores the shell variable」<br>「N07 script reports both pipeline statuses」<br>「O11 arithmetic result is a command argument」<br>`t/e2e/test-smoke.lisp`<br>「reads a session variable in the same command」<br>「exports a variable to a child process」<br>「exports a path list separated by colons」<br>「reports an unset variable as absent」 |
| `O02-command-island-evaluation`<br>`O03-let-and-set`<br>`O04-control-forms`<br>`O05-nested-command-definitions`<br>`O06-macro-expansion`<br>`O08-structured-pipeline`<br>`O09-json-tsv-lines-conversion`<br>`O10-regex-and-string-library`<br>`O12-comments` | `t/e2e/test-smoke-script.lisp`<br>「O06-macro-expansion」<br>「O08-structured-pipeline」<br>「O09-json-tsv-lines-conversion」<br>「O10-regex-and-string-library」<br>「O12-comments」<br>`t/e2e/test-smoke.lisp`<br>「evaluates variables and expression islands together」<br>「retains the shell variable after a lexical binding」<br>「runs the selected control-form branches」<br>「runs functions defined at the top level and inside when」 |
| `O07-interactive-command-failed-restart` | `t/e2e/test-smoke.lisp`<br>「O07 continues from the restart menu in a PTY」<br>`t/unit/test-command-failure.lisp`<br>「O07 displays the restart menu and continues the nested function」 |
| `P01-xdg-init-file` | `t/e2e/test-smoke.lisp`<br>「P01 loads XDG init before interactive evaluation」 |
| `P02-conf-d-order` | `t/e2e/test-smoke.lisp`<br>「P02 sources init and conf.d in order before input」 |
| `P03-function-directory` | `t/e2e/test-smoke.lisp`<br>「P03 autoloads a function and continues interactive input」 |
| `P04-abbreviation-expansion` | `t/e2e/test-smoke-input.lisp`<br>「P04 registers and executes the expanded abbreviation」<br>`t/e2e/test-smoke.lisp`<br>「P04 executes an abbreviation in an interactive PTY」 |
| `P06-key-binding` | `t/e2e/test-smoke.lisp`<br>「P06 ctrl-k clears a command in a PTY」<br>`t/unit/test-builtin-bind.lisp`<br>「P06 binds ctrl-k and clears input before execution」 |
| `P08-prompt-format` | `t/e2e/test-smoke.lisp`<br>「P08 renders the expanded prompt in a PTY」<br>`t/unit/test-prompt-format.lisp`<br>「P08 applies and renders an expanded prompt format」 |
| `P11-continue-after-config-error` | `t/e2e/test-smoke.lisp`<br>「P11 recovers from config error in a PTY」<br>`t/integration/test-file-config.lisp`<br>「P11 continues after a real config error」 |
| `Q02-bounded-recursion-recovery` | `t/e2e/test-smoke.lisp`<br>「Q02 recovers from bounded recursion in a PTY」<br>`t/unit/test-repl-execution.lisp`<br>「Q02 bounds an S-expression function and recovers」 |
| `Q04-cancel-completion` | `t/e2e/test-smoke-input.lisp`<br>「Q04 completes ec and clears the completion on Ctrl-C」<br>`t/e2e/test-smoke.lisp`<br>「Q04 cancels completion and runs the next command in a PTY」 |
| `Q05-git-probe-timeout-does-not-block-input` | `t/e2e/test-signals.lisp`<br>「accepts Q05 input while git symbolic-ref is running」 |
| `Q08-normal-key-handler-remains-usable` | `t/e2e/test-smoke.lisp`<br>「Q08 handles Ctrl-F and executes the next command in a PTY」<br>`t/unit/test-repl-execution.lisp`<br>「Q08 processes Ctrl-F and remains usable」 |
| `S01-ask-mode-cancel`<br>`S02-proposal-awaits-approval`<br>`S03-explains-last-failure` | `t/unit/test-input-state-ask.lisp`<br>「s01-ctrl-c-cancels-ask-and-next-command-executes」<br>`t/unit/test-repl-ask.lisp`<br>「s02-proposal-awaits-approval-and-cancels」<br>「s03-explain-cancel-keeps-shell-usable」 |
| `S04-approves-agent-steps-individually`<br>`S06-classifies-and-gates-sexp-proposals` | `t/e2e/test-smoke.lisp`<br>「e2e-s06-safe-proposal-and-canceled-delete」<br>`t/unit/test-agent-mode.lisp`<br>「s04-approves-one-step-and-skips-the-next」 |
| `S05-noninteractive-ai-status` | `t/e2e/test-smoke-script.lisp`<br>「e2e-main-script-ai-status-is-disabled」 |
| `S07-shell-without-claude`<br>`S07-cancel-resumes-after-new-request` | `t/unit/test-agent-mode.lisp`<br>「s07-startup-error-leaves-shell-usable」<br>`t/unit/test-assistant-model-boundary.lisp`<br>「s07-canceled-version-probe-never-finishes」<br>`t/unit/test-repl-assistant-poll.lisp`<br>「s07-agent-cancel-startup-and-new-proposal」 |
| `T01-platform-support-matches-flake`<br>`T02-etc-shells-guidance` | `t/unit/test-static-checks.lisp`<br>「matches documented platforms to the flake」<br>「documents registration as a login shell」 |
| `T05-legacy-history-import-is-idempotent` | `t/e2e/test-smoke.lisp`<br>「T05 imports legacy history once across two PTY sessions」<br>`t/integration/test-file-history.lisp`<br>「T05 imports once across sessions with a history search」 |
| `T05-legacy-history-load` | `t/e2e/test-smoke.lisp`<br>「T05 searches imported legacy history in a PTY」<br>`t/integration/test-file-history.lisp`<br>「T05 imports legacy history before history search」 |
| `U03-tmux-screen-terminal` | `t/e2e/test-signals.lisp`<br>「executes U03 marker in a screen terminal」<br>`t/unit/test-theme-style.lisp`<br>「detects screen and tmux terminal capabilities」 |
| `WP-E03-blank-continuation-keeps-shell-alive` | `t/unit/test-input-state-continuation.lisp`<br>「E03 blank continuation remains incomplete」<br>`t/unit/test-repl-execution.lisp`<br>「E03 blank continuation executes then accepts another command」 |
| `WP-R10-whitespace-keeps-repl-alive` | `t/unit/test-repl-execution.lisp`<br>「R10 whitespace execution resets the edit state」<br>`t/unit/test-repl.lisp`<br>「R10 whitespace input keeps the repl alive」 |

## golden へ移したシナリオ

実行を `t/golden/` のケースへ移したシナリオ。J03・J04 は補完の候補生成を単体テストへ、実行を golden へ分けた。

| 削除したシナリオ ID | 置き換えテスト |
|---|---|
| `A12-no-config-skips-startup`<br>`B02-approx-remote-shell-command-contract`<br>`C02-quoted-unicode-arguments`<br>`C13-glob-patterns-and-unmatched-path`<br>`C15-approx-captured-command-value`<br>`E03-kill-percent-one`<br>`E04-disown-removes-job`<br>`E05-wait-collects-background-status`<br>`J02-same-second-directory-cache-invalidation`<br>`K06-sexp-and-command-island-evaluation`<br>`P07-theme-selection`<br>`P10-completion-definition`<br>`Q01-no-debug-dump` | `t/golden/A12-no-config-skips-startup.json`<br>`t/golden/B02-approx-remote-shell-command-contract.json`<br>`t/golden/C02-quoted-unicode-arguments.json`<br>`t/golden/C13-glob-patterns-and-unmatched-path.json`<br>`t/golden/C15-approx-captured-command-value.json`<br>`t/golden/E03-kill-percent-one.json`<br>`t/golden/E04-disown-removes-job.json`<br>`t/golden/E05-wait-collects-background-status.json`<br>`t/golden/J02-same-second-directory-cache-invalidation.json`<br>`t/golden/K06-sexp-and-command-island-evaluation.json`<br>`t/golden/P07-theme-selection.json`<br>`t/golden/P10-completion-definition.json`<br>`t/golden/Q01-no-debug-dump.json` |
| `J03-cd-and-cdpath` | `t/golden/J03-cd-and-cdpath.json`<br>`t/unit/test-completion-context.lisp`<br>「cd-completes-directories-under-cdpath-entries」 |
| `J04-home-and-variable-path` | `t/golden/J04-home-and-variable-path.json`<br>`t/unit/test-completion-context.lisp`<br>「completes-a-relative-variable-path-before-the-closing-paren」<br>`t/unit/test-completion-dynamic.lisp`<br>「tilde-prefix-completion-lists-files-beneath-the-injected-home」 |


## batch のシナリオの置き換え

最後の batch のシナリオを削除し、batch の実行を外した。A06・C17・K08・O07・C06・O01・O17・P05 は新しく足した e2e で、B01-B06・B03・C01 は既存のテストが同じ入口と出力を確かめている。K06・P07・P10・Q01 は実行を golden へ移したうえで、スクリプトの入口を確かめる e2e を足した。

| 削除したシナリオ ID | 置き換えテスト |
|---|---|
| `A06-login-environment` | `t/e2e/test-smoke-script.lisp`<br>「hands USER, SHELL and SHLVL from the caller to the -l -c child unchanged」 |
| `C17-approx-large-binary-and-invalid-utf8-output` | `t/e2e/test-smoke-script.lisp`<br>「writes a large output followed by a NUL and a raw 0xFF byte unchanged」 |
| `K08-macro-expansion-error-location` | `t/e2e/test-smoke-script.lisp`<br>「reports a macro expansion error as E_LISP_ERROR at the call site and exits 1」 |
| `O07-conditional-and-handler-case` | `t/e2e/test-smoke-script.lisp`<br>「O07 skips a false when body」<br>「O07 catches a missing external command with handler-case inside a function body」<br>「O07 top-level handler-case does not run its clause for a missing command and exits 127 (S3)」 |
| `B01-B06-shell-caller-handoff` | `t/e2e/test-smoke-script.lisp`<br>「e2e-main-shell-command-delegates-with-argv-and-login-config」 |
| `B03-approx-remote-copy-output-is-clean` | `t/e2e/test-smoke.lisp`<br>「e2e-main-adjacent-quoted-fragments-concatenate」 |
| `C01-batch-script` | `t/e2e/test-smoke-script.lisp`<br>「e2e-main-script-preserves-flag-like-argv」 |
| `C06-pipeline-streams-mixed-stages` | `t/e2e/test-smoke-script.lisp`<br>「pipes a builtin echo into an external cat in an S-expression pipeline」 |
| `O01-bare-line-sugar` | `t/e2e/test-smoke-script.lisp`<br>「runs an S-expression line and a bare line from one script」 |
| `O17-force-external-command` | `t/e2e/test-smoke-script.lisp`<br>「forces an external printf with a caret head」 |
| `P05-alias-expansion` | `t/e2e/test-smoke-script.lisp`<br>「expands an alias defined earlier in the script」 |
| `K06-sexp-and-command-island-evaluation` | `t/e2e/test-smoke-script.lisp`<br>「runs a command island and an unquoted value inside a progn」 |
| `P07-theme-selection` | `t/e2e/test-smoke-script.lisp`<br>「shows the selected theme after theme use」 |
| `P10-completion-definition` | `t/e2e/test-smoke-script.lisp`<br>「offers an option registered with complete -c to complete -C」 |
| `Q01-no-debug-dump` | `t/e2e/test-smoke-script.lisp`<br>「reports a stray close paren as a parse error without a debug dump」 |


## S1-07 で削除したシナリオ

| シナリオ ID | 削除の理由 |
|---|---|
| `A01-terminal-launch` | 実 PTY で外部コマンドの入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `A02-tmux-pane-start` | tmux 固有の assertion はなく、同じ入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D01-approx-editor-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D02-approx-pager-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D03-approx-monitor-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D04-approx-remote-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D05-approx-fzf-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D07-approx-password-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D08-approx-repl-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `D10-approx-container-tty` | 実 PTY で前景コマンドの端末入出力と終了を `t/e2e/test-job-control.lisp` が検証する。 |
| `F01-approx-cooked-mode-after-crash` | 同じ手順と期待値を `t/scenarios/D11/approx-cooked-mode-after-crash.json` が検証する。 |
| `F09-approx-mouse-report-default-off` | F4 でマウス機能を削除したため、既定でオフにする検証は不要になった。 |
| `J17-approx-unknown-command-learning-responsiveness` | 補完の取消しと assistant が起動しないことを `t/unit/test-repl-rendering.lisp` が検証する。 |
| `J18-approx-completion-candidate-preview` | 登録した候補のプレビューと取消しを `t/unit/test-repl-rendering.lisp` が検証する。 |
| `U02-osc-133-markers` | 同じ OSC 133 の順序と終了を `t/scenarios/F07/approx-osc-133-prompt.json` が検証する。 |
| `J02-filename-insertion-pty` | 空白と Unicode のファイル名の挿入を `t/unit/test-repl-rendering.lisp` が検証する。 |
