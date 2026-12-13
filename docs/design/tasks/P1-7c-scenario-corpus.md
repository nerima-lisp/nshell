# P1-7c シナリオコーパスの選別

この文書は、残ったシナリオについての P1-7c の判定を残すものです。P2-6b とそれ以前に削除したシナリオの行は取り除きました。現在の一覧は `t/scenarios/expected-scenarios.json` にあり、削除したシナリオと置き換え先のテストの対応は `t/scenarios/coverage.md` にあります。シナリオごとの判定の理由は、このファイルの git 履歴に残っています。P1-7c の判定と P2-6b の結果は一致しない箇所があり、残した行にも [削除] の判定が残っています。

P1-7c 時点で、`t/scenarios/` のシナリオ 260 本を 1 本ずつ判定した一覧です。v0.8 では、[I9](../inventory/I9-dev-quality-release.md) の「シナリオコーパス」の行のとおり、PTY 中心の 30〜40 本を目安に残し、batch のものは `--json` の golden test へ移し、それ以外は 1 本ずつ削除の理由を記録しました。この文書は [P1-machine-interface.md](P1-machine-interface.md) の P1-7 の最後の項目にあたる選別の結果です。

シナリオを実際に消したり golden へ移したりするのは、[P2-language-and-cuts.md](P2-language-and-cuts.md) の P2-6 です。P2-6 はこの一覧を判定として使い、P2-6 の「batch のものは golden へ移す」より、この一覧の判定を優先しました。

シナリオの assertion ごとの対応は、付録の [P1-7c-scenario-assertions.md](P1-7c-scenario-assertions.md) にあります。

## P1-7c 時点の判定の基準

シナリオの assertion とは、`expected` の下の値の 1 つずつ (`contains` や `excludes` の要素も 1 つずつ数える) と、手順のうち `wait` の `contains`・`excludes`・`files` です。

- [残す]: PTY でしか確かめられない対話の挙動を含むもの。理由の欄に、PTY なしでは確かめられない点を書いています。
- [残す・CI 指定]: CI が ID を指定しているもの。`.github/workflows/scenarios.yml` が `--scenario-id`・`--scenario-binary`・`--scenario-temp-dir` で指定している 7 本 (P12・L02・T06・J05・Q03・Q07・Q08) です。`flake.nix` は ID を指定していません。
- [golden へ移す]: `nshell --json --command` の応答として固定できるもの。golden の実行器は、`error.message` を除いた応答の全体を完全一致で比べます。部分一致は書けないので、応答の全体を決まった値で書けるものだけを golden にしました。付録に、そのまま `t/golden/<id>.json` に置ける `{input, env, files, expected}` を書いています。
- [削除]: 下の「[削除] にしてよい条件」に当たるもの。P1-7c 時点では、付録に assertion ごとにテストのファイル・行・名前、シナリオの入口とテストの入口、テストの本文のどこが対応するかを書きました。残すシナリオが同じ入口で同じことを確かめている場合は、そのシナリオと assertion を書きました。
- [削除 (F4)]: P2-6 で完了した削除 (F4) で外した機能 (slurp / barf、マウス、Ctrl-X の再実行、Alt-C / Alt-L / Alt-U / Alt-T の既定の割り当て) のシナリオ。
- [削除 (先にテストを足す)]: [削除] にしてよい条件に当たらず、PTY でしか確かめられない assertion もないもの。理由の欄の「削除の前に」に、シナリオと同じ入口を通るテストの置き場所・入口・入力・確かめる値を書いています。P2-6 では、このテストを同じコミットに入れてからシナリオを消します。

[削除] にしてよい条件は次のとおりです。

- [削除] にしてよいのは、引用したテストが、シナリオと同じ入口から入り、そのシナリオのすべての assertion を確かめる場合だけです。入口とは、スクリプト、REPL の実行、記録する直前のテキストなど、シナリオの入力が nshell に入る経路です。
- 部品のテストしかない場合は、[削除 (先にテストを足す)] にします。入口を通るテストを「削除の前に」に書きます。
- 迷う行は、[削除 (先にテストを足す)] にします。

テストの対応は、シナリオの JSON とテストの本文を読み比べ、シナリオの入口とテストの入口を並べて決めました。名前や文字列の検索だけでは決めていません。入力の種類が違うもの、シナリオが実際に動かす層をテストが差し替えているもの、別のキーや別の出力先で確かめているものは、対応ありにしていません。

## 集計

P1-7c 時点で、ファイルの数と表の行の数は、どちらも 260 でした。ファイルの数は、`t/scenarios/*/*.json` のうち `mode` のキーを持つものを数えました。`t/scenarios/expected-scenarios.json`・`t/scenarios/README.md`・`t/scenarios/coverage.md`・`t/scenarios/c4-conflicting-tests.md`、47 のディレクトリにある `manual.md`、`t/scenarios/P12/public-api-consumer.lisp`、`t/scenarios/Q08/prepare-fault-source.py` はシナリオではないので、表に入れていません。

| 判定 | pty | batch | source | benchmark | api | 計 |
|---|---|---|---|---|---|---|
| [残す] | 34 | 0 | 0 | 0 | 0 | 34 |
| [残す・CI 指定] | 5 | 0 | 0 | 1 | 1 | 7 |
| [golden へ移す] | 0 | 14 | 0 | 0 | 0 | 14 |
| [削除] | 12 | 7 | 0 | 0 | 0 | 19 |
| [削除 (F4)] | 1 | 0 | 0 | 0 | 0 | 1 |
| [削除 (先にテストを足す)] | 116 | 67 | 2 | 0 | 0 | 185 |
| 計 | 168 | 88 | 2 | 1 | 1 | 260 |

P1-7c 時点で、260 本のシナリオの assertion は、合わせて 1371 個でした。このうち、[削除] の 19 本、[削除 (先にテストを足す)] の 185 本、[残す] の 4 本 (D06・E08・B09・B10) の計 208 本について、assertion 1019 個の対応を確かめました。[削除] の 19 本は、すべての assertion を、シナリオと同じ入口から入るテストか残すシナリオが確かめています。

現在のシナリオの一覧と本数は `t/scenarios/expected-scenarios.json` にあります。

## 残す本数

30〜40 本を目安とし、P1-7c 時点では基準に当たる 41 本を残すと判定しました。CI が指定している 7 本は、すべて含みます。

目安の 40 本を 1 本超えたのは、assertion ごとに見直して [削除] から [残す] に変えた次の 4 本 (D06・E08・B09・B10) により、残す本数が 37 本から 41 本になったためです。

- D06-approx-editor-child-tty: 子の子プロセスが端末から読めること。
- E08-ctrl-c-interrupts-whole-pipeline: 前景で起動したパイプラインに、端末から Ctrl-C を送ること。
- B09-pty-command-uses-nshell-builtins: stdout が端末のときの `--command` の出力のバイト列 (`\r\n` を含む) の完全一致。
- B10-login-command-environment: stdout が端末のときの `-ilc` の出力のバイト列の完全一致。

B09-pty と B10 の確認を `t/e2e` の PTY のテストに移せば 39 本になりますが、そのテストは Nix のサンドボックスでは skip され、確かめる経路が減ります。そのため、この 2 本もシナリオとして残します。

## 残す 41 本の内訳

- CI 指定: P12-public-api-stability、L02-git-prompt-responsiveness、T06-copied-release-bundle-pty-smoke、J05-option-name-and-description、Q03-real-heap-exhaustion、Q07-history-write-failure-on-bounded-filesystem、Q08-fault-injected-key-handler-preserves-input
- 端末につないだ起動: A04-A05-login-path-handoff、B09-pty-command-uses-nshell-builtins、B10-login-command-environment
- シグナル: A09-wp-r01-hup-forwards-to-job、F03-wp-r01-sigterm-exit-status、F04-ctrl-quit-stops-cat-and-shell-recovers
- 端末の受け渡し: A11-nested-nshell-session、D06-approx-editor-child-tty、D09-tmux-attach-session、D11-approx-cooked-mode-after-crash、F01-foreground-child-restores-terminal-output、G10-external-editor、M06-shell-continues-after-current-directory-is-removed
- ジョブ制御: E01-ctrl-z-stops-redirected-foreground-job、E08-ctrl-c-interrupts-whole-pipeline、T3-R03-fg-resumes-stopped-descendant
- 端末への出力 (OSC・SGR・カーソル形状・描画): F02-wp-r08-resize-redraw、F05-approx-terminal-title-cwd、F06-approx-osc-7-cwd、F07-approx-osc-133-prompt、F07-approx-osc-133-ctrl-c-recovery、F11-truecolor-sgr、F12-approx-term-dumb-command-line、F13-startup-cursor-report-is-consumed、G02-insert-command-cursor-shape、G02-runtime-vi-toggle、G07-nested-continuation-indentation-and-single-execution、I04-multiline-history-suggestion、J13-completion-pager
- 入力: F08-large-bracketed-paste、G02-vi-insert-escape-e-same-write
- REPL の配線: P09-hooks-order-arguments-and-error-recovery、Q06-read-only-home-session、S02-enter-approves-proposal

