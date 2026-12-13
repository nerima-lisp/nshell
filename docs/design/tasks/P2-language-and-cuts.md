# P2 言語の整理と削減

規模: 大。目的: 言語仕様 v0.8 (language/L0〜L7) を実装し、二重実装と計測の層を外す。P1 の golden / spec テストが安全網。P2 の完了で v0.8.0 を出す。

language/L7.1 の各行は、v0.8 で新しい挙動に切り替えるものと、v0.8 では旧挙動のまま書き換え案つきの警告を出して次のバージョン (v0.9.0) で切り替えるものに分かれる。どちらに入るかは language/L7 の表に従う。

## P2-1 読み取り (L1)

- [x] Lisp の部分の記号を大文字に揃える。コマンドの語は書いたまま。REPL の値の表示は `*print-case* :downcase`
- [x] 字句の読み方は名前の分類に依存させない。`|…|`・`#`・`,` は Lisp の部分でも語頭でだけ特別な意味を持つ
- [x] 語の途中の `#` は文字。`,` は v0.8 では旧挙動のまま警告し、`(echo a|b)` は E_PARSE と書き換え案を出す (L7.1)。`$` は英字・_・{ が続くときだけ変数
- [x] 文字列のエスケープ \n \t \r \e \0 \\ \" \u{…}
- [x] Lisp の部分の `<` `>` を比較関数として読む (`(function <)`・`#'<`)
- [x] 完結した S式は 1 行に複数並べてよい。E_PARSE にするのは、S式の後ろに bare-line が続く場合 (`(echo hi) | tr a-z A-Z` など) と、bare-line のコマンド名の位置の ( (次の行) だけ
- [x] bare-line のコマンド名の位置 (行頭、`;` `&` `&&` `||` `|` `|&` の後ろ、先頭の `NAME=値` の後ろ) の `(` は実行前に E_PARSE とし、S式で書いた形を提示する (`echo a; (echo b)` → `(echo a) (echo b)`)。引数の位置の置換 (`echo (date)`) は変えない。L7.1
- [x] スクリプトは全体を読んでから実行 (L6.1)
- [x] エラーは 1 回だけ、原因の開始位置つきで出す (L6.2)。新しい見た目の表示は P3-3

## P2-2 名前解決 (L2)

- [x] v0.8 は分類器 `+use-v08-resolution+` で旧順序を選ぶ。2.1 の 9 段の順序と PATH を最後に見る切り替えは v0.9.0 の節で行う
- [x] 衝突表をデータとして持つ。コマンド側は `sort find sleep time open`。`join` と `split` は CL にないので表に入れない
- [x] explain に規則番号を出す
- [x] 意味が変わる入力には v0.8 の間だけ警告。`,(find …)` が E_VALUE_POSITION に変わる件は v0.8 では警告にとどめる

## P2-3 コマンド形式と値 (L3・L4)

- [ ] 引数の書き方の表 (L3.1) と値の変換表 (L3.2)。`(FORM)` 置換と `$(…)`。defun の既知の不具合 2 つ (どちらも v0.7.0 からある) もここで直す。BUG-6: defun をパイプラインの段にすると、本体で動かした外部コマンドの出力が消える (`eval '(defun f () (sh -c "echo x"))'; f | cat` が何も出力しない)。このため F3 は、`t/e2e/test-machine-json-golden.lisp` の it "keeps a function stage's output from before its exec in order" の本体から exec の前の `sh -c 'echo x'` を外し、期待する出力から `X` の行を外した。BUG-6 を直したら、defun の本体の exec の前に `(sh -c "echo x")` を戻し、期待する出力を `A`・`X`・`B`・`after` の 4 行に戻す。BUG-7: `$(…)` の中のパイプラインでは defun が見つからず、`$(f | cat)` が `f: command not found` になる (`$(f)` は動く)。このため F3 は、同じファイルの it "keeps a function stage's output from before its exec in a command substitution" (`echo $(f | cat); echo after` が `a b` と `after` を出す) を削除した。BUG-7 を直したら、f を defun で定義してこの it を戻す
- [x] `:kw` をコマンドの引数にしたときは、v0.8 から `":kw"` として渡し、警告を出す
- [x] リダイレクトの対象に `,EXPR`、`2>&1` などの複製。L3.4 の表にない `>|`・`<&`・`0<`・`1>` も残す
- [x] `(& FORM)`・`with-env`
- [ ] 位置の規則 (L4.1): 値の位置のコマンドは E_VALUE_POSITION。`and`/`or`/`not` は常に条件として評価
- [x] CL のマクロの中では、暗黙の本体を文の位置、引数を値の位置として扱う。コードウォーカーか lowering で実装する
- [x] capture / capture-lines / capture-json / status / run / glob / files / str
- [x] 一致しない glob は、v0.8 では警告を出して語のまま渡す (次のバージョンで E_NO_MATCH)。変えるのはコマンド引数の展開だけで、補完が使う `expand-glob` には触れない
- [x] `$name` を Lisp の部分でも使えるように (L4.3)。Lisp の束縛なら大文字にして照合し、シェル変数と環境変数は書いたまま照合する。`$status` は整数
- [x] 値を返す builtin (L4.4): jobs history dirs functions abbr type complete pwd
- [x] defcmd (define-shell-function は別名)
- [x] L2 2.2 の予約名は、新しく入る defcmd では v0.8 から E_PARSE。既存の書き方 (defun・define-shell-function・alias・abbr) では v0.8 は警告する
- [x] L2 2.2 の予約名の再定義を `nshell migrate` で知らせる。次のバージョンの E_PARSE は v0.9.0 の節で行う
- [x] ある名前が defun と defcmd または alias の両方で定義されたら、後の定義を採って警告する。abbr はスクリプトでは展開しない
- [x] `out` `view` `clip` `?-` は、P4・P5 で実装するまで E_NOT_IMPLEMENTED を返す
- [x] レコードと JSON の規則 (L4.6)、where の比較演算子 (L4.7)
- [x] スクリプトではトップレベルの値を表示しない (L4.8)

## P2-4 bare-line (L5)

- [x] bare-line の制御構文 (if・for・while・switch・function・begin)、here-doc (`<<`・`<<-`)、`!`、`not cmd; and cmd2` の形を v0.8 で削除する。実行前に E_UNSUPPORTED_SYNTAX で入力全体を拒否し、L5.3 の表にある同じ意味の S式を示す
  - 注記: 制御構文を本体に持つ alias の定義は、定義時に整った E_ 拒否ではなく内部エラーとクラッシュログを出して失敗する。本体は実行されないので拒否は成り立つが、整った E_ 拒否にするのは後続
- [x] 語の中の ( … ) を S式の置換に
- [x] `$xs[2]` の添字
- [x] bare-line の `,expr` は L5.1 の文法にないので、v0.8 では警告し、次のバージョンで削る

## P2-5 移行

`nshell migrate` はスクリプトを実行せずに読み、実行時の変数値やファイルの状態に依存する箇所を移行候補として表示する。候補と確定した警告は出力で区別する。

- [x] L7.2 の警告をすべて出す。警告には書き換え案を含める。`--json` では応答の `warnings[]` に入れる
- [x] 同じ箇所への警告は 1 セッションに 1 回だけ出す
- [x] `nshell migrate FILE`: 該当箇所と書き換え案の一覧 (書き換えはしない)。予約語 `migrate` を登録する

受け入れ条件 (P2-1〜P2-5 共通): `t/spec/` の v0.8 の期待値 (`it`) がすべて通り、次のバージョンの期待値は `it-fails` のまま残る。それ以外の golden は変わらない (変わったものは理由を PR に書く)。

## v0.9.0 の切り替え

- [ ] L7.2 の警告対象を各行の v0.9.0 の挙動に切り替える。予約名の再定義は E_PARSE にする
- [ ] 未定義の `$xs` は引数なしにし、`(last (list 1 2))` は CL の `last` を呼ぶ
- [ ] P2-2 の名前解決で PATH を見るのは最後の段だけにする
- [ ] v0.8 分類器 `+use-v08-resolution+` を削除する

## P2-6 削除

- [x] contracts 層の本番実装を対応する application・presentation 層に移し、置き換え済みのスタブを削除する
- [x] NFR 計測・競合ベンチのスクリプトのうち、P0-7 の計測で置き換えたものだけを削除する。fuzz の入力 (`scripts/measure-nfr-07-09.py` の `lisp_fuzz_source`) は P5-3 のために残す
- [x] fish 形式のビルトイン 10 個 (and or not break continue function count contains seq math)、prevd / nextd、pipeline-graph
- [x] slurp / barf、マウス、Ctrl-X 再実行、Alt-C / Alt-L / Alt-U / Alt-T の既定割り当て
- [ ] シナリオコーパスを、30〜40 本を目安に (基準に当たる 41 本) 絞る。batch のものは golden へ移し、それ以外は 1 本ずつ削除の理由を記録する。CI が ID を指定している P12・L02・T06・J05・Q03・Q07・Q08 は残す。1 本ずつの判定は [P1-7c-scenario-corpus.md](P1-7c-scenario-corpus.md) に従う。Q05 の NFS VM 専用ジョブと試行は、2026-11-15 の別々の試行で delayed glob の 3 回目と baseline glob の 1 回目が失敗し、nshell の変更ごとに CI が不安定になっていたため前倒しで外した (`e0c76568`)。git のプローブ待ちで入力が止まらないことを確かめるシナリオは、前倒しで外したものに含まれない。このシナリオは P2-6b で `t/e2e/test-signals.lisp` のテストに置き換えた。
  - [ ] [P1-7c-scenario-corpus.md](P1-7c-scenario-corpus.md) で [削除 (先にテストを足す)] にしたシナリオは、一覧の「削除の前に」に書いたテストを足し、そのテストと同じコミットで消す。系統ごとに次の小項目で進める
    進捗: reducer・描画、履歴、AI の対象は置き換え済み。e2e と補完には未置き換えのシナリオが残る。対応先は `t/scenarios/coverage.md` を参照する。
  - [x] `--command` とスクリプトの e2e (4 本): A06-login-environment、C17-approx-large-binary-and-invalid-utf8-output、K08-macro-expansion-error-location、O07-conditional-and-handler-case。この系統のほかのシナリオは置き換え済みである (対応は `t/scenarios/coverage.md` を参照)。golden へ移す K06・P07・P10・Q01 のスクリプトの入口を確かめる e2e も、この小項目で足す
    4 本と、C06・O01・O17・P05、K06・P07・P10・Q01 のスクリプトの入口は `t/e2e/test-smoke-script.lisp` の e2e で確かめる。O07 のトップレベルの handler-case (節が走らず終了コード 127) は設計どおりの期待値を `it-fails` で書いてあり、S3 (probe errexit-like・handler-upper) の実装で通常の `it` に戻す。K08 は L6 6.3 のとおりマクロ展開中のエラーを E_LISP_ERROR・終了コード 1・位置は呼び出し側とし (条件は `command-macro-expansion-error`)、スクリプトの終了コードは条件のエラーコードから L6 6.5 の表で決める。予約名の defcmd (E_PARSE) の終了コードは 1 から 2 になった。
  - [x] reducer と描画 (67 本): この系統で P1-7c が削除の対象にしたシナリオは削除し、置き換えテストに移した (対応は `t/scenarios/coverage.md` を参照)。paste のシナリオは、残す F08-large-bracketed-paste のシナリオに `screen.contains` を足してから消した
  - [x] 履歴 (27 本): この系統で P1-7c が削除の対象にしたシナリオは削除し、置き換えテストに移した (対応は `t/scenarios/coverage.md` を参照)
  - [ ] 補完 (6 本): J02-filename-insertion-pty、J03-cd-and-cdpath、J04-home-and-variable-path、J07-ssh-hostname、J17-approx-unknown-command-learning-responsiveness、J18-approx-completion-candidate-preview。この系統のほかのシナリオは置き換え済みである (対応は `t/scenarios/coverage.md` を参照)
  - [x] ジョブ (6 本): この系統で P1-7c が削除の対象にしたシナリオは削除し、置き換えテストに移した (対応は `t/scenarios/coverage.md` を参照)。テストを書く前に、PTY なしでジョブ制御が動くかを確かめる。`%run-terminal-command` で止めた子がジョブとして記録され、`fg`・`bg` で再開できることを、端末を持たないプロセスで 1 回流して確かめる (`src/application/manage-job.lisp` の 33〜52 行は端末の受け渡しを `ignore-errors` で包んでいる)。動かなければ、その系統のシナリオは消さずに残す本数の見直しに戻す
  - [x] AI (8 本): この系統で P1-7c が削除の対象にしたシナリオは削除し、置き換えテストに移した (対応は `t/scenarios/coverage.md` を参照)
  - [x] 静的な照合と flake (2 本): この系統で P1-7c が削除の対象にしたシナリオは削除し、置き換えテストに移した (対応は `t/scenarios/coverage.md` を参照)。2 本の確認を `t/unit/test-static-checks.lisp` に移し、`flake.nix` の 817〜829 行の `sourceInclude` (チェック用のソース) に `./flake.nix` と `./docs/src/getting-started.md` を足した。この 2 つを読み比べる確認なので、足さないと CI のサンドボックスでファイルが見つからない。もう一方の確認を読んでいる `scripts/test-run-scenarios.py` の 213 行も直した
  - [x] golden の追加: P1-7c で [golden へ移す] にした 13 本 (A12-no-config-skips-startup、B02-approx-remote-shell-command-contract、C02-quoted-unicode-arguments、C13-glob-patterns-and-unmatched-path、C15-approx-captured-command-value、E03-kill-percent-one、E04-disown-removes-job、E05-wait-collects-background-status、J02-same-second-directory-cache-invalidation、K06-sexp-and-command-island-evaluation、P07-theme-selection、P10-completion-definition、Q01-no-debug-dump) と、J03・J04 の「削除の前に」に書いた golden のケース 2 本 (`t/golden/J03-cd-and-cdpath.json`・`t/golden/J04-home-and-variable-path.json`) を `t/golden/` に置き、いまの 4 本と合わせて 19 本にする。Linux (x86_64-linux) の CI で 19 本が一致することを確かめてから、元のシナリオを消す
    #77 で Linux (x86_64-linux) の CI が 19 本すべてを通した。元のシナリオは #80 で消した。
  - [x] batch と source のシナリオ実行の削除: source の実行は最後の source シナリオを削除した `9bb0b174` で外した。batch の実行は最後の batch シナリオを削除するコミットで `flake.nix` から外す。先に外すと残りのシナリオが流れず、後に外すと空の選択で CI が失敗する。
    最後の batch のシナリオを削除するコミットで `scenarios-batch` の batch 実行を外した。runner のテストだけを `scenario-runner-tests` として残す。
  - [x] 後始末: batch の実行を外したあとに残る名前を直した。`.github/workflows/scenarios.yml` の 163 行と 171 行の step の名前、`flake.nix` 1186 行の `checks.scenarios-batch`、`t/scenarios/README.md` 343〜347 行の `scenarios-batch` と `--mode batch` の説明
- [x] cl-dataflow-kit・cl-boundary-kit への依存を外す。cl-dataflow-kit を参照するコードは残っていなかった。cl-boundary-kit の REPL 境界 (ホスト名・作業ディレクトリ・単調時計) と assistant のモデル境界の入れ物は、nshell 自身の構造体 (`src/presentation/repl-boundaries.lisp`、`packages/feature/assistant/src/infrastructure/model-boundary.lisp`) に置き換えた。cl-concurrent-kit と cl-resilience-kit は、固定している版の ASDF 定義が cl-boundary-kit に依存しないため変更していない
    両方とも flake の入力としては残す。cl-process-kit が cl-boundary-kit を、cl-regex-kit/benchmark が cl-dataflow-kit を要求し、`scripts/test-dependencies.lisp` の `cl-cli/test/shell-verification` と `cl-regex-kit/test` がそれらを読むため、開発シェルの `NSHELL_DEPENDENCY_SOURCE_REGISTRY` にだけ入れた。nshell のイメージにも `LICENSES/` にも入らない

### P2-6b の設計書とのずれ

contracts 層は unit テストに吸収する予定だったが、reader の実行や履歴展開など本番で呼ばれる実装を含んでいた。そのため本番実装を各層の通常のファイルに移し、実装に置き換えられたスタブを削除した。

[P1-7c-scenario-corpus.md](P1-7c-scenario-corpus.md) の判定と、実際の置き換え先には次の差がある。シナリオとテストの対応は `t/scenarios/coverage.md` に示す。

- 語単位の前進移動は実 PTY の e2e を指定しているが、置き換え先は `t/unit/test-input-state-navigation.lisp` の reducer テストである。Emacs の transpose は設計と実装のどちらも実 PTY の e2e である。
- Ctrl-C の直後に次のコマンドを実行する確認は unit を指定しているが、置き換え先は `t/e2e/test-smoke.lisp` の実 PTY である。
- private モードの履歴は `:history-p nil` を指定しているが、それでは既存履歴を読み込まない。元シナリオの private モードに合わせ、置き換えテストは `:history-p t :private-p t` を使う。
- 履歴の自動提案、補完の提案、cwd 順の履歴提案、Enter で提案を採用しないこと、提案中もキー入力に応答することは unit を指定しているが、置き換え先は `t/e2e/test-history.lisp` の実 PTY である。
- S式提案の分類と承認は unit を指定しているが、置き換え先は `t/e2e/test-smoke.lisp` の実 PTY である。sidecar の再起動自体は検証していない。
- XDG の init ファイルと conf.d の順序は非 PTY のテストを指定しているが、置き換え先は `t/e2e/test-smoke.lisp` の実 PTY のみである。
- 色深度ごとの SGR 出力は unit に加え `t/e2e/test-signals.lisp` に実 PTY の色深度テストを追加した。
- 履歴の保存先の元シナリオは XDG の環境変数を渡している。「渡さない」という P1-7c の記述は誤りである。
- 最後の失敗を説明する機能の PTY テストに対する故障注入は証明できなかった。unit テストで説明候補の分岐を無効にした故障を検出している。
- transient prompt の元 JSON はその設定や表示を確認していなかった。`[1 · ?]` という表示は failure-explain による exit 表示であり、元 JSON は `[1]` を要求していなかった。

実 PTY のテストは Nix の hermetic sandbox では skip される。通常 CI の `integration` ジョブはホストで実行し、release workflow にも実 PTY を実行する `integration` ジョブがある。

受け入れ条件: 全テストが通り、inventory/I1〜I9 の「削除候補」がすべて消えている。
