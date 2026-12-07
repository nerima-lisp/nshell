# P1-7c シナリオの assertion とテストの対応

[P1-7c-scenario-corpus.md](P1-7c-scenario-corpus.md) の付録です。この付録はコーパスに残っているシナリオだけを扱います。見直しで [残す] に変えたシナリオ、[golden へ移す] でケースをこれから作るシナリオ、そして節が残っている現行のシナリオです。

各節では assertion ごとに、それを確かめているテストのファイル・行・名前と、テストの本文のどこが対応するかを書いています。確かめているテストが「なし」の assertion は、本文の「削除の前に」のテストで確かめるか、[残す] のシナリオが PTY で確かめます。[golden へ移す] のシナリオについては、`t/golden/<id>.json` に置くケースを書いています。

コーパスから外したシナリオの節は、assertion ごとの記録も合わせて削除しました。外したシナリオと代替テストの対応は `t/scenarios/coverage.md` に、元の記録はこのファイルの git 履歴に、現在のコーパスは `t/scenarios/expected-scenarios.json` にあります。各節の [削除] は P1-7c 時点の判定で、P2-6b の結果と一致しない節もあります。

本文の表で [残す] としたシナリオは原則ここに載せていませんが、見直しで [残す] に変えた B09・B10・D06・E08 は、対応するテストがない assertion を示すために載せています。残す理由は本文の表にあります。

### A01-terminal-launch

`t/scenarios/A01/approx-terminal-launch.json` [削除]

シナリオの入口: 実 PTY の対話 REPL (キー入力 → 行エディタ → 送信 → 実行 → 端末への出力、exit/Ctrl-D で終了)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "A01_TERMINAL_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 実 PTY の対話 REPL に外部コマンドの行を打ち、その出力が端末出力に届くことを確かめる (terminal.txt の外部 cat の出力と同じ種類の値) |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 同じテストが最後に exit を書き、%assert-pty-child-exit で終了コード 0 を確かめる |
| `steps[2].contains` | "A01_TERMINAL_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが外部コマンドの出力を待ってから exit に進む |

### A02-tmux-pane-start

`t/scenarios/A02/approx-tmux-pane-start.json` [削除]

シナリオの入口: 実 PTY の対話 REPL (キー入力 → 行エディタ → 送信 → 実行 → 端末への出力、exit/Ctrl-D で終了)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "A02_PANE_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 実 PTY の対話 REPL に外部コマンドの行を打ち、その出力が端末出力に届くことを確かめる (pane.txt の外部 cat の出力と同じ種類の値) |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 同じテストが最後に exit を書き、%assert-pty-child-exit で終了コード 0 を確かめる |
| `steps[2].contains` | "A02_PANE_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが外部コマンドの出力を待ってから exit に進む |

### A06-login-environment

`t/scenarios/A06/login-environment.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stdout.contains[0]` | "A06_OK\|r04-user\|/r04-login-shell\|" | なし | e2e は -c に USER・SHELL・SHLVL を渡しておらず、環境変数が /bin/sh に引き継がれることを確かめるテストがない |
| `expected.stderr.equals` | "" | `t/e2e/test-smoke-script.lisp:55` it "e2e-main-shell-command-delegates-with-argv-and-login-config" | -c 委譲の stderr が "" であることを確かめる |
| `expected.exit_code` | 0 | なし | スクリプトは条件が外れると exit 91 になる。環境の引き継ぎを確かめるテストがないので、この 0 は対応しない |

### A12-no-config-skips-startup

`t/scenarios/A12/no-config-skips-startup.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/argument-not-allowed",
          "text": "arguments outside the command's allowed form: A12_NO_CONFIG_OK\\n"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 17,
      "lines": 1,
      "text": "A12_NO_CONFIG_OK\n",
      "truncated": false
    }
  },
  "files": {
    "config/nshell/init.lisp": "(echo A12_CONFIG_WAS_LOADED)\n"
  },
  "input": "printf \"A12_NO_CONFIG_OK\\n\""
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### B01-B06-shell-caller-handoff

`t/scenarios/B01/shell-caller-handoff.json` [削除]

シナリオの入口: argv `-c TEXT` で nshell main を起動 (-c は /bin/sh に委譲)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stdout.equals` | "R04_CALLER_EDITOR\nR04_CALLER_SSH\nR04_CALLER_TRANSFER\nR04_CALLER_GIT\nR04_CALLER_MAKE\nR04_CALLER_AUTOMATION\n" | `t/e2e/test-smoke-script.lisp:55` it "e2e-main-shell-command-delegates-with-argv-and-login-config" | argv `-c TEXT` (-l なし。別ケースで -ilc) で main をサブプロセス起動 (%run-nshell-main) | はい | argv -c の printf スクリプトを main から /bin/sh に委譲し、stdout が sh の出力と完全一致することを確かめる。for ループは /bin/sh がそのまま実行する |
| `expected.stderr.equals` | "" | `t/e2e/test-smoke-script.lisp:55` it "e2e-main-shell-command-delegates-with-argv-and-login-config" | argv `-c TEXT` (-l なし。別ケースで -ilc) で main をサブプロセス起動 (%run-nshell-main) | はい | 同じテストで -c 委譲の stderr "" を確かめる |
| `expected.exit_code` | 0 | `t/e2e/test-smoke-script.lisp:55` it "e2e-main-shell-command-delegates-with-argv-and-login-config" | argv `-c TEXT` (-l なし。別ケースで -ilc) で main をサブプロセス起動 (%run-nshell-main) | はい | 同じテストの -c "" で終了コード 0 を確かめる |

### B02-approx-remote-shell-command-contract

`t/scenarios/B02/approx-remote-shell-command-contract.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "error": {
      "code": "E_COMMAND_FAILED",
      "message": "the command exited with status 23"
    },
    "nshell_api": 1,
    "ok": false,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/argument-not-allowed",
          "text": "arguments outside the command's allowed form: B02_REMOTE_COMMAND\\n"
        },
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 23,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 19,
      "lines": 1,
      "text": "B02_REMOTE_COMMAND\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "printf \"B02_REMOTE_COMMAND\\n\"; exit 23"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### B03-approx-remote-copy-output-is-clean

`t/scenarios/B03/approx-remote-copy-output-is-clean.json` [削除]

シナリオの入口: nshell --command TEXT (バッチ、command 種)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stdout.equals` | "B03_MACHINE_OUTPUT\n" | `t/e2e/test-smoke.lisp:427` it "e2e-main-adjacent-quoted-fragments-concatenate" | nshell --command TEXT を main サブプロセスで実行 (%run-nshell-main) | はい | --command で printf の書式の \n を解釈させ、stdout が "ab\n" と完全一致することを確かめる |
| `expected.stderr.equals` | "" | `t/e2e/test-smoke.lisp:427` it "e2e-main-adjacent-quoted-fragments-concatenate" | nshell --command TEXT を main サブプロセスで実行 (%run-nshell-main) | はい | 同じテストで stderr "" を確かめる |
| `expected.exit_code` | 0 | `t/e2e/test-smoke.lisp:427` it "e2e-main-adjacent-quoted-fragments-concatenate" | nshell --command TEXT を main サブプロセスで実行 (%run-nshell-main) | はい | 同じテストで終了コード 0 を確かめる |