## 補足

- K06・P07・P10・Q01 はスクリプトとして起動するシナリオで、golden は `--json --command` から入ります。この 4 本は、スクリプトの入口を確かめるテストを「削除の前に」に書き、そのテストを足してからシナリオを消します。
- 端末の画面を組み立てないと確かめられない `expected.screen.contains` の assertion は、同じ入口を通る F08-large-bracketed-paste のシナリオに足し、元のシナリオを消しました。
- [golden へ移す] の 13 本については、付録のケースを aarch64-darwin でビルドした nshell で、golden の実行器と同じ作業ディレクトリ・環境・正規化を使って 3 回流し、3 回とも応答の全体が付録の期待値と一致しました。Linux では流していません。13 本は P2-6 で `t/golden/` に置き、Linux の CI で一致を確かめてから元のシナリオを消します。
- 前の版で [golden へ移す] にしていた 7 本は、[削除 (先にテストを足す)] に変えました。J03・J04・J15 は `complete -C` が行エディタの補完の文脈 (CDPATH、変数の展開、S式の文脈) を使わないので、golden では書けません。J06・J11 は golden の作業ディレクトリの `state/`・`bin/` が候補に混ざります。N05 は応答の全体を決まった値にできるかを確かめていません。O15 は ASDF の出力が実行ごとに変わります。
- K08 は E_LISP_ERROR・終了コード 1 と決め、[L6](../language/L6-execution-and-errors.md) 6.3 に書きました。マクロ展開は実行中に起きるので、手前の式は実行済みで、構文エラーの「何も実行しない」は成り立ちません。K08 のテストはこれを通常の `it` で確かめます。O07-conditional のシナリオは、トップレベルの失敗で COMMAND-FAILED の節が走ることを期待していますが、L6 6.3 ではトップレベルの失敗は command-failed を通知しません。O07 のトップレベルの部分は、S3 の probe errexit-like・handler-upper が実装するまで `it-fails` にします。関数の本体の handler-case と `(when (false) …)` は設計と現状が一致するので、通常の `it` です。
- 「対応するテストがない」という判定は、テストの本文を読んだうえで、ほかに同じことを確かめるテストがないことを検索で確かめたものです。名前の違うテストを見落としている可能性があります。テストは実行していません。
- 「削除の前に」に書いたテストの期待値は、コードを読んで導いたものです。テストを書いたら、最初に実行して値を確かめてください。

## 一覧

シナリオを置いたディレクトリ (UC、ユースケースの ID) の頭文字ごとに分けています。種類はシナリオの `mode` の値です。現在のシナリオの一覧と本数は `t/scenarios/expected-scenarios.json` にあります。

### A

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| A04-A05-login-path-handoff | `t/scenarios/A04/login-path-handoff.json` | pty | ビルド済みバイナリの -l -c で ~/.profile を読み、PATH にログイン用のディレクトリが入った状態で /bin/sh に渡す | [残す] | ログイン環境の読み込みは Nix ラッパーのシェル関数 nshell_login_environment (`flake.nix:214-268`、-l -c 分岐は `flake.nix:288-294`) にあり、Lisp のテストはラッパーを通らない (e2e は SBCL でソースから main を呼ぶ: `t/e2e/test-smoke.lisp:60-74`)。このラッパーを動かすテストはこのシナリオしかない。 |
| A06-login-environment | `t/scenarios/A06/login-environment.json` | batch | -l -c の子で USER・SHELL がそのまま渡り、SHLVL が 1 増える | [削除 (先にテストを足す)] | -c 委譲の形は e2e が確かめているが、呼び出し元の USER・SHELL・SHLVL が /bin/sh に届くことを確かめるテストがない。 削除の前に: `t/e2e/test-smoke-script.lisp` の e2e-main-shell-command-delegates-with-argv-and-login-config (:55) の隣に it を足す。:372 のテストと同じく (%e2e-child-environment) を使い、USER・SHELL・SHLVL を除いてから "USER=r04-user" "SHELL=/r04-login-shell" "SHLVL=40" を加えた環境を :environment に渡し、(%run-nshell-main (list "--no-config" "-l" "-c" <シナリオの -c 文字列そのまま>)) を呼ぶ。stdout が "A06_OK\|r04-user\|/r04-login-shell\|" で始まること、stderr が ""、終了コード 0 を確かめる。SHLVL の +1 は /bin/sh の挙動 (推定) なので、CI の /bin/sh で 41 になることを先に確かめる。 (assertion 3 個の対応は付録) |
| A09-wp-r01-hup-forwards-to-job | `t/scenarios/A09/WP-R01-hup-forwards-to-job.json` | pty | 入力待ちの対話 nshell が外から SIGHUP を受けたとき、バックグラウンドジョブに HUP を転送し 129 で終了する | [残す] | SIGHUP の処理と実ジョブの終了は integration が確かめている。ただし、どれもハンドラ関数を直接呼んでいて、入力待ちの REPL へ OS がシグナルを届け、ジョブの trap が動き、プロセスが 129 で終わるところまで通すテストはない。 確かめているテスト: `t/integration/test-signal-handling.lisp`: it "BUG-3 SIGHUP reaches live jobs when a pipeline stage failed to start"、`t/integration/test-signal-handling.lisp`: it "sighup-main-loop-signals-live-background-groups-before-exit"。 |
| A11-nested-nshell-session | `t/scenarios/A11/nested-nshell-session.json` | pty | 対話 nshell の中で子の nshell を起動して使い、子を exit すると親に戻り、PROMPT フックと入力が元どおり動く | [残す] | 前景の外部コマンドが tty を使えることと、前景のパイプラインの後で端末と編集が戻ることは e2e が確かめている。ただし、子が自分で raw モードと前景グループを取る場合 (入れ子の nshell) に、親が termios を戻し、PROMPT フックを再び動かすことを確かめるテストはない。 確かめているテスト: `t/e2e/test-job-control.lisp`: it "e2e-external-command-tty-input-and-live-output"、`t/e2e/test-job-control.lisp`: it "e2e-external-pipeline-short-first-stage-restores-terminal"、`t/integration/test-signal-handling.lisp`: it "sigcont-handler-reenables-raw-mode-and-reclaims-terminal"。 |
| A12-no-config-skips-startup | `t/scenarios/A12/no-config-skips-startup.json` | batch | init.lisp があってもバッチの --command は設定を読まず、指定した出力だけを出す | [golden へ移す] | --json --command は %initialize-batch-state だけを通り設定を読まないので、golden runner の XDG_CONFIG_HOME ($WORK/config) に init.lisp を置いても stdout は printf の 1 行だけになる。envelope 全体が決まるので golden にする。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |

