# 体験をさらに上げる — 待たせず、使い回せて、迷わない

ここまでの設計 (U1〜U4) の上に足すアイデアです。どれも、既にある履歴の記録 (cwd・status・所要時間)、値パイプライン、知識ベース (06) を土台にしているので、新しい仕組みを増やさずに済みます。

*出力ストア: 直前の出力を値として使う*

```
~/src/nshell main ❯ cargo test
test result: FAILED. 41 passed; 3 failed
✗ 101  · 出力は (out) に保存
❯ (-> (out) (where (match :text "FAILED")))
 line  text
 212   parser::tests::here_doc FAILED
 388   lexer::tests::unicode  FAILED
 401   lexer::tests::emoji    FAILED
```

*レコードは自動で表に。(view) で対話的に*

```
❯ (-> (jobs) (select :id :state :command))
 id  state     command
 1   running   npm run dev
 2   stopped   vim README.md
 3   done      cargo build --release
 3 rows · (view) で絞り込み・並べ替え
```

*Ctrl-R: あいまい検索と、場所・結果での絞り込み*

```
history › mk tst     [この dir] [失敗] [ai]
 ▸  make test             ✓ 0.8s · 2 分前
    make test-fast        ✓ 0.3s · 昨日
    make -C t smoke       ✗ 2   · 3 日前
  cwd ~/src/nshell · Tab で絞り込みを切り替え
```

*cd の補完: よく行く場所を上に*

```
~/src/nshell main ❯ cd nshell
 ▸  ~/src/nshell          312 回 · 今日
    ~/src/nshell/docs     41 回 · 先週
    ~/work/nshell-bench   3 回 · 先月
  cd の補完の並び順。履歴の cwd から頻度と新しさで順位づけ
```

## どこから手をつけるか

すぐ効く

効果 大 · 手間 小

- 非同期プロンプト
- あいまい履歴検索と絞り込み
- 頻度順の cd
- 括弧の自動ペアと色分け
- 長いコマンドの通知

大きな賭け

効果 大 · 手間 大

- 出力ストア
- 表の自動表示と (view)
- プロジェクト設定と Nix 統合
- bash からの書き換え

ついでに

効果 中 · 手間 小

- clip
- Alt-T のファイル挿入
- 改行時の自動インデント
- 色覚に配慮したテーマ
- スクリーンリーダー向け (ui :plain)

あとで

効果 中 · 手間 大

- 状況に応じたセグメント
- 履歴の共有
- nshell profile

### 待たせない

非同期プロンプト

追加

プロンプトはすぐ出し、git の状態などは取れたら差し替える。キー入力を外部コマンドで止めない。

長いコマンドの通知

追加

10 秒以上かかって端末が裏にあるとき、終わったらデスクトップ通知。TERM_PROGRAM に応じて OSC 777・9・99 を使い分ける。tmux の下では、明示的に有効にしたときだけ出す。タイトルにも進行を出す。

nshell profile

追加

起動・プロンプト・補完のどこが遅いかを表示。性能の予算そのものは 08 で守る。

### 出力を使い回す

出力ストア

追加

各コマンドの出力を上限つきで保持し、(out) や (out -2) で (:line :text) のレコードとして取り出す。--private では保存しない。ai why もここを読む。

表の自動表示と (view)

追加

値位置のレコードは揃えた表で出す。(view) で絞り込み・並べ替え・列の選択を対話的に。

clip

追加

値や出力をクリップボードへ (OSC 52、macOS は pbcopy)。マウスを外しても困らない。

### 探す・移動する

あいまい履歴検索

残す

Ctrl-R をあいまい一致にし、この dir・失敗・AI 実行で絞り込む。履歴が既に cwd と status を持っているので追加の記録は不要。autosuggest も同じディレクトリの履歴を優先する。

頻度順の cd

追加