### B09-pty-command-uses-nshell-builtins

`t/scenarios/B09/pty-command-uses-nshell-builtins.json` [残す]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.equals` | "R04_NSHELL_PTY_BUILTIN_GUARD\r\n" | なし | 端末上の --command で端末設定が変わらないことは `t/e2e/test-smoke.lisp:335` が見るが、出力の中身は見ない。端末に "R04_NSHELL_PTY_BUILTIN_GUARD\r\n" だけが出て制御列などが混ざらないことを確かめるテストがない |
| `expected.exit_code` | 0 | なし | tty 上のバッチ実行の終了コードを確かめるテストは、--command true の端末設定比較 (:335) だけで、終了コードは %assert-pty-child-exit の 0 を見る。stream と合わせた確認ではない |

### B10-login-command-environment

`t/scenarios/B10/login-command-environment.json` [残す]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.equals` | "B10_PATH_OK\r\n" | なし | e2e は --config で渡した設定の export が -ilc env に届き、設定の echo が stdout に出ないことを確かめる。既定の設定パス ($HOME/.config/nshell/init.lisp) から読むこと、export した PATH で /bin/sh がコマンドを探すこと、tty 上で端末に "B10_PATH_OK\r\n" だけが出ることを確かめるテストがない |
| `expected.exit_code` | 0 | `t/e2e/test-smoke-script.lisp:55` it "e2e-main-shell-command-delegates-with-argv-and-login-config" | -ilc env の終了コード 0 を確かめる |

### C01-batch-script

`t/scenarios/C01/batch-script.json` [削除]

シナリオの入口: nshell FILE.nsh のスクリプトモード (バッチ、script 種)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stdout.contains[0]` | "SCENARIO_SCRIPT_OK" | `t/e2e/test-smoke-script.lisp:30` it "e2e-main-script-preserves-flag-like-argv" | スクリプトファイルを argv に渡して main サブプロセスで実行 (%assert-nshell-main-result) | はい | スクリプトファイルの bare の "echo arg=$argv[1]" を実行し、stdout にその出力が出ることを確かめる |
| `expected.stderr.equals` | "" | `t/e2e/test-smoke-script.lisp:30` it "e2e-main-script-preserves-flag-like-argv" | スクリプトファイルを argv に渡して main サブプロセスで実行 (%assert-nshell-main-result) | はい | %assert-nshell-main-result がスクリプト実行の stderr "" を確かめる |
| `expected.exit_code` | 0 | `t/e2e/test-smoke-script.lisp:30` it "e2e-main-script-preserves-flag-like-argv" | スクリプトファイルを argv に渡して main サブプロセスで実行 (%assert-nshell-main-result) | はい | スクリプト実行の終了コード 0 を確かめる |

### C02-quoted-unicode-arguments

`t/scenarios/C02/quoted-unicode-arguments.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/argument-not-allowed",
          "text": "arguments outside the command's allowed form: <%s>\\n"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 31,
      "lines": 3,
      "text": "<a b>\n<雪だるま>\n<quote:\">\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "printf \"<%s>\\n\" \"a b\" \"雪だるま\" \"quote:\\\"\""
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### C06-pipeline-streams-mixed-stages

`t/scenarios/C06/pipeline-streams-mixed-stages.json` [削除]

シナリオの入口: nshell FILE.nsh のスクリプトモード (バッチ、script 種)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stdout.equals` | "C06_MIXED_STREAM\n" | `t/spec/probes.lisp:217` it "language-probe pipe-sexp v0.7.0 baseline" | NSHELL_BIN のバイナリに case.nsh を渡すスクリプトモード (`t/spec/support.lisp:281` %run-probe) | はい | スクリプトモードで (\| (echo hi) (tr a-z A-Z)) を実行し、stdout が "HI\n" と一致することを確かめる (`docs/design/conformance/language-probes-v0.7.0.json` の pipe-sexp)。ビルトインから外部へ流す S 式パイプラインで、シナリオと同じ種類 |
| `expected.stderr.equals` | "" | `t/spec/probes.lisp:217` it "language-probe pipe-sexp v0.7.0 baseline" | NSHELL_BIN のバイナリに case.nsh を渡すスクリプトモード (`t/spec/support.lisp:281` %run-probe) | はい | 同じ probe で stderr "" を確かめる |
| `expected.exit_code` | 0 | `t/spec/probes.lisp:217` it "language-probe pipe-sexp v0.7.0 baseline" | NSHELL_BIN のバイナリに case.nsh を渡すスクリプトモード (`t/spec/support.lisp:281` %run-probe) | はい | 同じ probe で終了コード 0 を確かめる |

### C13-glob-patterns-and-unmatched-path

`t/scenarios/C13/glob-patterns-and-unmatched-path.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/argument-not-allowed",
          "text": "arguments outside the command's allowed form: %s\\n"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 55,
      "lines": 1,
      "text": "W_NO_MATCH: behavior will change; use \"no-match-*.zzz\"\n",
      "truncated": false
    },
    "stdout": {
      "bytes": 108,
      "lines": 10,
      "text": "file1.txt\nfile2.txt\nplain.txt\nfile1.txt\nfile2.txt\nfile1.txt\nfile2.txt\nplain.txt\nsub/deep.txt\nno-match-*.zzz\n",
      "truncated": false
    },
    "warnings": [
      {
        "code": "W_NO_MATCH",
        "fixes": [
          {
            "input": "printf '%s\\n' *.txt file?.txt **/*.txt \"no-match-*.zzz\""
          }
        ],
        "message": "behavior will change; use \"no-match-*.zzz\"",
        "span": {
          "column": 40,
          "end": 54,
          "line": 1
        }
      }
    ]
  },
  "files": {
    ".hidden.txt": "hidden\n",
    "file1.txt": "one\n",
    "file2.txt": "two\n",
    "plain.txt": "plain\n",
    "sub/deep.txt": "deep\n"
  },
  "input": "printf '%s\\n' *.txt file?.txt **/*.txt no-match-*.zzz"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### C15-approx-captured-command-value