### B

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| B01-B06-shell-caller-handoff | `t/scenarios/B01/shell-caller-handoff.json` | batch | -c のループスクリプトが /bin/sh で動き、6 行を出して 0 終了する | [削除] | シナリオもテストも argv の -c TEXT で main を起動し、文字列を /bin/sh にそのまま渡す同じ入口を通る。stdout の完全一致、stderr ""、終了コード 0 を同じテストが確かめている。 確かめているテスト: `t/e2e/test-smoke-script.lisp:55` it "e2e-main-shell-command-delegates-with-argv-and-login-config"。 (シナリオの入口: argv `-c TEXT` で nshell main を起動 (-c は /bin/sh に委譲)。assertion 3 個の対応は付録) |
| B02-approx-remote-shell-command-contract | `t/scenarios/B02/approx-remote-shell-command-contract.json` | batch | --command で出力したあと exit 23 すると、その出力と終了コード 23 が呼び出し元に返る | [golden へ移す] | exit 23 の終了状態を envelope の status 23 と error.code E_COMMAND_FAILED で固定できる。外部コマンドを使わず、出力も決まる。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| B03-approx-remote-copy-output-is-clean | `t/scenarios/B03/approx-remote-copy-output-is-clean.json` | batch | --command の出力にバナーなどが混ざらず、指定した 1 行だけが出る | [削除] | シナリオもテストも nshell --command で printf を実行する。stdout の完全一致、stderr ""、終了コード 0 を同じ入口で確かめている。 確かめているテスト: `t/e2e/test-smoke.lisp:427` it "e2e-main-adjacent-quoted-fragments-concatenate"。 (シナリオの入口: nshell --command TEXT (バッチ、command 種)。assertion 3 個の対応は付録) |
| B09-pty-command-uses-nshell-builtins | `t/scenarios/B09/pty-command-uses-nshell-builtins.json` | pty | PTY 上の --command も nshell のビルトインで実行され、出力だけを出して終了する | [残す] | stdout が端末のときにバッチの --command が出力以外を端末に書かないことは、どのテストも確かめていない。 残す理由: expected.stream.equals は stdout が tty のときに端末へ届くバイト列 (ONLCR の \r\n を含む) の完全一致で、isatty が真の状態は PTY なしでは作れない。 (assertion 2 個の対応は付録) |
| B10-login-command-environment | `t/scenarios/B10/login-command-environment.json` | pty | -ilc env で init.lisp の export した PATH が子の env に渡り、設定の出力は漏れない | [残す] | -ilc で設定の export が届き設定の出力が漏れないことは e2e が確かめているが、tty 上で端末に出るものが子の出力だけであることを確かめるテストがない。 残す理由: expected.stream.equals は stdout が tty のときに端末に届くバイト列の完全一致で、PTY なしでは確かめられない。既定の設定パスと PATH の export は PTY なしの e2e で足せるが、それだけではこの完全一致に代わらない。 (assertion 2 個の対応は付録) |

### C

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| C01-batch-script | `t/scenarios/C01/batch-script.json` | batch | スクリプトファイル (.ns) を引数にして実行すると、中のコマンドが動く | [削除] | シナリオもテストもスクリプトファイルを argv に渡して main のスクリプトモードで bare の echo を実行する。stdout の部分一致、stderr ""、終了コード 0 を同じ入口で確かめている。 確かめているテスト: `t/e2e/test-smoke-script.lisp:30` it "e2e-main-script-preserves-flag-like-argv"。 (シナリオの入口: nshell FILE.nsh のスクリプトモード (バッチ、script 種)。assertion 3 個の対応は付録) |
| C02-quoted-unicode-arguments | `t/scenarios/C02/quoted-unicode-arguments.json` | batch | bare-line の printf に、空白・日本語・エスケープした二重引用符を含む引数がそのまま渡る | [golden へ移す] | bare-line の二重引用符の中の空白・日本語・\" を stdout.text で固定でき、L1/L5 の変更を差分で見られる。外部コマンドを使わない。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| C06-pipeline-streams-mixed-stages | `t/scenarios/C06/pipeline-streams-mixed-stages.json` | batch | スクリプトの S式パイプラインで、ビルトイン echo の出力が外部 cat に届く | [削除] | シナリオも probe もスクリプトファイルを nshell に渡すスクリプトモードで、ビルトイン echo から外部コマンドへの S 式パイプラインを実行する。stdout の完全一致、stderr ""、終了コード 0 を同じ入口で確かめている。 確かめているテスト: `t/spec/probes.lisp:217` it "language-probe pipe-sexp v0.7.0 baseline"。 (シナリオの入口: nshell FILE.nsh のスクリプトモード (バッチ、script 種)。assertion 3 個の対応は付録) |
| C13-glob-patterns-and-unmatched-path | `t/scenarios/C13/glob-patterns-and-unmatched-path.json` | batch | bare-line の *、?、** と、一致しないパターンをそのまま残すこと、隠しファイルを含めないこと | [golden へ移す] | bare-line の *・?・**、隠しファイルの除外、一致しないパターンをひとつの stdout.text で固定する。作業ルートに runner が作るディレクトリには .golden-placeholder しかなく、隠しファイルなので ** の結果は変わらない。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| C15-approx-captured-command-value | `t/scenarios/C15/approx-captured-command-value.json` | batch | 代入だけの行 value=$(...) で変数に入れた値を、次のコマンドで使える | [golden へ移す] | 代入だけの文で $(...) の値を変数に入れ、後の printf で使う流れを stdout.text で固定する。--json の state.env_changed は常に空なので、値は stdout で確かめる。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| C17-approx-large-binary-and-invalid-utf8-output | `t/scenarios/C17/approx-large-binary-and-invalid-utf8-output.json` | batch | --command で 1 万行の大きな出力と、NUL と不正な UTF-8 を含む printf の出力が stdout に出る | [削除 (先にテストを足す)] | printf はビルトイン (`data/application/builtin-spec-data.lisp:41`) で、\377 を stdout にどのバイトで書くかはバイト列で比べないと分からない。バイト列では、`t/e2e/test-smoke-script.lisp` の describe「e2e-printf-octal-escapes-real-run」が、起動した nshell の stdout を受けて \000・\101・\200・\377 を比べている。1 万行の大きな出力と組み合わせた比較は残っているので、これを足せば削除できる。 削除の前に: `t/e2e/test-smoke-script.lisp` の --command 系 (例: 141 行 it "e2e-main-command-expands-command-substitutions") の隣に置く。%run-nshell-main (`t/e2e/test-smoke.lisp:60`) は stdout を文字列で返すので 0xFF を確かめられない。60-65 行と同じ program 列 (current-sbcl-executable、"--noinform"、(%asdf-bootstrap-forms root)、"--eval" (%nshell-main-form args)) を sb-ext:run-program に渡し、:output を一時ファイル (:if-output-exists :supersede)、:error を別の一時ファイルにし、:directory root、環境に PATH=/usr/bin:/bin と TERM=dumb を入れる。args は (list "--command" "yes C17_LARGE \| head -n 10000; printf '\\000C17_BINARY\\377'") (シェルに渡る文字列はシナリオの invocation.text と同じ yes C17_LARGE \| head -n 10000; printf '\000C17_BINARY\377')。stdout ファイルを :element-type '(unsigned-byte 8) で読み、次を確かめる: 終了コード 0、stderr ファイルが空、全長が 100012 バイト (= 10 バイト × 10000 行 + 12 バイト)。大きな出力の部分: 先頭 100000 バイトが "C17_LARGE" と改行の 10 バイト #(67 49 55 95 76 65 82 71 69 10) の 10000 回の繰り返しと等しい (行数 10000 は head -n 10000 による)。バイナリの部分: 末尾 12 バイトが #(0 67 49 55 95 66 73 78 65 82 89 255)、つまり NUL・"C17_BINARY"・0xFF と等しい。等値なので、0xFF が UTF-8 の C3 BF に化けた場合も NUL が落ちた場合も失敗する。失敗したら printf の出力経路の不具合として報告し、期待値は変えない。 (assertion 3 個の対応は付録) |

### D

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| D06-approx-editor-child-tty | `t/scenarios/D06/approx-editor-child-tty.json` | pty | git のエディタ起動の近似として、子 sh の中の孫 sh が端末から 1 行読み、両方が終わってプロンプトへ戻ることを確かめる | [残す] | 直接の子が tty を読む流れは e2e テストにあるが、前景ジョブの孫プロセスが制御端末から読むことを確かめるテストはない。 残す理由: expected.stream.contains[1] と [2]、steps[5] は、前景ジョブの子 sh が起動した孫 sh も前景プロセスグループに入り、SIGTTIN で止まらずに制御端末から read できることに依存する。制御端末と前景プロセスグループは実 PTY がないと成立しないので、PTY なしのテストでは確かめられない。`t/e2e/test-job-control.lisp:149` の e2e に、孫が read する sh -c 'sh -c "IFS= read -r v; printf ..."' 版を足せば削除できる。 (assertion 6 個の対応は付録) |
| D09-tmux-attach-session | `t/scenarios/D09/tmux-attach-session.json` | pty | nshell から tmux に attach し、中の入れ子 nshell で入力、detach で親へ戻り、再 attach と子の終了後も親が使えることを確かめる | [残す] | 全画面の子 (tmux) の attach/detach をまたいだ端末の受け渡しと、tmux 内の入れ子 nshell の対話を確かめるテストは他にない。tmux を PATH に要する (append_extra_path)。 |
| D11-approx-cooked-mode-after-crash | `t/scenarios/D11/approx-cooked-mode-after-crash.json` | pty | 子が stty raw -echo の状態で SIGKILL で死んだ後、次の前景コマンドが icanon・isig・echo の有効な端末で動くことを確かめる | [残す] | 端末設定の退避と復元は統合テストが模擬の子で、ビルトインのクラッシュ後の cooked 復帰は e2e が確かめるが、実際の子が raw のまま異常終了した後に REPL が次の子へ cooked 設定を渡す経路はどのテストも通らない。F01-approx-cooked-mode-after-crash と同じ手順なので、こちらを残す (wait_input があり入力の取りこぼしに強い)。 確かめているテスト: `t/integration/test-terminal.lisp`: it "raw-mode-retains-snapshot-across-simulated-child-changes"、`t/e2e/test-crash-recovery.lisp`: it "a-failing-builtin-leaves-the-terminal-cooked-for-commands-and-keeps-history"。 |