履歴の cwd から「よく行く・最近行った」場所を順位づけ、cd の補完の並び順に使う。補完を通さずに、cd 数文字で暗黙にジャンプすることはしない。

ファイルのあいまい挿入

追加

Alt-T でファイル名をあいまいに探して入力欄に入れる (Ctrl-T は文字の入れ替えのまま)。

### 場所に合わせる

プロジェクト設定

追加

.nshell.lisp でそのリポジトリ用の abbr・関数・rules.pl を読む。初回は nshell trust で許可したものだけ (direnv と同じ考え方)。

Nix との統合

追加

flake.nix のあるディレクトリでは nix develop の環境を取り込むか 1 行で提案。プロンプトに Nix 環境の印。提案するだけで、nshell が自分で nix develop を実行することはない。

状況に応じたセグメント

追加

kubectl や aws を打っているときだけ context をプロンプトに出す。規則で書く (06)。

### S式を書きやすく

括弧の自動ペアと色分け

追加

( で ) を補い、入れ子の深さで括弧の色を変える。対応括弧のハイライトと合わせて。文字列の中と bare-line では自動ペアを無効にする。) を打ったときは、補った閉じ括弧を飛び越す。

改行時の自動インデント

追加

開いた括弧の中で Enter したら続きの行を揃える。複数行の S式が読みやすくなる。揃え方は「S式のインデントの基準」の規則表に従う。

bash からの書き換え

追加

bash の for や if を貼ると、同じ意味の S式を提案 (規則で変換、無理なら AI)。移行の壁を下げる。

### 誰でも使える

スクリーンリーダー向けモード

追加

再描画の小技を使わず、変化を素直な行として出す。U9 の ui :plain で実現する。実際のスクリーンリーダーでの確認は、P0〜P6 の計画に入れない。

色覚に配慮したテーマ

追加

safe / confirm / block を色だけでなく記号と明度で区別 (● ▲ ■)。高コントラスト版も。

履歴の共有

追加

複数の端末で履歴をプロンプトごとに同期。各セッション内の順序は保つ。

## S式のインデントの基準

改行時の自動インデントが従う規則です。Emacs の Common Lisp インデント (`common-lisp-indent-function`、`cl-indent.el`) を基準にし、本体を持つ形式は原則として本体を 2 字下げ、関数呼び出しの引数は、引数が開き括弧の行にだけあるときは 1 つ目の引数の列に揃えます。形式ごとの違い (loop の節、case の節の本体、既存の継続行があるときの桁など) は表のとおりです。表にない形式は `cl-indent.el` の同名の定義に従います。ここでいう桁は行頭を 0 とした列の番号で、表の +N は特に断らない限りその形式の開き括弧の列からの桁数です。

### 規則