`t/scenarios/C15/approx-captured-command-value.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/environment-assignment",
          "text": "assigning this environment variable can change what the command runs"
        },
        {
          "rule": "classify/argument-not-allowed",
          "text": "arguments outside the command's allowed form: %s\\n"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 10,
      "lines": 1,
      "text": "C15_VALUE\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "value=$(printf C15_VALUE); printf \"%s\\n\" \"$value\""
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### C17-approx-large-binary-and-invalid-utf8-output

`t/scenarios/C17/approx-large-binary-and-invalid-utf8-output.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stdout.contains[0]` | "C17_LARGE" | なし | nshell --command で外部パイプライン yes \| head -n 10000 の大きな出力をそのまま通すことを確かめるテストはない |
| `expected.stdout.contains[1]` | "C17_BINARY" | なし | printf の \000 と \377 は、`t/unit/test-builtins-core.lisp` の「printf-emits-octal-escapes-as-single-octets」がオクテット列に直して比べ、stdout のバイト列は `t/e2e/test-smoke-script.lisp` の「e2e-printf-octal-escapes-real-run」が起動した nshell の stdout で確かめる。1 万行の出力との組み合わせは確かめていない |
| `expected.exit_code` | 0 | なし | この --command 全体 (外部パイプラインのあとに printf) が 0 で終わることを確かめるテストはない。`t/e2e/test-smoke-script.lisp` の --command 系は別の入力 |

### D01-approx-editor-tty

`t/scenarios/D01/approx-editor-tty.json` [削除]

シナリオの入口: 実 PTY の対話 REPL (キー入力 → 行エディタ → 送信 → 実行 → 端末への出力、exit/Ctrl-D で終了)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D01_EDITOR_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 実 PTY に打った前景の sh -c が tty に "tty-read-ready>" を書き、端末出力に届くことを確かめる (READY と同じ種類の値) |
| `expected.stream.contains[1]` | "D01_EDITOR_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | PTY に 1 行書くと sh の read が返り、"tty-input:<accepted-input>" と "tty-stderr-ok" が端末出力に届くことを確かめる (RETURNED と同じ種類の値) |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 前景コマンドの後に exit を書き、%assert-pty-child-exit で終了コード 0 を確かめる |
| `steps[2].contains` | "D01_EDITOR_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-read-ready>" を待ってから入力を書く |
| `steps[5].contains` | "D01_EDITOR_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-stderr-ok" まで読んでから exit を書く |

### D02-approx-pager-tty

`t/scenarios/D02/approx-pager-tty.json` [削除]

シナリオの入口: 実 PTY の対話 REPL (キー入力 → 行エディタ → 送信 → 実行 → 端末への出力、exit/Ctrl-D で終了)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D02_PAGER_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 実 PTY に打った前景の sh -c が tty に "tty-read-ready>" を書き、端末出力に届くことを確かめる (READY と同じ種類の値) |
| `expected.stream.contains[1]` | "D02_PAGER_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | PTY に 1 行書くと sh の read が返り、"tty-input:<accepted-input>" と "tty-stderr-ok" が端末出力に届くことを確かめる (RETURNED と同じ種類の値) |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 前景コマンドの後に exit を書き、%assert-pty-child-exit で終了コード 0 を確かめる |
| `steps[2].contains` | "D02_PAGER_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-read-ready>" を待ってから入力を書く |
| `steps[5].contains` | "D02_PAGER_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-stderr-ok" まで読んでから exit を書く |

### D03-approx-monitor-tty

`t/scenarios/D03/approx-monitor-tty.json` [削除]

シナリオの入口: 実 PTY の対話 REPL (キー入力 → 行エディタ → 送信 → 実行 → 端末への出力、exit/Ctrl-D で終了)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D03_MONITOR_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 実 PTY に打った前景の sh -c が tty に "tty-read-ready>" を書き、端末出力に届くことを確かめる (READY と同じ種類の値) |
| `expected.stream.contains[1]` | "D03_MONITOR_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | PTY に 1 行書くと sh の read が返り、"tty-input:<accepted-input>" と "tty-stderr-ok" が端末出力に届くことを確かめる (RETURNED と同じ種類の値) |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 前景コマンドの後に exit を書き、%assert-pty-child-exit で終了コード 0 を確かめる |
| `steps[2].contains` | "D03_MONITOR_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-read-ready>" を待ってから入力を書く |
| `steps[5].contains` | "D03_MONITOR_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-stderr-ok" まで読んでから exit を書く |

### D04-approx-remote-tty

`t/scenarios/D04/approx-remote-tty.json` [削除]

シナリオの入口: 実 PTY の対話 REPL (キー入力 → 行エディタ → 送信 → 実行 → 端末への出力、exit/Ctrl-D で終了)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D04_REMOTE_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 実 PTY に打った前景の sh -c が tty に "tty-read-ready>" を書き、端末出力に届くことを確かめる (READY と同じ種類の値) |
| `expected.stream.contains[1]` | "D04_REMOTE_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | PTY に 1 行書くと sh の read が返り、"tty-input:<accepted-input>" と "tty-stderr-ok" が端末出力に届くことを確かめる (RETURNED と同じ種類の値) |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 前景コマンドの後に exit を書き、%assert-pty-child-exit で終了コード 0 を確かめる |
| `steps[2].contains` | "D04_REMOTE_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-read-ready>" を待ってから入力を書く |
| `steps[5].contains` | "D04_REMOTE_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-stderr-ok" まで読んでから exit を書く |

### D05-approx-fzf-tty

`t/scenarios/D05/approx-fzf-tty.json` [削除]

シナリオの入口: 実 PTY の対話 REPL (キー入力 → 行エディタ → 送信 → 実行 → 端末への出力、exit/Ctrl-D で終了)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D05_FZF_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 実 PTY に打った前景の sh -c が tty に "tty-read-ready>" を書き、端末出力に届くことを確かめる (READY と同じ種類の値) |
| `expected.stream.contains[1]` | "D05_FZF_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | PTY に 1 行書くと sh の read が返り、"tty-input:<accepted-input>" と "tty-stderr-ok" が端末出力に届くことを確かめる (RETURNED と同じ種類の値) |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | 前景コマンドの後に exit を書き、%assert-pty-child-exit で終了コード 0 を確かめる |
| `steps[2].contains` | "D05_FZF_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-read-ready>" を待ってから入力を書く |
| `steps[5].contains` | "D05_FZF_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY で nshell main を対話起動し、行を PTY に書いて出力を読む (%call-with-job-pty → %e2e-pty-spawn) | はい | シナリオ自身の印を待つ同期。同じテストが "tty-stderr-ok" まで読んでから exit を書く |

### D06-approx-editor-child-tty

`t/scenarios/D06/approx-editor-child-tty.json` [残す]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.contains[0]` | "D06_GIT_EDITOR_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 直接の子 sh が read の前に出す印に当たる: tty-read-ready> が実 PTY に届くことを expect している。 |
| `expected.stream.contains[1]` | "D06_COMMIT_MESSAGE_ACCEPTED" | なし | 孫の sh (editor.sh) が制御端末から read して返ることに当たる。JC149 は直接の子の read だけを試し、孫が前景グループで tty を読むことを確かめるテストはない。 |
| `expected.stream.contains[2]` | "D06_EDITOR_SAVED" | なし | 孫の read が返った後に子が出す印。孫の tty 読み込みに依存するので、上と同じく対応するテストがない。 |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | exit を打った後に %assert-pty-child-exit (`t/e2e/test-smoke.lisp:266`) で子の終了コード 0 を expect している。 |
| `steps[2].contains` | "D06_GIT_EDITOR_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 同期待ち: tty-read-ready> を待ってから入力を書く同じ同期を expect している。 |
| `steps[5].contains` | "D06_EDITOR_SAVED" | なし | 孫の read が返ったことを待つ同期。孫の tty 読み込みを試すテストがないので対応しない。 |