### E

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| E01-ctrl-z-stops-redirected-foreground-job | `t/scenarios/E01/ctrl-z-stops-redirected-foreground-job.json` | pty | 標準出力をファイルへリダイレクトした前景ジョブを Ctrl-Z で止め、jobs が Stopped と元のコマンド文字列を出し、kill/wait 後にシェルが使えることを確かめる | [残す] | Ctrl-Z による停止と jobs の Stopped 表示は e2e テストが確かめるが、そこで使うジョブはリダイレクトを持たない。リダイレクト付きの前景ジョブを止めたときの扱いと、一覧に出るコマンド文字列はどのテストも確かめていない。 確かめているテスト: `t/e2e/test-job-control.lisp`: it "e2e-external-job-stop-bg-fg-interrupt"。 |
| T3-R03-fg-resumes-stopped-descendant | `t/scenarios/E02/T3-fg-resumes-stopped-descendant.json` | pty | 子 sh がバックグラウンドの孫 (sleep 3) を待つ状態で Ctrl-Z し、fg で孫を含むグループが再開され、wait が終わってプロンプトへ戻ることを確かめる | [残す] | グループ全体への SIGCONT は unit テストがモックで、パイプラインの全段の再開は e2e テストが実プロセスで確かめるが、nshell が登録していない孫プロセスを含むグループを fg で再開して終了まで待つ経路は確かめていない。同じ内容を bg で確かめるシナリオとは fg と bg の違いだけで、残すならどちらか 1 本でよい。 確かめているテスト: `t/unit/test-manage-job.lisp`: it "wait-for-job-resumes-the-whole-stopped-process-group"、`t/e2e/test-job-control.lisp`: it "e2e-external-pipeline-stop-bg-fg-interrupt"。 |
| E03-kill-percent-one | `t/scenarios/E03/kill-percent-one.json` | batch | バックグラウンドの sleep を kill %1 で止め、wait %1 が非 0 を返し、その後 jobs が空になることを確かめる | [golden へ移す] | 前回の形は state.jobs [] を根拠にしていたが、--json の state は cwd しか入れず jobs は常に空 (json-command.lisp:267-269)。jobs を stdout に出し、stdout.text が "E03_KILLED\n" だけであることで、kill と wait の後にジョブが残らないことを確かめる。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| E04-disown-removes-job | `t/scenarios/E04/disown-removes-job.json` | batch | バックグラウンドの sleep が jobs に Running で出て、disown %1 の後は jobs が空になることを確かめる | [golden へ移す] | 前回の案 (sleep 1 >/dev/null &) をやめ、sleep 30 を disown した後に kill $! で止める。sleep 30 は 1 回目の jobs で必ず Running で、最後に止めるので出力パイプが残らない。2 回の jobs の出力を stdout.text で比べて disown の効果を確かめる。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| E05-wait-collects-background-status | `t/scenarios/E05/wait-collects-background-status.json` | batch | バックグラウンドの sh が exit 7 で終わると wait %1 が 7 を返し、子の書いたファイルが残り、jobs が空になることを確かめる | [golden へ移す] | sleep をやめ、wait %1 で背景の sh の終了状態 7 を受け、ファイルの中身を cat で stdout に出して確かめる。最後の jobs が何も出さないことも stdout.text の一致で確かめる。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| E08-ctrl-c-interrupts-whole-pipeline | `t/scenarios/E08/ctrl-c-interrupts-whole-pipeline.json` | pty | 前景のパイプラインに Ctrl-C を送ると全段が止まり、次のコマンドが実行できることを確かめる | [残す] | パイプラインへの Ctrl-C は fg で戻した場合だけ、初回起動の Ctrl-C は単一コマンドの場合だけが e2e にあり、初回起動の前景パイプラインへの Ctrl-C を確かめるテストはない。 残す理由: expected.stream.contains[1] と steps[6] は、tty ドライバが Ctrl-C を SIGINT として前景プロセスグループへ送り、初回起動のパイプラインを待つ %run-terminal-pipeline (`src/application/manage-job.lisp:82`) がそれを受けてプロンプトへ戻ることに依存する。tty ドライバからのシグナルと前景プロセスグループは実 PTY でしか起こせない。`t/e2e/test-smoke.lisp:532` の手順をパイプライン (sh -c '...; exec sleep 10' \| cat) で行う e2e を足せば削除できる。 (assertion 5 個の対応は付録) |