| 形式 | 規則 (何がどこに揃うか) | 根拠 (cl-indent.el の put のキーと関数名) | 例 (入力 → 次行の桁) |
|---|---|---|---|
| 一般の関数呼び出し | 引数が開き括弧の行にだけあるときは、1 つ目の引数の列。新しい行に引数が既にあるときは、その行の字下げ (その行の最初の要素の列)。引数がまだなければ開き括弧の次の列 (1 桁)。空行は前後の要素の位置を変えないので、桁も変えない。 | put なし。`common-lisp-indent-function-1` が規則を返さず、`calculate-lisp-indent` の既定に落ちる。既定は、直前の要素がある行の最初の要素の列を返す。 | `(foo a` → `b` は 5 桁<br>`(foo` → `bar` は 1 桁<br>`(foo a` の次行の `b` が 8 桁なら、その次の `c` も 8 桁 |
| `defun` / `defmacro` | 本体は開き括弧 +2。引数リストが新しい行なら +4。 | `(put 'defun 'common-lisp-indent-function '(4 &lambda &body))`。defun 相当の既定は `lisp-indent-defun-method`。`defmacro` は `get 'defun` の値 (cl-indent.el の別名 `(defmacro . defun)`)。 | `(defun foo (x)` → `body` は 2 桁<br>`(defun foo` → `(x)` は 4 桁 |
| `let` / `let*` | 束縛リストが新しい行なら +4。2 個目以降の束縛は最初の束縛の列。本体は +2。 | `(put 'let 'common-lisp-indent-function '((&whole 4 &rest (&whole 1 1 2)) &body))`。`let*` は `get 'let` の値 (cl-indent.el の別名 `(let* . let)`)。 | `(let ((a 1))` → `body` は 2 桁<br>`(let ((a 1)` → `(b 2))` は 6 桁<br>`(let* ((a 1)` → `(b 2))` は 7 桁 |
| `lambda` | 本体は +2。引数リストが新しい行なら +4。 | `(put 'lambda 'common-lisp-indent-function '(&lambda &rest lisp-indent-function-lambda-hack))` | `(lambda (x)` → `body` は 2 桁<br>`(lambda` → `(x)` は 4 桁 |
| `flet` / `labels` / `macrolet` | 各ローカル関数定義の本体は、その定義の開き括弧 +2。外側の本体は +2。 | `(put 'flet 'common-lisp-indent-function '((&whole 4 &rest (&whole 1 &lambda &body)) &body))`。`labels` と `macrolet` は `get 'flet` の値 (cl-indent.el の別名 `(labels . flet)`、`(macrolet . flet)`)。 | `(flet ((f (x)` → `body))` は 9 桁<br>`(labels ((f (x)` → `body))` は 11 桁<br>`(macrolet ((m (x)` → `body))` は 13 桁 |
| `multiple-value-bind` / `destructuring-bind` | 引数リストが新しい行なら +6。値式は +4。本体は +2。 | `(put 'multiple-value-bind 'common-lisp-indent-function '((&whole 6 &rest 1) 4 &body))`。`destructuring-bind` は同じ値。 | `(multiple-value-bind (a b)` → `(values 1 2)` は 4 桁、その次の `body` は 2 桁<br>`(destructuring-bind (a b)` → `form` は 4 桁、その次の `body` は 2 桁 |
| `handler-case` | 最初のフォームは +4。節は +2。節の本体は +4。 | `(put 'handler-case 'common-lisp-indent-function '(4 &rest (&whole 2 &lambda &body)))` | `(handler-case` → `form` は 4 桁<br>`(error (e)` は 2 桁、その次の `body` は 4 桁 |
| `handler-bind` | `let` と同じ。本体は +2。 | `put 'handler-bind` は `get 'let` の値 (cl-indent.el の別名 `(handler-bind . let)`)。 | `(handler-bind ((error #'handle))` → `form` は 2 桁 |
| `case` / `ecase` / `typecase` | 節は +2。節の本体は +3。最初のフォーム (キー) が新しい行に来るときは +4。 | `(put 'case 'common-lisp-indent-function '(4 &rest (&whole 2 &rest 1)))`。`ecase` と `typecase` は `get 'case` の値 (別名)。 | `(case x` → `(1` は 2 桁、その次の `body` は 3 桁<br>`(case` → `x` は 4 桁<br>`(ecase x` と `(typecase x` も `(case x` と同じ |
| `when` / `unless` | 最初の引数のあとの本体は +2。 | `(put 'when 'common-lisp-indent-function 1)`。`unless` も同じ値。 | `(when x` → `body` は 2 桁<br>`(unless x` → `body` は 2 桁 |
| `dolist` / `dotimes` | 本体は +2。 | `(put 'dolist 'common-lisp-indent-function '((&whole 4 2 1) &body))`。`dotimes` は `get 'dolist` の値 (別名)。 | `(dolist (x xs)` → `body` は 2 桁<br>`(dotimes (i n)` → `body` は 2 桁 |
| `loop` | 拡張 `loop` のキーワードとフォームは +6。単純 `loop` は +1。判定は `lisp-extended-loop-p` で、`loop` の次の要素が `:` か単語構成文字で始まれば拡張、`(` などで始まれば単純。次の要素がまだないとき (改行しただけ、空行だけが続く) は判定がエラーになり、拡張として 6 桁になる。空行の先に要素があれば、その要素で判定する。 | put なし。`common-lisp-indent-function` が `loop` を特別扱いして `common-lisp-loop-part-indentation` を呼ぶ。判定は `lisp-extended-loop-p`。`lisp-loop-keyword-indentation` と `lisp-loop-forms-indentation` は 6、`lisp-simple-loop-indentation` は 1。 | `(loop for x in xs` → `do (foo x)` は 6 桁<br>`(loop` → `(foo))` は 1 桁<br>`(loop` のあと空行だけ → 6 桁 |
| put のない `with-*` 系 (`with-open-file`、`with-input-from-string` など) | 本体は +2。 | put なし。`common-lisp-indent-function-1` が名前の接頭辞 `with-` を見て `(&lambda &body)` を当てる。 | `(with-open-file (s path)` → `body` は 2 桁<br>`(with-input-from-string (s str)` → `body` は 2 桁 |
| `with-output-to-string` | 最初の引数 (ストリーム変数) が新しい行に来るときは +4。本体は +2 (put があるので名前の判定より優先)。 | `(put 'with-output-to-string 'common-lisp-indent-function '(4 2))` | `(with-output-to-string (s)` → `body` は 2 桁<br>`(with-output-to-string` → `(s)` は 4 桁 |
| `cond` | 節は +2。節の本体は +3。 | `(put 'cond 'common-lisp-indent-function '(&rest (&whole 2 &rest 1)))` | `(cond` → `(test body)` は 2 桁、`(test` の次の `body` は 3 桁 |
| `progn` | 本体は +2。 | `(put 'progn 'common-lisp-indent-function 0)` | `(progn` → `(foo)` は 2 桁 |
| 行頭が `)` の行 (例外) | 行の最初の非空白文字が `)` なら、その `)` が閉じる開き括弧の列。`)` が続いても、後ろにコメントや別の式があっても同じ。 | nshell の規則。Emacs は通常の行と同じ桁に置くが、この 1 点だけ採らない。 | `(let ((x 1))` → `)` は 0 桁<br>`(foo a` → `))` は 0 桁<br>`(foo a` → `) ; c` は 0 桁<br>`(foo a` → `)) ; c` は 0 桁 |
| `defcmd` (nshell) | `defun` と同じ。本体は +2。引数リストが新しい行なら +4。 | nshell の設計。Emacs では put なしで、`def` 接頭辞の判定 (tentative-defun) が `lisp-indent-defun-method` を当てる。 | `(defcmd deploy (env)` → `body` は 2 桁<br>`(defcmd deploy` → `(env)` は 4 桁 |
| `with-env` (nshell) | nshell は `let` と同じ規則で扱う。束縛リストが新しい行なら +4。継続は最初の束縛の列。本体は +2。 | nshell の設計。Emacs では put なしで、`with-` 接頭辞の判定が `(&lambda &body)` を当てる。表の例の位置では Emacs も同じ桁になるが、束縛の値の式の継続行は一致しない。 | `(with-env ((FOO "1"))` → `body` は 2 桁<br>`(with-env ((FOO "1")` → `(BAR "2"))` は 11 桁<br>`(with-env` → `((FOO "1"))` は 4 桁 |