### D07-approx-password-tty

`t/scenarios/D07/approx-password-tty.json` [削除]

シナリオの入口: 実 PTY 上の対話 REPL (キー入力 → 行エディタ → Enter で実行 → 端末への出力)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D07_PASSWORD_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | 前景の sh が tty-read-ready> を出して tty を read するコマンドを PTY に打ち、その出力を確かめている (D07_PASSWORD_READY の代わりのマーカー)。 |
| `expected.stream.contains[1]` | "D07_PASSWORD_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | PTY に accepted-input と改行を書くと read が返り、その後の tty-input:<accepted-input> が届くことを確かめている (D07_PASSWORD_RETURNED の代わり)。 |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | exit を打った後に %assert-pty-child-exit (`t/e2e/test-smoke.lisp:266`) で子の終了コード 0 を確かめている。 |
| `steps[2].contains` | "D07_PASSWORD_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | tty-read-ready> を待ってから入力を書く同じ同期手順で、その出力を確かめている。 |
| `steps[5].contains` | "D07_PASSWORD_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | read の後の tty-input:<…> と tty-stderr-ok まで読み、届くことを確かめている。 |

### D08-approx-repl-tty

`t/scenarios/D08/approx-repl-tty.json` [削除]

シナリオの入口: 実 PTY 上の対話 REPL (キー入力 → 行エディタ → Enter で実行 → 端末への出力)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D08_REPL_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | 前景の sh が tty-read-ready> を出して tty を read するコマンドを PTY に打ち、その出力を確かめている (D08_REPL_READY の代わりのマーカー)。 |
| `expected.stream.contains[1]` | "D08_REPL_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | PTY に accepted-input と改行を書くと read が返り、その後の tty-input:<accepted-input> が届くことを確かめている (D08_REPL_RETURNED の代わり)。 |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | exit を打った後に %assert-pty-child-exit (`t/e2e/test-smoke.lisp:266`) で子の終了コード 0 を確かめている。 |
| `steps[2].contains` | "D08_REPL_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | tty-read-ready> を待ってから入力を書く同じ同期手順で、その出力を確かめている。 |
| `steps[5].contains` | "D08_REPL_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | read の後の tty-input:<…> と tty-stderr-ok まで読み、届くことを確かめている。 |

### D10-approx-container-tty

`t/scenarios/D10/approx-container-tty.json` [削除]

シナリオの入口: 実 PTY 上の対話 REPL (キー入力 → 行エディタ → Enter で実行 → 端末への出力)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "D10_CONTAINER_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | 前景の sh が tty-read-ready> を出して tty を read するコマンドを PTY に打ち、その出力を確かめている (D10_CONTAINER_READY の代わりのマーカー)。 |
| `expected.stream.contains[1]` | "D10_CONTAINER_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | PTY に accepted-input と改行を書くと read が返り、その後の tty-input:<accepted-input> が届くことを確かめている (D10_CONTAINER_RETURNED の代わり)。 |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | exit を打った後に %assert-pty-child-exit (`t/e2e/test-smoke.lisp:266`) で子の終了コード 0 を確かめている。 |
| `steps[2].contains` | "D10_CONTAINER_READY" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | tty-read-ready> を待ってから入力を書く同じ同期手順で、その出力を確かめている。 |
| `steps[5].contains` | "D10_CONTAINER_RETURNED" | `t/e2e/test-job-control.lisp:149` it "e2e-external-command-tty-input-and-live-output" | 実 PTY 上で起動した対話 nshell (%e2e-pty-spawn、キーのバイトを PTY に書いて出力を読む) | はい | read の後の tty-input:<…> と tty-stderr-ok まで読み、届くことを確かめている。 |

### E03-kill-percent-one

`t/scenarios/E03/kill-percent-one.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 11,
      "lines": 1,
      "text": "E03_KILLED\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "sleep 5 & kill %1; wait %1; test $? -ne 0 && jobs && echo E03_KILLED"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### E04-disown-removes-job

`t/scenarios/E04/disown-removes-job.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 34,
      "lines": 2,
      "text": "[1] Running sleep 30\nE04_DISOWNED\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "sleep 30 & jobs; disown %1; jobs; kill $!; echo E04_DISOWNED"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### E05-wait-collects-background-status

`t/scenarios/E05/wait-collects-background-status.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [
      {
        "kind": "writes",
        "path": "e05-child.txt"
      },
      {
        "kind": "reads",
        "path": "e05-child.txt"
      }
    ],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/opaque-wrapper",
          "text": "the command this wrapper runs cannot be checked"
        },
        {
          "rule": "classify/output-redirect",
          "text": "output redirection or process substitution requires confirmation"
        },
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 14,
      "lines": 1,
      "text": "E05_CHILD_DONE",
      "truncated": false
    }
  },
  "files": {},
  "input": "sh -c 'printf E05_CHILD_DONE > e05-child.txt; exit 7' & wait %1; test $? -eq 7 && cat e05-child.txt && jobs"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### E08-ctrl-c-interrupts-whole-pipeline

`t/scenarios/E08/ctrl-c-interrupts-whole-pipeline.json` [残す]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.contains[0]` | "E08_PIPELINE_STARTED_8" | `t/e2e/test-smoke.lisp:683` it "e2e-main-interactive-pty-foreground-pipeline-ignores-external-command-timeout" | 前景の sh -c '...' \| cat の出力が cat を通って実 PTY に届くことを expect している。 |
| `expected.stream.contains[1]` | "E08_PIPELINE_STOPPED" | なし | 最初から前景で起動したパイプラインに Ctrl-C を送った後に次のコマンドが動くことに当たる。JC165 は bg・fg で戻したパイプラインに Ctrl-C を送り、SM532 は単一コマンドなので、この組み合わせを確かめるテストはない。 |
| `expected.exit_code` | 0 | `t/e2e/test-job-control.lisp:165` it "e2e-external-pipeline-stop-bg-fg-interrupt" | exit 0 の後に %assert-pty-child-exit で 0 を expect している。 |
| `steps[2].contains` | "E08_PIPELINE_STARTED_8" | `t/e2e/test-smoke.lisp:683` it "e2e-main-interactive-pty-foreground-pipeline-ignores-external-command-timeout" | 同期待ち: パイプラインの出力が届くのを待つ同じ同期を expect している。 |
| `steps[6].contains` | "E08_PIPELINE_STOPPED" | なし | Ctrl-C 後の次のコマンドの出力を待つ同期。上の contains[1] と同じ理由で対応するテストがない。 |