### F

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| F01-foreground-child-restores-terminal-output | `t/scenarios/F01/foreground-child-restores-terminal-output.json` | pty | 前景の子が stty -opost で出力の後処理を切っても、同じ行の次のコマンドの出力が改行ごとに行頭から表示されることを確かめる | [残す] | 子が変えた端末フラグ (opost を含む) を起動時の設定から戻すことは統合テストが模擬の子で確かめるが、実際の REPL がコマンドの合間に設定を戻し、画面上の行がずれないことを確かめるテストはない。 確かめているテスト: `t/integration/test-terminal.lisp`: it "raw-mode-retains-snapshot-across-simulated-child-changes"、`t/integration/test-terminal.lisp`: it "raw-mode-clears-only-the-line-editor-flags"。 |
| F02-wp-r08-resize-redraw | `t/scenarios/F02/WP-R08-resize-redraw.json` | pty | 入力中に端末幅を 3 回変えた後も、Ctrl-W と Enter で正しい行が 1 回だけ実行され、画面に古い文字が残らないことを確かめる | [残す] | リサイズを検知したら再描画することは unit テストが resize 判定と描画関数を差し替えて、Ctrl-W の編集は reducer テストが確かめる。実際の SIGWINCH を受けて描画し直した結果、画面に古い文字が残らないことはどのテストも確かめていない。 確かめているテスト: `t/unit/test-repl.lisp`: it "read-key-cont-redraws-on-a-resize-polled-during-input"、`t/unit/test-repl.lisp`: it "read-key-cont-renders-after-pending-terminal-resize"、`t/integration/test-signal-handling.lisp`: it "sigwinch-notification-is-consumed-once"、`t/unit/test-input-state-kill-yank.lisp`: it "input-state-ctrl-w-kills-previous-word-into-kill-ring"。 |
| F03-wp-r01-sigterm-exit-status | `t/scenarios/F03/WP-R01-sigterm-exit-status.json` | pty | 対話中の nshell が子から SIGTERM を受けると、終了状態 143 で終わることを確かめる | [残す] | SIGTERM ハンドラが 143 を記録することは統合テストがハンドラを直接呼んで確かめるが、対話中の nshell に実際の SIGTERM が届き、REPL が 143 で終わるまでの経路はどのテストも通らない。 確かめているテスト: `t/integration/test-signal-handling.lisp`: it "sigterm-handler-returns-status-143"。 |
| F04-ctrl-quit-stops-cat-and-shell-recovers | `t/scenarios/F04/ctrl-quit-stops-cat-and-shell-recovers.json` | pty | 前景の cat に Ctrl-\ (SIGQUIT) を送ると cat だけが終わり、シェルが生き残って次のコマンドを実行できることを確かめる | [残す] | t/ 以下に SIGQUIT や Ctrl-\ を扱うテストはない (grep で SIGQUIT・sigquit・code-char 28 を調べて 0 件)。シェル自身が SIGQUIT で死なないことを確かめるのは PTY でしかできない。 |
| F05-approx-terminal-title-cwd | `t/scenarios/F05/approx-terminal-title-cwd.json` | pty | コマンド実行時に OSC 0 のウィンドウタイトル "nshell: <cwd> \| <コマンド>" が ST 終端で出ることを確かめる | [残す] | プロンプト表示時の OSC 0 タイトルは unit テストが確かめるが、実行開始時に出す "nshell: <cwd> \| <コマンド>" のタイトル (`src/presentation/repl-output-handlers.lisp:741-743`) はどのテストも確かめていない。 確かめているテスト: `t/unit/test-prompt-rendering.lisp`: it "render-prompt-emits-the-window-title-only-when-terminal-controls-are-supported"。 |
| F06-approx-osc-7-cwd | `t/scenarios/F06/approx-osc-7-cwd.json` | pty | プロンプトごとに OSC 7 で作業ディレクトリを UTF-8 のパーセントエンコードつき file URI で出し、cd の後は新しいディレクトリを出すことを確かめる | [残す] | OSC 7 の URI のパーセントエンコードは unit テストが確かめるが、REPL がプロンプトのたびにこれを出し、cd の後で値を更新することはどのテストも確かめていない。 確かめているテスト: `t/unit/test-prompt-rendering.lisp`: it "terminal-integration-osc7-percent-encodes-utf8-file-uri-paths"。 |
| F07-approx-osc-133-ctrl-c-recovery | `t/scenarios/F07/approx-osc-133-ctrl-c-recovery.json` | pty | 継続行の入力中に Ctrl-C で取り消すと、OSC 133 の A/B が出直し、取り消した行は実行されず、次のコマンドが C から D;0 まで正しく囲まれることを確かめる | [残す] | Ctrl-C で未完成の入力を捨ててプロンプトへ戻ることは e2e テストが確かめるが、OSC 133 の出力を確かめるテストは t/ 以下にない (grep で 133 と osc133 を調べて 0 件)。取り消しの後に OSC 133 の状態を戻すのは `src/presentation/repl-output-handlers.lisp` の別の箇所の処理である。 確かめているテスト: `t/e2e/test-signals.lisp`: it "e2e-main-interactive-pty-ctrl-c-discards-pending-input"。 |
| F07-approx-osc-133-prompt | `t/scenarios/F07/approx-osc-133-prompt.json` | pty | 継続行のあるコマンドで OSC 133 の A (プロンプト開始)・B (入力開始)・C (実行開始)・D;0 (終了状態) がこの順に出ることを確かめる | [残す] | OSC 133 のシェル統合シーケンス (`src/presentation/repl-rendering.lisp:277,307`、repl-output-handlers.lisp:740,859) を確かめるテストは t/ 以下に 1 つもない。 |
| F08-large-bracketed-paste | `t/scenarios/F08/approx-large-bracketed-paste.json` | pty | 8192 バイトのブラケットペーストが欠けずに入力行へ入って実行され、その後の Ctrl-C からも回復することを確かめる | [残す] | ペーストの解読と上限での切り詰めは統合テストが文字列ストリームで、改行の正規化は reducer テストが確かめるが、実 PTY で 8 KiB のペーストが分割されて届いても欠けずに入ることはどのテストも確かめていない。 確かめているテスト: `t/integration/test-terminal-stream.lisp`: it "terminal-stream-caps-bracketed-paste-retention"、`t/integration/test-terminal-stream.lisp`: it "terminal-stream-decodes-bracketed-paste-as-single-event"、`t/e2e/test-smoke-input.lisp`: it "e2e-bracketed-paste-normalizes-newlines-and-undos-once"。 |
| F11-truecolor-sgr | `t/scenarios/F11/truecolor-sgr.json` | pty | COLORTERM=truecolorのとき、対話中の構文ハイライトがtruecolor の ESC[1;38;2;95;175;255mで色を付けることを確かめる | [残す] | 色深度ごとの SGR 列の生成は unit テストが確かめるが、TERM と COLORTERM から色深度を決める %detect-terminal-color-depth (`src/infrastructure/terminal/ansi.lisp:145`) を確かめるテストはない。PTY でしか確かめられない動作ではないので、この関数の unit テストを足せば F11 の 4 本はまとめて削除できる。 確かめているテスト: `t/unit/test-theme-style.lisp`: it "style-sequence-emits-truecolor-256-and-16-color-forms"、`t/unit/test-theme-style.lisp`: it "style-sequence-keeps-the-hue-of-pastel-colors-on-16-color-terminals"。 |
| F12-approx-term-dumb-command-line | `t/scenarios/F12/approx-term-dumb-command-line.json` | pty | TERM=dumb のとき、OSC 0/7/133、マウス報告、ブラケットペーストの有効化を一切出さずにコマンドが動くことを確かめる | [残す] | 制御シーケンスが使えないときにタイトルを出さないことは unit テストが判定関数を差し替えて確かめるが、TERM=dumb からその判定 (`src/infrastructure/terminal/detection.lisp:19`) を導くことと、OSC 7/133 や ESC[?2004h を抑えることはどのテストも確かめていない。除外リストのマウスの項目は F4 で意味を失ったが、シナリオの主旨は残る。 確かめているテスト: `t/unit/test-prompt-rendering.lisp`: it "render-prompt-emits-the-window-title-only-when-terminal-controls-are-supported"。 |
| F13-startup-cursor-report-is-consumed | `t/scenarios/F13/startup-cursor-report-is-consumed.json` | pty | 起動時にカーソル位置を問い合わせ (ESC[6n)、端末の応答 (ESC[..R) を入力や画面に漏らさずに消費することを確かめる | [残す] | 問い合わせの送信と応答の解読、応答を無視して後続の入力を残すことは統合テストが文字列ストリームで確かめるが、起動の流れの中で実際の端末 (tmux) の応答を消費し、画面に R が漏れないことは確かめていない。 確かめているテスト: `t/integration/test-terminal-stream.lisp`: it "terminal-stream-queries-cursor-position"、`t/integration/test-terminal-stream.lisp`: it "terminal-stream-ignores-cursor-report-without-consuming-following-input"、`t/integration/test-terminal-stream.lisp`: it "terminal-stream-cursor-query-preserves-ordinary-input"。 |

### G

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| G02-insert-command-cursor-shape | `t/scenarios/G02/insert-command-cursor-shape.json` | pty | vi の insert / command 切替のたびに、カーソル形状シーケンス（ESC[6 q / ESC[2 q）が実端末へ出力される | [残す] | unit はシーケンス生成関数の出力バイトだけを確かめている。モード遷移のたびに REPL がそれを端末へ書き出すこと（`src/presentation/repl-rendering.lisp:336`）はこのシナリオでしか確かめていない。 確かめているテスト: `t/unit/test-input-state-vi.lisp`: it "emits mode cursor shapes and a terminal default reset"。 |
| G02-runtime-vi-toggle | `t/scenarios/G02/runtime-vi-toggle.json` | pty | set -o vi / set +o vi で実行中に vi モードを切り替え、カーソル形状の設定（ESC[6 q）と既定への復帰（ESC[0 q）、emacs キー（M-d）への戻りを確認する | [残す] | unit は set builtin がコールバックを呼ぶことと、シーケンスのバイトだけを確かめている。REPL に登録されたハンドラが入力モードを切り替えて ESC[0 q を出し、emacs バインドへ戻るまでの経路はこのシナリオだけが通している。 確かめているテスト: `t/unit/test-input-state-vi.lisp`: it "routes runtime vi mode toggles through the registered application callback"、`t/unit/test-input-state-vi.lisp`: it "emits mode cursor shapes and a terminal default reset"。 |
| G02-vi-insert-escape-e-same-write | `t/scenarios/G02/vi-insert-escape-e-same-write.json` | pty | vi の insert モードで ESC と e を 1 回の write で送ると、Alt-E（外部エディタ）ではなく Escape → e として処理される | [残す] | デコーダが vi フラグ付きなら ESC e を分割することは統合テストが確かめている。REPL が vi モード中にそのフラグを渡すこと（`src/presentation/repl.lisp:7`）、および外部エディタが起動しないことは、どのテストも確かめていない。 確かめているテスト: `t/integration/test-terminal-stream.lisp`: it "terminal-stream-splits-vi-escape-from-buffered-keys"。 |
| G07-nested-continuation-indentation-and-single-execution | `t/scenarios/G07/nested-continuation-indentation-and-single-execution.json` | pty | 入れ子の継続行で閉じ括弧が段ごとの字下げで画面に描画され、完成した式が 1 回だけ実行される | [残す] | Enter 時の字下げ幅は unit が確かめている。複数段の継続行の画面描画と、送信後に副作用（G07_COUNT への書き込み）がちょうど 1 回起きることは、このシナリオだけが確かめている。 確かめているテスト: `t/unit/test-input-state-continuation.lisp`: it "e03-enter-inserts-scanner-indentation-at-the-current-cursor"、`t/unit/test-input-state-continuation.lisp`: it "K04-incomplete-parenthesis-enters-continuation-before-cancel"。 |
| G10-external-editor | `t/scenarios/G10/external-editor.json` | pty | M-e で NSHELL_EDITOR の外部エディタを実プロセスとして起動し、保存した内容で入力行を置き換えて実行する | [残す] | unit は exec をモックして、バッファが置き換わることと argv の組み立てだけを確かめている。実エディタのプロセスへ端末を渡し、raw モードとブラケットペースト（ESC[?2004h）を元に戻す処理は PTY でしか確かめられない。 確かめているテスト: `t/unit/test-repl-execution.lisp`: it "repl-edit-command-replaces-input-from-external-editor"、`t/unit/test-repl-execution.lisp`: it "repl-editor-command-argv-observes-editor-precedence-and-fallback"、`t/unit/test-input-state-commands.lisp`: it "input-state-alt-e-requests-external-command-edit"。 |

### I

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| I04-multiline-history-suggestion | `t/scenarios/I04/multiline-history-suggestion.json` | pty | 複数行の履歴エントリが複数行の提案として画面に出て、Ctrl-C で全行が消え、カーソル形状がリセットされること | [残す] | 提案の計算 (継続行の履歴) と折り返した提案の行数計算は単体テストにあるが、改行を含む提案を実端末に描画し、Ctrl-C で全行を消す動作と \e[0 q の出力はどのテストも確かめていない。 確かめているテスト: `t/unit/test-autosuggest.lisp`: it "autosuggest-completes-continuation-line-from-history"、`t/unit/test-repl-rendering-layout.lisp`: it "repl-rendered-line-count-includes-wrapped-suggestion"。 |

### J

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| J02-same-second-directory-cache-invalidation | `t/scenarios/J02/J02-same-second-directory-cache-invalidation.json` | batch | ディレクトリの mtime を同じ秒に戻しても、新しいファイルがファイル補完のキャッシュに反映されること | [golden へ移す] | 作業ルートに fresh で始まる名前はなく、1 回目の complete -C は何も出さないので、stdout.text "fresh.txt\n" で 2 回目にキャッシュが無効になったことを確かめられる。touch は固定 bin の coreutils を使う。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 |
| J03-cd-and-cdpath | `t/scenarios/J03/cd-and-cdpath.json` | pty | CDPATH の下のディレクトリが cd の補完候補になり、Tab で挿入して cd できること | [削除 (先にテストを足す)] | complete -C は complete (engine.lisp:18-26) を通り、CDPATH の候補は行エディタが使う complete-in-context (engine.lisp:83-111) にしかないので golden にできない。候補生成は単体テスト、補完後の cd と cat は golden で確かめられ、PTY は要らない。 削除の前に: (1) `t/unit/test-completion-context.lisp:604` の it "completion-context-for-scan-projects-each-cursor-role" のうち 701-727 行 (with-test-file-filesystem と complete-in-context) にならい、新しい it を足す。subdirectories 関数は namestring が "parent/" で終わるディレクトリにだけ (list #p"nested/") を返し、directory-files は (constantly nil) にする。source "cd ne"、cursor 5 で scan-context し、(nshell.domain.completion:complete-in-context (nshell.domain.completion:make-empty-knowledge-base) source context :filesystem *completion-test-filesystem* :variable-names (list (cons "CDPATH" "parent"))) の候補文字列が ("parent/nested/") に等しいことを確かめる (cdpath-candidates は "parent/ne" を :directories で引き、候補文字列はディレクトリ接頭辞 + 名前になる: filesystem-file-completion.lisp:55-62)。同じ呼び出しで :variable-names を NIL にすると候補が空になることも確かめる。(2) 補完後の実行は golden `t/golden/J03-cd-and-cdpath.json` で足す: input "cd parent/nested/; cat entry.txt"、env {}、files {"parent/nested/entry.txt": "J03_CDPATH_COMPLETION_OK\n"}、expected.stdout.text "J03_CDPATH_COMPLETION_OK\n"、status 0、ok true、state.cwd "$WORK/parent/nested"。safety と effects は NSHELL_GOLDEN_UPDATE=1 で記録し、cd が unknown-command (confirm)、cat entry.txt が reads entry.txt になることを確かめる。 (assertion 3 個の対応は付録) |
| J04-home-and-variable-path | `t/scenarios/J04/home-and-variable-path.json` | pty | $TARGET/ と ~/ で始まるパスのファイル補完と、S 式の中でカーソルが ')' の前にあるときの補完 | [削除 (先にテストを足す)] | complete -C は変数の展開も ) の前のカーソルも扱わないので golden にできない (確認済み)。変数パスとチルダの候補生成は単体テスト、実行は golden で確かめられ、PTY は要らない。 削除の前に: (1) `t/unit/test-completion-context.lisp:604` の it の 701-727 行と同じ形で、TARGET を相対値 "../home/target" にした it を足す。directory-files は namestring に "home/target" を含むディレクトリにだけ (list #p"variable-note.txt") を返す。source "(cat $TARGET/variable-)"、cursor (1- (length source)) で complete-in-context を :variable-names (list (cons "TARGET" "../home/target")) で呼び、候補文字列が ("$TARGET/variable-note.txt") に等しいことを確かめる。(2) `t/unit/test-completion-dynamic.lisp:51` の it "tilde-prefix-completion-expands-against-the-injected-home-directory" にならい、directory-files が "/home/user/target" を含むディレクトリにだけ (list #p"home-note.txt") を返すとき、(nshell.domain.completion:complete (make-empty-knowledge-base) "cat ~/target/home-" :filesystem *completion-test-filesystem* :home-directory "/home/user") の候補文字列が ("~/target/home-note.txt") に等しいことを確かめる。(3) 実行は golden `t/golden/J04-home-and-variable-path.json` で足す: input "(cat $NOTE) (cat ~/target/home-note.txt)" (S 式のあとの `;` はコメントになり、後ろの `cat` が実行されないので、S 式を並べる)、env {"NOTE": "home/target/variable-note.txt"}、files {"home/target/variable-note.txt": "J04_VARIABLE_PATH_OK\n", "home/target/home-note.txt": "J04_HOME_PATH_OK\n"}、expected.stdout.text "J04_VARIABLE_PATH_OK\nJ04_HOME_PATH_OK\n"、status 0 (golden runner の HOME は $WORK/home)。safety と effects は NSHELL_GOLDEN_UPDATE=1 で記録して確かめる。 (assertion 6 個の対応は付録) |
| J05-option-name-and-description | `t/scenarios/J05/option-name-and-description.json` | pty | complete -c で登録したオプションと説明が Tab の候補メニューに表示されること | [残す・CI 指定] | CI (.github/workflows/scenarios.yml:169) が ID を指定しているので必ず残す。説明付き候補の描画とオプションの登録は単体テストにあるが、実 PTY のメニューに説明が出ることは確かめていない。 確かめているテスト: `t/unit/test-input-state-completion-rendering.lisp`: it "completion-rendering-highlights-selected-candidate"、`t/unit/test-builtins-core-complete.lisp`: it "complete-builtin-adds-command-and-argument-completions"。 |
| J07-ssh-hostname | `t/scenarios/J07/ssh-hostname.json` | batch | SSH の config と known_hosts からホスト名の候補を作り、パターン・否定・ハッシュ済みのホストを除くこと | [削除 (先にテストを足す)] | Host 行と known_hosts の解析は単体テストが確かめているが、HOME のファイルを読む部分と complete -C が HOME を渡す部分は通っていない。 削除の前に: `t/unit/test-builtin-shell-extras.lisp:255` の隣に追加する。host-kit:with-temporary-directory (home) に .ssh/config ("Host scenario-build-host *.example !private\n  HostName build.invalid\n") と .ssh/known_hosts ("scenario-known-host ssh-ed25519 placeholder-key\n\|1\|scenario-hashed\|checksum ssh-ed25519 placeholder-key\n") を書く。with-builtins-context-environment (context (make-test-builtins-context) ("HOME" (namestring home))) で (call-builtin context "complete" '("-C" "ssh ")) を呼ぶ。code 0、出力が "scenario-build-host" と "scenario-known-host" を含み、"scenario-hashed" を含まないことを確かめる。 (assertion 4 個の対応は付録) |
| J13-completion-pager | `t/scenarios/J13/completion-pager.json` | pty | 候補ページャー: 10 行の端末での表示範囲、絞り込み入力、Down、端末サイズ変更後の再描画、Escape での入力の復元、Ctrl-C での入力の消去 | [残す] | reducer テストはページャーの Escape・Ctrl-C・Down・絞り込みを、描画テストは行数の上限を確かめている。実端末で 10 行に収まる表示、SIGWINCH の後の再描画、Tab の直後に遅延 0 で Ctrl-C を送る競合は確かめていない。 確かめているテスト: `t/unit/test-input-state-completion-session.lisp`: it "completion-pager-reducer-escape-restores-original-input"、`t/unit/test-input-state-completion-session.lisp`: it "completion-pager-reducer-ctrl-c-clears-input-before-next-command"、`t/unit/test-input-state-completion-session.lisp`: it "completion-pager-reducer-character-filters-without-editing-input"、`t/unit/test-input-state-completion-rendering.lisp`: it "completion-rendering-includes-preview-lines-in-pager-budget"。 |

### K

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| K06-sexp-and-command-island-evaluation | `t/scenarios/K06/sexp-and-command-island-evaluation.json` | batch | スクリプトの S 式 progn の中でコマンド島 (echo) を実行し、`(echo ,(+ 20 22))` の 42 が出力されること | [golden へ移す] | 入口がスクリプトファイルから --command に変わるが、どちらも source-lines-to-stream を通る (repl-batch.lisp:84 と 193)。L2 の頭の解決を変えたときの差分を stdout.text と safety で見られる。 golden のケースは付録に書いた。付録の入力は、スクリプトがトップレベルの値を表示しなくなった (L4.8) ことに合わせて、シナリオと同じ `(echo ,(+ 20 22))` に直した。入力を変える前の envelope を aarch64-darwin で 3 回流して一致を確かめたが、直したあとの入力では流していない (Linux でも未確認)。 削除の前に: t/e2e/test-smoke-script.lisp:18 の it "e2e-main-script-executes-multiline-blocks" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-k06-script") に、シナリオの invocation.text "(progn (echo K06_COMMAND_ISLAND) (echo ,(+ 20 22)))"（末尾改行なし）をそのまま書く。t/e2e/test-smoke-script.lisp:372 の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく t/support/runtime.lisp:37 の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=xterm-256color" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（t/e2e/test-smoke.lisp:60 の %run-nshell-main）の結果について、exit-code が 0、stdout に "K06_COMMAND_ISLAND" と "42" が含まれることを確かめる。シナリオは stderr を確かめないので、stderr "" を要求する %assert-nshell-main-result ではなく %run-nshell-main と expect で書く。 |
| K08-macro-expansion-error-location | `t/scenarios/K08/macro-expansion-error-location.json` | batch | マクロ展開エラーが呼び出し位置 scenario.nsh:2:1 で報告されること | [削除 (先にテストを足す)] | マクロ展開エラーの条件が呼び出し位置とパスを持つことは単体テストが確かめるが、それが stderr に scenario.nsh:2:1 として出ることと終了コードはどのテストも確かめない。 削除の前に: `t/e2e/test-smoke-script.lisp:43` と同じく with-temporary-output-file でスクリプトを書き、%run-nshell-main (list path) で実行する。スクリプトの内容は "(defmacro bad-form () (error \"K08_EXPANSION_ERROR\"))\n(bad-form)"。stderr が (format nil "~a:2:1" (file-namestring path)) と "K08_EXPANSION_ERROR" を含み、終了コードが 1 で、E_LISP_ERROR を含み "syntax error" を含まないことを確かめる (test-smoke-script.lisp:43 の隣)。L6 6.3 が E_LISP_ERROR・終了コード 1 と定めている。 (assertion 3 個の対応は付録) |

### L

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| L02-git-prompt-responsiveness | `t/scenarios/L02/git-prompt-responsiveness.json` | benchmark | 20,000 ファイルの Git リポジトリでプロンプトの応答時間を測り、遅い git status がプロンプトを止めないこと | [残す・CI 指定] | CI (.github/workflows/scenarios.yml:97) が ID を指定しているので必ず残す。benchmark モードなので PTY の優先度は付けない。 |

### M

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| M06-shell-continues-after-current-directory-is-removed | `t/scenarios/M06/shell-continues-after-current-directory-is-removed.json` | pty | 対話セッションの途中でカレントディレクトリを削除しても、プロンプトの再描画と次のコマンドが動くこと | [残す] | getcwd が失敗したときに PWD に戻って警告することは、単体テストが getcwd を差し替えて確かめている。実際に削除されたディレクトリでのプロンプト描画・提案ワーカー・Git プローブの結合は、どのテストも確かめていない。 確かめているテスト: `t/unit/test-repl-boundaries.lisp`: it "cwd-lookup-failure-falls-back-to-PWD-and-warns"。 |

### O

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| O01-bare-line-sugar | `t/scenarios/O01/O01-bare-line-sugar.json` | batch | 1 本のスクリプトで S 式行と bare-line 行を混ぜて両方実行されること | [削除] | シナリオと同じスクリプトモードで実バイナリを起動する language probe が、S 式の echo、bare-line の echo、両者を混ぜたスクリプトの終了状態 0 を stdout の等値で確かめている。 確かめているテスト: `t/spec/probes.lisp:217` it "language-probe case-cmd v0.7.0 baseline"、`t/spec/probes.lisp:217` it "language-probe bare-comment v0.7.0 baseline"、`t/spec/probes.lisp:217` it "language-probe defun-args v0.7.0 baseline"。 (シナリオの入口: スクリプトモード（`scripts/run-scenarios.py` が scenario.nsh を書き、`nshell scenario.nsh` で起動して stdout と終了状態を見る）。assertion 3 個の対応は付録) |
| O07-conditional-and-handler-case | `t/scenarios/O07/O07-conditional-and-handler-case.json` | batch | (false) が when の偽になり、存在しない外部コマンドの失敗を handler-case が COMMAND-FAILED で捕まえること | [削除 (先にテストを足す)] | handler-case と test 位置の評価はスタブの builtin を使う単体テストでしか確かめられておらず、実際のコマンドの失敗と (false) で本体が走らないことは確かめられていない。 削除の前に: `t/e2e/test-smoke-script.lisp:43` と同じく with-temporary-output-file でスクリプトを書き、%run-nshell-main (list path) で実行する。内容はシナリオと同じ "(when (false) (echo O07_FALSE_BRANCH_WRONG))\n(handler-case (^o07-command-that-does-not-exist) (COMMAND-FAILED () (echo O07_HANDLER_OK)))\n"。stdout が "O07_HANDLER_OK" を含み "O07_FALSE_BRANCH_WRONG" を含まず、終了コード 0 であることを確かめる。ただし L6 6.3 (`docs/design/language/L6-execution-and-errors.md:37-38`) と probe handler-upper の v0.8 行 (`t/spec/l7-rows.lisp:1145`) はトップレベルの失敗で command-failed を信号しないとしている。そのため 3 本に分ける。`(when (false) …)` は通常の `it`、defun の本体の handler-case が O07_FN_HANDLER_OK を出すことも通常の `it`、トップレベルの handler-case は O07_HANDLER_OK を出さず終了コード 127 になることを `it-fails` で書く (S3 が実装するまで)。 (assertion 3 個の対応は付録) |
| O17-force-external-command | `t/scenarios/O17/O17-force-external-command.json` | batch | (^printf ...) が外部コマンドを強制起動すること | [削除] | シナリオと同じスクリプトモードで実バイナリを起動する probe が、(^printf ...) で外部の printf を実行した stdout と終了状態 0 を等値で確かめている。 確かめているテスト: `t/spec/probes.lisp:217` it "language-probe splice v0.7.0 baseline"。 (シナリオの入口: スクリプトモード（`scripts/run-scenarios.py` が scenario.nsh を書き、`nshell scenario.nsh` で起動して stdout と終了状態を見る）。assertion 2 個の対応は付録) |

### P

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| P05-alias-expansion | `t/scenarios/P05/P05-alias-expansion.json` | batch | スクリプトで定義した alias が呼び出しで展開されること | [削除] | シナリオと同じスクリプトモードで実バイナリを起動する probe が、alias の定義と bare-line の呼び出しの stdout と終了状態 0 を等値で確かめている。 確かめているテスト: `t/spec/probes.lisp:217` it "language-probe alias-sexp v0.7.0 baseline"。 (シナリオの入口: スクリプトモード（`scripts/run-scenarios.py` が scenario.nsh を書き、`nshell scenario.nsh` で起動して stdout と終了状態を見る）。assertion 2 個の対応は付録) |
| P07-theme-selection | `t/scenarios/P07/P07-theme-selection.json` | batch | theme use nord の後の theme show が nord を示すこと | [golden へ移す] | theme use の結果が theme show に出ることを、nord の全ロールの一覧として stdout.text で固定する。値はすべてデータ表から決まる。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 削除の前に: t/e2e/test-smoke-script.lisp:18 の it "e2e-main-script-executes-multiline-blocks" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-p07-script") に、シナリオの invocation.text "theme use nord\ntheme show\n" をそのまま書く。t/e2e/test-smoke-script.lisp:372 の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく t/support/runtime.lisp:37 の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=dumb" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（t/e2e/test-smoke.lisp:60 の %run-nshell-main）の結果について、exit-code が 0、stdout に "nord" が含まれることを確かめる。シナリオは stderr を確かめないので %assert-nshell-main-result は使わない。文字列中の \n は改行で、Lisp では (format nil "...~%...") などで書く。 |
| P09-hooks-order-arguments-and-error-recovery | `t/scenarios/P09/hooks-order-arguments-and-error-recovery.json` | pty | PROMPT/PREEXEC/CD/COMMAND-NOT-FOUND/POSTEXEC フックの呼び出し順と引数、POSTEXEC の 1 つが失敗しても後続フックとセッションが続くこと | [残す] | フックの登録順実行とエラー後の継続、command-not-found フックは unit にあるが、REPL が 1 回の入力で prompt→preexec→cd→postexec を正しい引数で呼ぶ順序はどこも確かめていない。 確かめているテスト: `t/unit/test-shell-hooks.lisp`: it "runs callbacks in registration order and removes them by identity"、`t/unit/test-shell-hooks.lisp`: it "reports a callback error and continues with later callbacks"。 |
| P10-completion-definition | `t/scenarios/P10/P10-completion-definition.json` | batch | complete -c で登録したオプションが complete -C の候補に出ること | [golden へ移す] | complete -c で登録したフラグが complete -C に出ることを stdout.text で固定する。接頭辞 --p10 に一致するファイルは作業ルートにない。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 削除の前に: t/e2e/test-smoke-script.lisp:18 の it "e2e-main-script-executes-multiline-blocks" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-p10-script") に、シナリオの invocation.text "complete -c p10_command -f --p10-option\ncomplete -C \"p10_command --p10\"\n" をそのまま書く。t/e2e/test-smoke-script.lisp:372 の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく t/support/runtime.lisp:37 の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=dumb" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（t/e2e/test-smoke.lisp:60 の %run-nshell-main）の結果について、exit-code が 0、stdout に "--p10-option" が含まれることを確かめる。シナリオは stderr を確かめないので %assert-nshell-main-result は使わない。文字列中の \n は改行で、Lisp では (format nil "...~%...") などで書く。 |
| P12-public-api-stability | `t/scenarios/P12/public-api-stability.json` | api | 現在と直前のソースで公開 API を使う consumer fixture が読み込めること | [残す・CI 指定] | CI (.github/workflows/scenarios.yml) が ID を指定しており、必ず残す。 |

### Q

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| Q01-no-debug-dump | `t/scenarios/Q01/Q01-no-debug-dump.json` | batch | 不正な入力 ')' で終了状態 2 になり、#S( や Backtrace を出さないこと | [golden へ移す] | ) だけの入力が E_PARSE (status 2) になり、stdout・stderr が決まった文だけであることを envelope の一致で確かめる。stderr.text の一致が #S(・Backtrace・SB-DEBUG を含まないことを含意する。 golden のケースは付録に書いた。aarch64-darwin で 3 回流し、envelope 全体が一致した (Linux では未確認)。 削除の前に: t/e2e/test-smoke-script.lisp:43 の it "e2e-main-script-stops-after-parse-error" の隣に it を足す。with-temporary-output-file (path :prefix "nshell-q01-script") に、シナリオの invocation.text ")\n" をそのまま書く。t/e2e/test-smoke-script.lisp:372 の it "e2e-main-script-errexit-option-and-shell-command-delegation" と同じく t/support/runtime.lisp:37 の %e2e-child-environment を使い、HOME を新しい空の一時ディレクトリに、PATH を "PATH=/usr/bin:/bin" に、TERM を "TERM=dumb" に置き換えた環境を :environment に渡す（シナリオの environment.variables）。(%run-nshell-main (list path) :environment environment)（t/e2e/test-smoke.lisp:60 の %run-nshell-main）の結果について、exit-code が 2 であること、stdout と stderr のどちらにも "#S("、"Backtrace"、"SB-DEBUG" が含まれない（search が nil）ことを確かめる。stderr が空でないことに依存しないよう、%assert-nshell-main-result（stderr "" を要求する）は使わない。文字列中の \n は改行で、Lisp では (format nil "...~%...") などで書く。 |
| Q03-real-heap-exhaustion | `t/scenarios/Q03/Q03-real-heap-exhaustion.json` | pty | 実ヒープ枯渇の後に 'storage exhausted' を出して REPL が回復すること | [残す・CI 指定] | CI が ID を指定しており必ず残す。storage 条件の報告と回復は unit にあるが、実際の 256 MiB ヒープ枯渇と SBCL の出力は PTY でしか確かめられない。 確かめているテスト: `t/unit/test-repl-execution.lisp`: it "storage-conditions-are-reported-and-the-repl-recovers"。 |
| Q06-read-only-home-session | `t/scenarios/Q06/approx-Q06-read-only-home-session.json` | pty | HOME と XDG ディレクトリが読み取り専用でも対話セッションが起動・実行・終了できること | [残す] | 履歴の追記失敗の報告と回復は integration にあるが、書けない HOME で履歴・状態・キャッシュの初期化を含む対話起動から終了までを通すテストはない。 確かめているテスト: `t/integration/test-file-history.lisp`: it "file-history-append-failure-is-reported-and-recoverable"、`t/integration/test-file-history.lisp`: it "file-history-lock-failure-keeps-existing-file-unchanged"。 |
| Q07-history-write-failure-on-bounded-filesystem | `t/scenarios/Q07/history-write-failure-on-bounded-filesystem.json` | pty | ファイルシステムが満杯で履歴を書けなくてもセッションが続くこと | [残す・CI 指定] | CI が ID を指定しており必ず残す。追記失敗の報告と回復は integration にあるが、実際の満杯ファイルシステムでの挙動は PTY シナリオだけが確かめる。 確かめているテスト: `t/integration/test-file-history.lisp`: it "file-history-append-failure-is-reported-and-recoverable"。 |
| Q08-fault-injected-key-handler-preserves-input | `t/scenarios/Q08/fault-injected-key-handler-preserves-input.json` | pty | 故障を注入したキー処理 (Ctrl-F) が失敗しても入力が保たれ、続きを入力して実行できること | [残す・CI 指定] | CI が ID を指定しており必ず残す。同じ入力 (echo Q08_ と Ctrl-F) を unit が REPL のキー処理経路で確かめているが、故障注入ビルドの実バイナリと端末出力は PTY シナリオだけが確かめる。 確かめているテスト: `t/unit/test-repl-execution.lisp`: it "key-processing-errors-preserve-input-and-allow-execution"。 |

### S

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| S02-enter-approves-proposal | `t/scenarios/S02/S02-enter-approves-proposal.json` | pty | fixture のサイドカーが返した提案を表示し、1 回目の Enter で確認を求め、2 回目で実行すること | [残す] | サイドカーとの stream-json のやり取り、提案の取り込み、2 回の Enter による承認はそれぞれ unit にあるが、実サイドカーから提案を描画して承認・実行するまでを端末で通すのはこのシナリオだけで、AI 系を 1 本残すならこれを選ぶ。 確かめているテスト: `t/unit/test-assistant-model-boundary.lisp`: it "replays-a-sanitized-stream-json-fixture-through-the-injected-boundary"、`t/unit/test-repl-ask.lisp`: it "installs-a-confirm-result-without-marking-it-confirmed"、`t/unit/test-assistant-approval.lisp`: it "asks-for-a-second-enter-and-approves-at-the-confirm-level"、`t/unit/test-repl-ask.lisp`: it "does-not-execute-a-confirm-proposal-before-the-second-enter"。 |

### T

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
| T06-copied-release-bundle-pty-smoke | `t/scenarios/T06/copied-release-bundle-pty-smoke.json` | pty | コピーしたリリースバンドルのバイナリが PTY で起動して終了すること | [残す・CI 指定] | CI が ID を指定しており必ず残す。コピーしたバンドルを実行するテストは他にない。 |

### U

| ID | ファイル | 種類 | 確かめていること | 判定 | 理由 |
|---|---|---|---|---|---|