入れ子のときはその形式の開き括弧の列に足します。たとえば `(when x` の本体にある `(let ((a 1))` の本体は 4 桁です (let の開き括弧が 2 桁)。

`defcmd` と `with-env` は、nshell が defun 相当・let 相当と決めます。`defcmd` は名前・引数リスト・本体の並びが `defun` と同じで、`with-env` は束縛リストと本体の並びが `let` と同じだからです。`defcmd` は Emacs でも `def` 接頭辞の判定で `defun` と同じ桁になります。`with-env` も、表の例の位置 (束縛リストの継続行、束縛リストが新しい行、本体) では、Emacs の桁が表と一致します。ただし Emacs は `with-` 接頭辞に `(&lambda &body)` を当てるので、束縛の値の式を次の行に続ける位置では一致しません。`(with-env ((FOO "1"` の次は 16 桁で、`(let ((a 1` の次の 8 桁とは違います。nshell は `with-env` を `let` と同じ規則で扱います。どちらも、nshell は名前の接頭辞の判定に頼らず、この 2 つを表に明記します。

行頭の既存のタブは 8 列ごとの次のタブ停止位置まで進めて数えます (Emacs の既定 `tab-width` は 8)。行頭のタブ 1 文字は 8 桁、2 文字は 16 桁です。空白のあとのタブもその位置から次のタブ停止位置まで進みます (空白 1 文字のあとのタブは 8 桁)。nshell が新しく入れる字下げは空白で、タブは使いません。