### F01-approx-cooked-mode-after-crash

`t/scenarios/F01/approx-cooked-mode-after-crash.json` [削除]

シナリオの入口: 実 PTY 上の対話 REPL (キー入力 → 行エディタ → Enter で実行 → 端末への出力)

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "F01_COOKED_READY" | `t/scenarios/D11/approx-cooked-mode-after-crash.json:35` [残す] の "D11-approx-cooked-mode-after-crash" expected.stream.contains[0] | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 は同じ crash-terminal.sh と cat after-crash.txt の手順で D11_COOKED_READY を stream に求める。 |
| `expected.stream.contains[1]` | "F01_CANON_OK" | `t/scenarios/D11/approx-cooked-mode-after-crash.json:36` [残す] の "D11-approx-cooked-mode-after-crash" expected.stream.contains[1] | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 は同じ stty -a \| grep icanon の検査で D11_CANON_OK を求める。 |
| `expected.stream.contains[2]` | "F01_ISIG_OK" | `t/scenarios/D11/approx-cooked-mode-after-crash.json:37` [残す] の "D11-approx-cooked-mode-after-crash" expected.stream.contains[2] | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 は同じ isig の検査で D11_ISIG_OK を求める。 |
| `expected.stream.contains[3]` | "F01_ECHO_OK" | `t/scenarios/D11/approx-cooked-mode-after-crash.json:38` [残す] の "D11-approx-cooked-mode-after-crash" expected.stream.contains[3] | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 は同じ echo の検査で D11_ECHO_OK を求める。 |
| `expected.stream.contains[4]` | "F01_CHECK_DONE" | `t/scenarios/D11/approx-cooked-mode-after-crash.json:39` [残す] の "D11-approx-cooked-mode-after-crash" expected.stream.contains[4] | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 は同じ検査の終わりの D11_CHECK_DONE を求める。 |
| `expected.exit_code` | 0 | `t/scenarios/D11/approx-cooked-mode-after-crash.json:42` [残す] の "D11-approx-cooked-mode-after-crash" expected.exit_code | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 も終了コード 0 を求める。 |
| `steps[4].contains` | "F01_COOKED_READY" | `t/scenarios/D11/approx-cooked-mode-after-crash.json:63` [残す] の "D11-approx-cooked-mode-after-crash" steps[4].contains | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 は同じ位置で D11_COOKED_READY を待つ。 |
| `steps[7].contains` | "F01_CHECK_DONE" | `t/scenarios/D11/approx-cooked-mode-after-crash.json:81` [残す] の "D11-approx-cooked-mode-after-crash" steps[8].contains | 残すシナリオ (実 PTY 上の対話 REPL、シナリオランナー) | はい | D11 は wait_input を 1 つ挟むので steps[8] で D11_CHECK_DONE を待つ。 |

### J02-same-second-directory-cache-invalidation