### 確かめた方法

Emacs 31.1.90 を `emacs --batch -Q` で起動し、`cl-indent` を読んで `lisp-mode` のバッファで測りました。`lisp-indent-function` に `common-lisp-indent-function` を設定し、1 行目はそのまま、2 行目だけを `indent-according-to-mode` でインデントして `(current-indentation)` を読みます。

```sh
emacs --batch -Q --eval '(progn
  (require (quote cl-indent))
  (with-temp-buffer
    (insert "(let ((a 1))\nbody)")
    (lisp-mode)
    (setq-local lisp-indent-function (quote common-lisp-indent-function))
    (goto-char (point-min))
    (forward-line 1)
    (indent-according-to-mode)
    (princ (current-indentation))))'
```

出力は `2` です。同じ形で各形式を流し、`(foo a` は 5、`(loop for x in xs` は 6、先頭にタブ 1 文字を置いた `(defun foo (x)` は 10、タブ 2 文字なら 18 になりました。代表的な入力では `indent-region` でも同じ桁になりました。`put` の値は `(get 'let 'common-lisp-indent-function)` などで確認しています。

規則の適用範囲も同じ方法で実機で測りました。`(loop` のあとが空行だけなら次は 6 桁、次行に `(foo))` があれば 1 桁です。`(foo a` の次行の `b` が 8 桁なら、その次の `c` も 8 桁になります (継続行がなく、引数が開き括弧の行にだけあれば `b` は 5 桁)。`(case` の次行は 4 桁、`(case x` の次行は 2 桁です。`(with-output-to-string` の次行は 4 桁、`(with-output-to-string (s)` の次行は 2 桁です。`(with-env ((FOO "1")` の継続行は 11 桁で、表の 11 桁と一致します。`(let ((a 1)` の継続行は 6 桁です。形式名の長さが違うので、同じ規則でも桁は違います。束縛の値の式の継続行は、`with-env` が 16 桁、`let` が 8 桁です。`)`・`))`・`)) ; c` は、`(let ((x 1))` のあとでどれも 2 桁、`(foo a` のあとでどれも 5 桁です。

nshell 側の現在の値は `src/domain/parsing/sexp-scanner.lisp` の `%depth-scan-open-indent` と `%depth-scan-column` を読んで求めました。nshell のビルドとテストは実行していません。

### 現状との差異

いまの nshell は開いた形式の中ではいちばん内側の開き括弧の列に 2 を足す 1 つの規則で次の行の桁を決めます (`src/domain/parsing/sexp-scanner.lisp` の `%depth-scan-open-indent`)。カーソルからその行の行末までの最初の非空白文字が `)` のときだけ、その `)` が閉じる開き括弧の列に置きます。`)` が複数続くとき、`)` のあとにコメントや別の式が続くときも同じ判定です。文字列・`|...|`・ブロックコメントの継続行と here-doc 本文は別の規則です。次の表はこの規則と上の表の差です。現在の値はコードを読んで求め、nshell は実行していません。Emacs の値は実行して測りました。最初の 2 行は以前から分かっていた差異で、1 行目が形式を問わない +2、2 行目がタブを 1 列と数えることです。最後の行は行頭が `)` の行について Emacs と違う理由を残すためのものです。