`t/scenarios/J02/J02-same-second-directory-cache-invalidation.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 10,
      "lines": 1,
      "text": "fresh.txt\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "touch -t 202001010101.00 .; complete -C 'cat fresh'; touch fresh.txt; touch -t 202001010101.00 .; complete -C 'cat fresh'"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

### J02-filename-insertion-pty

`t/scenarios/J02/filename-insertion-pty.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.contains[0]` | "J02_SPACE_INSERTION_OK" | `t/unit/test-filesystem-file-completion.lisp:102` it "filesystem-candidate-insertion-preserves-spaces-and-unicode" | "cat spa" の候補を apply-completion で挿入すると "cat space\\ name.txt" になることを確かめている。cat がこのファイルを読めることに当たる |
| `expected.stream.contains[1]` | "J02_UNICODE_INSERTION_OK" | なし | ; の後の 2 つ目のコマンドで、前に空白をエスケープした語がある行に Unicode の候補を挿入するテストはない。102 は 1 つ目のコマンドの "cat 日" だけを使う |
| `expected.exit_code` | 0 | なし | 2 つ目の挿入に対応するテストがないので、追加テストが最後まで通ることで代わりに確かめる |
| `steps[5].contains` | "J02_UNICODE_INSERTION_OK" | なし | contains[1] と同じ目印を待つ手順で、対応するテストがない |

### J03-cd-and-cdpath

`t/scenarios/J03/cd-and-cdpath.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.contains[0]` | "J03_CDPATH_COMPLETION_OK" | なし | CDPATH の候補で補完した cd と cat の結果。CDPATH の候補生成 (engine.lisp:83-111) を確かめるテストは t/ にない |
| `expected.exit_code` | 0 | なし | 補完と cd・cat の後の exit が 0 になること。同じ流れを最後まで通すテストはない |
| `steps[5].contains` | "J03_CDPATH_COMPLETION_OK" | なし | expected.stream.contains[0] と同じ出力を待つ同期。対応するテストはない |

### J04-home-and-variable-path

`t/scenarios/J04/home-and-variable-path.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.contains[0]` | "J04_VARIABLE_PATH_OK" | なし | (cat $NOTE) の出力。S式の cat に相対パスの変数を渡して中身を出すテストは見つけていない |
| `expected.stream.contains[1]` | "J04_HOME_PATH_OK" | なし | cat ~/target/home- を Tab で補完して実行した出力。~ のファイル候補と実行を通すテストはない (test-completion-dynamic.lisp:51 はディレクトリ候補だけ) |
| `expected.exit_code` | 0 | なし | 流れ全体の後の exit が 0 になること。同じ流れを通すテストはない |
| `steps[3].contains` | "$TARGET/variable-note.txt" | なし | 一部だけ: `t/unit/test-completion-context.lisp:604` の it の 701-727 行が "(cat $TARGET/variable-)" の ) の前で complete-in-context が ("$TARGET/variable-note.txt") を返すことを確かめるが、TARGET は絶対パス "/home/user/target" で、ファイルシステムはモック。シナリオは相対値 "../home/target" を実ファイルシステムで引く |
| `steps[8].contains` | "J04_VARIABLE_PATH_OK" | なし | expected.stream.contains[0] と同じ出力を待つ。対応するテストはない |
| `steps[12].contains` | "J04_HOME_PATH_OK" | なし | expected.stream.contains[1] と同じ出力を待つ。対応するテストはない |

### J07-ssh-hostname

`t/scenarios/J07/ssh-hostname.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stdout.contains[0]` | "scenario-build-host" | なし | 176 は設定の行を文字列で渡し、196 は lister を差し替える。HOME の .ssh/config を読む %seed-ssh-hosts (`src/presentation/repl-completion-seed.lisp:74`) と、complete -C が HOME を渡す経路を通るテストがない |
| `expected.stdout.contains[1]` | "scenario-known-host" | なし | contains[0] と同じ。.ssh/known_hosts を読む部分を通るテストがない |
| `expected.stdout.excludes[0]` | "scenario-hashed" | `t/unit/test-completion-dynamic.lisp:176` it "parses-literal-ssh-hosts-and-skips-patterns-and-hashed-known-hosts" | ハッシュ済みの known_hosts 行 "\|1\|hashed-host" を含む入力の結果が、それを含まないリストに等しい。除外は解析の性質で、ファイルの読み込みに依らない |
| `expected.exit_code` | 0 | `t/unit/test-builtin-shell-extras.lisp:255` it "complete-C-lists-completions-for-the-given-line-one-per-line" | complete -C を呼んで code 0 を確かめている |

### J17-approx-unknown-command-learning-responsiveness

`t/scenarios/J17/approx-unknown-command-learning-responsiveness.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.contains[0]` | "J17_SHELL_RESPONDED" | `t/unit/test-input-state-completion-session.lisp:166` it "completion-pager-reducer-ctrl-c-clears-input-before-next-command" | J17 と同じ "unknown-tool " のページャー状態で Ctrl-C、次のコマンドの貼り付け、Enter を順に reduce し、buffer の消去と :execute を確かめている |
| `expected.exit_code` | 0 | `t/unit/test-input-state-completion-session.lisp:166` it "completion-pager-reducer-ctrl-c-clears-input-before-next-command" | (同期) 主動作の Ctrl-C から次のコマンドの :execute までを通している |
| `steps[3].contains` | "AI 未起動" | なし | Ctrl-C の後のプロンプトで AI の状態が "AI 未起動" のまま描画されることを確かめるテストはない。test-prompt-rendering.lisp:75 は状態を差し替えて表示文字列を確かめ、test-completion-builtins.lisp:658 は help を取りに行かないことだけを確かめる |
| `steps[4].excludes[0]` | "tool" | なし | 166 はページャーの状態が nil になることだけを確かめる。描画したページャーの行 ("tool") を Ctrl-C の後に消すことを確かめるテストがない |
| `steps[7].contains` | "J17_SHELL_RESPONDED" | `t/unit/test-input-state-completion-session.lisp:166` it "completion-pager-reducer-ctrl-c-clears-input-before-next-command" | (同期) 次のコマンドの目印を待つ手順。166 が Ctrl-C から :execute までを通している |

### J18-approx-completion-candidate-preview

`t/scenarios/J18/approx-completion-candidate-preview.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stream.contains[0]` | "preview-file.txt" | なし | test-input-state-completion-rendering.lisp:269 は :kind :file の絶対パスの候補を手で渡す。complete -a で登録した相対名 "preview-file.txt" を Tab で候補にして描画するテストはない |
| `expected.stream.contains[1]` | "J18_FILE_PREVIEW_CONTENT" | なし | contains[0] と同じ。complete -a の候補でファイルの中身 "J18_FILE_PREVIEW_CONTENT" のプレビューを描くテストがない |
| `expected.exit_code` | 0 | なし | 主動作に対応するテストがないので、追加テストが最後まで通ることで代わりに確かめる |
| `steps[4].contains` | "J18_2" | なし | 前準備の目印を待つ同期。主動作に対応するテストがないので追加テストで代える |
| `steps[8].excludes[0]` | "J18_FILE_PREVIEW_CONTENT" | なし | test-repl-rendering.lisp:83 は clear-rendered-completions を直接呼ぶだけで、Ctrl-C の処理からプレビューを消す経路を通らない |
| `steps[11].contains` | "J18_AFTER_2" | `t/unit/test-input-state-search-results.lisp:124` it "input-state-ctrl-c-clears-buffer" | (同期) 補完の候補を持つ状態で Ctrl-C を reduce し、buffer ""、候補の消去、:redraw を確かめている。次のコマンドが実行できる状態に戻ることに当たる |

### K06-sexp-and-command-island-evaluation

`t/scenarios/K06/sexp-and-command-island-evaluation.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/sexp-not-forced",
          "text": "S-expression command requires explicit force and has no redirects"
        },
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 22,
      "lines": 2,
      "text": "K06_COMMAND_ISLAND\n42\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "(progn (echo K06_COMMAND_ISLAND) (echo ,(+ 20 22)))"
}
```

この期待値は、入力が `(progn (echo K06_COMMAND_ISLAND) (+ 20 22))` だったときに、aarch64-darwin でビルドした nshell へ golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。スクリプトがトップレベルの値を表示しなくなった ([L4](../language/L4-values-and-positions.md) 4.8) ため、シナリオの入力を `(echo ,(+ 20 22))` に変え、このケースの入力も合わせました。入力を変えたあとは流していないので、`safety` を含む envelope は golden に置くときに取り直してください。Linux でも流していません。

削除の前に: `t/e2e/test-smoke-script.lisp:18` の it "e2e-main-script-executes-multiline-blocks" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-k06-script") に、シナリオの invocation.text "(progn (echo K06_COMMAND_ISLAND) (echo ,(+ 20 22)))"（末尾改行なし）をそのまま書く。`t/e2e/test-smoke-script.lisp:372` の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく `t/support/runtime.lisp:37` の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=xterm-256color" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（`t/e2e/test-smoke.lisp:60` の %run-nshell-main）の結果について、exit-code が 0、stdout に "K06_COMMAND_ISLAND" と "42" が含まれることを確かめる。シナリオは stderr を確かめないので、stderr "" を要求する %assert-nshell-main-result ではなく %run-nshell-main と expect で書く。

### K08-macro-expansion-error-location

`t/scenarios/K08/macro-expansion-error-location.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stderr.contains[0]` | "scenario.nsh:2:1" | なし | test-sexp-evaluator.lisp:857 は条件の source-span と source-path の値を見るだけで、stderr の パス:2:1 表示は確かめない |
| `expected.stderr.contains[1]` | "K08_EXPANSION_ERROR" | なし | 同テストは cause の format-control が K08_EXPANSION_ERROR であることを見るが、stderr に出ることは確かめない |
| `expected.exit_code` | 1 | なし | マクロ展開エラーで止まるスクリプトの終了コードを確かめるテストはない |

### O01-bare-line-sugar

`t/scenarios/O01/O01-bare-line-sugar.json` [削除]

シナリオの入口: スクリプトモード（scripts/run-scenarios.py が scenario.nsh を書き、`nshell scenario.nsh` で起動して stdout と終了状態を見る）

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stdout.contains[0]` | "O01_SEXP_FORM_OK" | `t/spec/probes.lisp:217` it "language-probe case-cmd v0.7.0 baseline" | `NSHELL_BIN case.nsh` でスクリプトモードの nshell を起動し、stdout・stderr・終了状態を v0.7.0 の記録と比べる（`t/spec/support.lisp:281` %run-probe） | はい | スクリプト (echo Hello WORLD) の stdout を "Hello WORLD\n" と等値で比べ、S 式の echo が記号の引数をそのまま出すことを確かめている（fixture: `docs/design/conformance/language-probes-v0.7.0.json:86`）。 |
| `expected.stdout.contains[1]` | "O01_BARE_LINE_OK" | `t/spec/probes.lisp:217` it "language-probe bare-comment v0.7.0 baseline" | `NSHELL_BIN case.nsh` でスクリプトモードの nshell を起動し、stdout・stderr・終了状態を v0.7.0 の記録と比べる（`t/spec/support.lisp:281` %run-probe） | はい | スクリプトの bare-line `echo c2` などの stdout を "c1\nc2\n" と等値で比べている（fixture :569）。 |
| `expected.exit_code` | 0 | `t/spec/probes.lisp:217` it "language-probe defun-args v0.7.0 baseline" | `NSHELL_BIN case.nsh` でスクリプトモードの nshell を起動し、stdout・stderr・終了状態を v0.7.0 の記録と比べる（`t/spec/support.lisp:281` %run-probe） | はい | S 式の行と bare-line の行を同じスクリプトに並べ、両方を実行して終了状態 0 になることを確かめている（fixture :589）。 |

### O07-conditional-and-handler-case

`t/scenarios/O07/O07-conditional-and-handler-case.json` [削除 (先にテストを足す)]

| assertion | 値 | 確かめているテスト | 対応 |
|---|---|---|---|
| `expected.stdout.contains[0]` | "O07_HANDLER_OK" | なし | test-sexp-evaluator.lisp:341 は fail をスタブの builtin (status 7) にした境界で値 18 を見る。^ で強制した外部コマンドが見つからないときに COMMAND-FAILED の節が走り、echo が出力することは確かめない |
| `expected.stdout.excludes[0]` | "O07_FALSE_BRANCH_WRONG" | なし | test-sexp-evaluator.lisp:357 は test をスタブにした真の分岐だけを見る。(when (false) ...) の本体が走らないことを出力で確かめるテストはない (probe test-pos は it-fails) |
| `expected.exit_code` | 0 | なし | この 2 行のスクリプトの終了コードを確かめるテストはない |

### O17-force-external-command

`t/scenarios/O17/O17-force-external-command.json` [削除]

シナリオの入口: スクリプトモード（scripts/run-scenarios.py が scenario.nsh を書き、`nshell scenario.nsh` で起動して stdout と終了状態を見る）

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stdout.contains[0]` | "O17_EXTERNAL_OK" | `t/spec/probes.lisp:217` it "language-probe splice v0.7.0 baseline" | `NSHELL_BIN case.nsh` でスクリプトモードの nshell を起動し、stdout・stderr・終了状態を v0.7.0 の記録と比べる（`t/spec/support.lisp:281` %run-probe） | はい | スクリプト (^printf "[%s]" ,@(list 1 2 3)) の stdout を "[1][2][3]\n" と等値で比べ、^ を付けた外部の printf を実行してその出力が stdout に出ることを確かめている（fixture :799）。 |
| `expected.exit_code` | 0 | `t/spec/probes.lisp:217` it "language-probe splice v0.7.0 baseline" | `NSHELL_BIN case.nsh` でスクリプトモードの nshell を起動し、stdout・stderr・終了状態を v0.7.0 の記録と比べる（`t/spec/support.lisp:281` %run-probe） | はい | 同じ入口で終了状態 0 を確かめている。 |

### P05-alias-expansion

`t/scenarios/P05/P05-alias-expansion.json` [削除]

シナリオの入口: スクリプトモード（scripts/run-scenarios.py が scenario.nsh を書き、`nshell scenario.nsh` で起動して stdout と終了状態を見る）

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stdout.contains[0]` | "P05_ALIAS_OK" | `t/spec/probes.lisp:217` it "language-probe alias-sexp v0.7.0 baseline" | `NSHELL_BIN case.nsh` でスクリプトモードの nshell を起動し、stdout・stderr・終了状態を v0.7.0 の記録と比べる（`t/spec/support.lisp:281` %run-probe） | はい | スクリプト alias ll 'echo LL' の後の bare-line `ll` の stdout を等値で比べ、単一引用符の本体を持つ alias を bare-line で呼ぶことを確かめている（fixture :679）。シナリオと同じ形。 |
| `expected.exit_code` | 0 | `t/spec/probes.lisp:217` it "language-probe alias-sexp v0.7.0 baseline" | `NSHELL_BIN case.nsh` でスクリプトモードの nshell を起動し、stdout・stderr・終了状態を v0.7.0 の記録と比べる（`t/spec/support.lisp:281` %run-probe） | はい | 同じ入口で終了状態 0 を確かめている。 |

### P07-theme-selection