| 挙動 | 基準の出典 | 判定 (直す/残す) | 修正する PR |
|---|---|---|---|
| 本体と引数の行を、形式を問わず、いちばん内側の開き括弧の列 +2 だけで決めている。関数呼び出しの引数も本体も、同じく開き括弧 +2 になる。 | 規則表の全体。コードを読んで確認した。 | 直す | |
| タブを 1 列として数える。開き括弧より前のタブ 1 文字を 1 桁と数えるが、Emacs は次のタブ停止位置 (8 列ごと) まで進める。先頭にタブ 1 文字を置いた `(defun foo (x)` の次行は、nshell では 3 桁、Emacs では 10 桁になる。タブ 2 文字なら Emacs は 18 桁になる。 | 規則表のタブの扱い。コードを読んで確認した (nshell は実行していない)。 | 直す | |
| 一般の関数呼び出しの引数を、1 つ目の引数の列に揃えない。`(foo a` の次行 `b` は Emacs で 5 桁だが、nshell は 2 桁にする。 | 規則表の「一般の関数呼び出し」 | 直す | |
| 先頭行に引数がないときの 2 行目を、形式に応じた桁にしない。`(foo` は 1 桁、`(let` は 4 桁、`(defun foo` は 4 桁、`(multiple-value-bind` は 6 桁だが、nshell はどれも 2 桁にする。 | 規則表の「一般の関数呼び出し」「let」「defun」「multiple-value-bind」 | 直す | |
| `multiple-value-bind` と `destructuring-bind` の値式、`handler-case` の最初のフォームを 4 桁にせず、2 桁にする。 | 規則表の「multiple-value-bind」「destructuring-bind」「handler-case」 | 直す | |
| `let` と `let*` の束縛リストの継続行を、最初の束縛の列に揃えない。Emacs はそれぞれ 6 桁と 7 桁だが、nshell は束縛リストの開き括弧 +2 で、7 桁と 8 桁にする。 | 規則表の「let」「let*」 | 直す | |
| `loop` の継続行を 6 桁 (拡張) や 1 桁 (単純) にせず、2 桁にする。 | 規則表の「loop」 | 直す | |
| `case` と `cond` の節の本体を 3 桁 (節の開き括弧 +1) にせず、4 桁 (節の開き括弧 +2) にする。 | 規則表の「case」「cond」 | 直す | |
| 行頭が `)` の行 (`)` が複数続く行、`)` のあとにコメントが続く行、`)` のあとに別の式が続く行を含む) を、Emacs のようにその位置の通常の行の桁 (`(foo a` なら 5 桁、`(let ((x 1))` なら 2 桁) に置かず、最初の `)` が閉じる開き括弧の列 (0 桁) に置く。現行の判定は、カーソルから行末までの最初の非空白文字が `)` かだけを見るので、`)`・`))`・`)) ; c` のどれも同じ列になる。 | 規則表の「行頭が `)` の行」。Emacs の挙動は実行して確認した (`))` と `)) ; c` も通常の行と同じ桁)。 | 残す (開き括弧に対応する位置のほうが構造を読みやすく、既存のテスト (`t/unit/test-sexp-scanner.lisp` の `indents-at-a-close-delimiter-using-the-frame-open-in-the-cursor-prefix`) が固定している) | |

1 行目は一般則、3 行目から 8 行目はその現れ、9 行目は行頭が `)` の行の例外です。修正する PR は直した PR で埋めます。いまは空欄です。