`t/scenarios/P07/P07-theme-selection.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 1305,
      "lines": 37,
      "text": "nord\n  argument                normal\n  autosuggestion          4c566a\n  builtin                 81a1c1 --bold\n  command                 81a1c1 --bold\n  comment                 616e88 --italics\n  completion-command      81a1c1\n  completion-description  616e88\n  completion-directory    81a1c1 --bold\n  completion-file         normal\n  completion-more         616e88\n  completion-option       88c0d0\n  completion-selected     normal --reverse\n  completion-variable     a3be8c\n  error                   bf616a --bold\n  function                81a1c1 --bold\n  keyword                 b48ead --bold\n  normal                  normal\n  operator                d08770\n  option                  88c0d0\n  param                   normal\n  path                    normal --underline\n  prompt-assistant        616e88\n  prompt-continuation     616e88\n  prompt-duration         ebcb8b\n  prompt-error            bf616a --bold\n  prompt-git              b48ead\n  prompt-git-dirty        ebcb8b\n  prompt-host             a3be8c\n  prompt-ok               a3be8c --bold\n  prompt-path             81a1c1 --bold\n  prompt-time             616e88\n  quote                   ebcb8b\n  redirection             d08770\n  search-match            ebcb8b --bold\n  selection               normal --reverse\n  variable                a3be8c\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "theme use nord; theme show"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

削除の前に: `t/e2e/test-smoke-script.lisp:18` の it "e2e-main-script-executes-multiline-blocks" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-p07-script") に、シナリオの invocation.text "theme use nord\ntheme show\n" をそのまま書く。`t/e2e/test-smoke-script.lisp:372` の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく `t/support/runtime.lisp:37` の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=dumb" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（`t/e2e/test-smoke.lisp:60` の %run-nshell-main）の結果について、exit-code が 0、stdout に "nord" が含まれることを確かめる。シナリオは stderr を確かめないので %assert-nshell-main-result は使わない。文字列中の \n は改行で、Lisp では (format nil "...~%...") などで書く。

### P10-completion-definition

`t/scenarios/P10/P10-completion-definition.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "nshell_api": 1,
    "ok": true,
    "safety": {
      "level": "confirm",
      "reasons": [
        {
          "rule": "classify/unknown-command",
          "text": "unknown command"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 0,
    "stderr": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    },
    "stdout": {
      "bytes": 13,
      "lines": 1,
      "text": "--p10-option\n",
      "truncated": false
    }
  },
  "files": {},
  "input": "complete -c p10_command -f --p10-option; complete -C \"p10_command --p10\""
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

削除の前に: `t/e2e/test-smoke-script.lisp:18` の it "e2e-main-script-executes-multiline-blocks" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-p10-script") に、シナリオの invocation.text "complete -c p10_command -f --p10-option\ncomplete -C \"p10_command --p10\"\n" をそのまま書く。`t/e2e/test-smoke-script.lisp:372` の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく `t/support/runtime.lisp:37` の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=dumb" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（`t/e2e/test-smoke.lisp:60` の %run-nshell-main）の結果について、exit-code が 0、stdout に "--p10-option" が含まれることを確かめる。シナリオは stderr を確かめないので %assert-nshell-main-result は使わない。文字列中の \n は改行で、Lisp では (format nil "...~%...") などで書く。

### Q01-no-debug-dump

`t/scenarios/Q01/Q01-no-debug-dump.json` [golden へ移す]

```json
{
  "env": {},
  "expected": {
    "duration_ms": 0,
    "effects": [],
    "error": {
      "code": "E_PARSE",
      "message": "the input could not be parsed"
    },
    "nshell_api": 1,
    "ok": false,
    "safety": {
      "level": "block",
      "reasons": [
        {
          "rule": "classify/unparsable",
          "text": "the input could not be read"
        }
      ]
    },
    "state": {
      "cwd": "$WORK",
      "env_changed": [],
      "jobs": []
    },
    "status": 2,
    "stderr": {
      "bytes": 79,
      "lines": 1,
      "text": "nshell: <input>:1:1: syntax error [0,1): E_PARSE: Unsupported bare-line token.\n",
      "truncated": false
    },
    "stdout": {
      "bytes": 0,
      "lines": 0,
      "text": "",
      "truncated": false
    }
  },
  "files": {},
  "input": ")"
}
```

この期待値は、aarch64-darwin でビルドした nshell に、golden の実行器と同じ作業ディレクトリ・環境・正規化で 3 回流し、`error.message` を除いた envelope 全体が 3 回とも一致したものです。Linux では流していません。

削除の前に: `t/e2e/test-smoke-script.lisp:43` の it "e2e-main-script-stops-after-parse-error" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-q01-script") に、シナリオの invocation.text ")\n" をそのまま書く。`t/e2e/test-smoke-script.lisp:372` の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく `t/support/runtime.lisp:37` の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=dumb" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（`t/e2e/test-smoke.lisp:60` の %run-nshell-main）の結果について、exit-code が 2 であること、stdout と stderr のどちらにも "#S("、"Backtrace"、"SB-DEBUG" が含まれない（search が nil）ことを確かめる。stderr が空でないことに依存しないよう、%assert-nshell-main-result（stderr "" を要求する）は使わない。文字列中の \n は改行で、Lisp では (format nil "...~%...") などで書く。

### U02-osc-133-markers

`t/scenarios/U02/approx-U02-osc-133-markers.json` [削除]

シナリオの入口: 対話 REPL（scripts/run-scenarios.py が nshell を PTY で起動し、キー列を端末から送る → 行エディタ → Enter で提出 → 実行 → 端末への出力）。TERM=xterm-256color

| assertion | 値 | 確かめているテスト | テストの入口 | 同じ入口 | 対応 |
|---|---|---|---|---|---|
| `expected.stream.contains[0]` | "U02_COMMAND_OK" | `t/scenarios/F07/approx-osc-133-prompt.json:2` scenario "F07-approx-osc-133-prompt" expected.stream.contains[0] | 残す PTY シナリオ（同じ `scripts/run-scenarios.py` が nshell を PTY で起動しキーを送る） | はい | F07 が同じ PTY・同じ TERM で echo "$VAR" を入力し、その出力が端末に届くことを確かめている。 |
| `expected.stream.ordered_contains[0]` | "\u001b]133;A" | `t/scenarios/F07/approx-osc-133-prompt.json:2` scenario "F07-approx-osc-133-prompt" expected.stream.ordered_contains[0] | 残す PTY シナリオ（同じ `scripts/run-scenarios.py` が nshell を PTY で起動しキーを送る） | はい | F07 がプロンプトの前の ESC ]133;A を同じ順序の先頭で確かめている。 |
| `expected.stream.ordered_contains[1]` | "\u001b]133;B" | `t/scenarios/F07/approx-osc-133-prompt.json:2` scenario "F07-approx-osc-133-prompt" expected.stream.ordered_contains[1] | 残す PTY シナリオ（同じ `scripts/run-scenarios.py` が nshell を PTY で起動しキーを送る） | はい | F07 が A の後の ESC ]133;B を確かめている。 |
| `expected.stream.ordered_contains[2]` | "\u001b]133;C" | `t/scenarios/F07/approx-osc-133-prompt.json:2` scenario "F07-approx-osc-133-prompt" expected.stream.ordered_contains[2] | 残す PTY シナリオ（同じ `scripts/run-scenarios.py` が nshell を PTY で起動しキーを送る） | はい | F07 が B の後、出力の前の ESC ]133;C を確かめている。 |
| `expected.stream.ordered_contains[3]` | "\u001b]133;D;0" | `t/scenarios/F07/approx-osc-133-prompt.json:2` scenario "F07-approx-osc-133-prompt" expected.stream.ordered_contains[5] | 残す PTY シナリオ（同じ `scripts/run-scenarios.py` が nshell を PTY で起動しキーを送る） | はい | F07 が出力の後の ESC ]133;D;0 を確かめている。 |
| `expected.exit_code` | 0 | `t/scenarios/F07/approx-osc-133-prompt.json:2` scenario "F07-approx-osc-133-prompt" expected.exit_code | 残す PTY シナリオ（同じ `scripts/run-scenarios.py` が nshell を PTY で起動しキーを送る） | はい | F07 が exit と Enter で終了コード 0 を確かめている。 |
| `steps[2].contains` | "U02_COMMAND_OK" | `t/scenarios/F07/approx-osc-133-prompt.json:2` scenario "F07-approx-osc-133-prompt" steps[4].contains | 残す PTY シナリオ（同じ `scripts/run-scenarios.py` が nshell を PTY で起動しキーを送る） | はい | F07 が同じ形で出力を待つ同期を行っている。 |
