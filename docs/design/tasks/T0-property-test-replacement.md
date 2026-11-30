# T-0 例示テストを性質テストへ置き換える規則

W1 の各レーン (L-editor、L-prompt、L-history、L-complete、L-machine、L-assistant、L-jobs) が、unit の例示テストを性質テスト (生成した入力で不変条件を確かめるテスト) に置き換えるときの規則。根拠は、リポジトリ外の AI native 化の計画書にある決定 D-09 (性質で表せる unit の例示テストは置き換え、回帰の例は性質の固定入力として残す。e2e・PTY・golden・言語の適合表は例のまま残す) と、要件 FR-008 (各 unit テストファイルが、置き換え済みか、例のまま残す理由を 1 行で記録済みのどちらかであること)。この文書だけで規則が分かるように、必要な内容を本文に書いた。

規則の対象は `t/unit/` のテストファイルだけである。

## 性質テストの書き方

性質テストは `t/support/pbt.lisp` の `check-property` と `property` で書く。両方とも cl-weave (`flake.lock` で固定している v1.3.0) の seed つき runner の上で動く。

- 生成した入力は seed で決まる。環境変数 `CL_WEAVE_PROPERTY_SEED` で seed を、`CL_WEAVE_PROPERTY_TESTS` で試行数を固定できる。どちらも未設定なら seed は 8675309 で、毎回同じ入力になる。
- 失敗したときは失敗した試行の番号 (0 始まり)、seed、元の入力、縮小後の入力を出す。メッセージの `CL_WEAVE_PROPERTY_SEED=<seed>` を付けて再実行すると、同じ失敗が再現する。
- 試行数の既定は `check-property` が 100、`property` が 50 である。`CL_WEAVE_PROPERTY_TESTS` は、`:trials` を指定した呼び出しも含めてすべてを上書きする。

後続レーンへの注意として、seed の既定は固定 (8675309) である。CI は成功したときに seed も試行数も出さず、毎回同じ入力を試す。新しい入力を試すには、実行する側が `CL_WEAVE_PROPERTY_SEED` に別の値を渡す必要がある。

### 共通の生成器

後続レーンは次を使う。定義は `t/support/pbt.lisp` と `t/support/pbt-generators.lisp` にあり、すべて引数なしの関数で、中身は cl-weave の生成器である。

| 対象 | 公開名 |
|---|---|
| シェルの語 | `gen-shell-word` `gen-shell-quoted-word` (引用符の中身の文字は、`'`、`$`、バッククォート、`!`、改行を含まない) `gen-shell-word-list` `gen-shell-command` `gen-shell-variable-name` `gen-shell-operator-only-input` |
| S 式 | `gen-sexp-source` (釣り合った括弧のソース文字列) `gen-sexp-form` (形式) |
| キー列 | `gen-key-event` `gen-key-sequence` (実際の `key-event`。文字キーと、既定のキー束縛表 `+default-input-dispatch-bindings+` にある全キー。`:char` と `:paste` は束縛表にないので、前者は文字キーとして、後者は `include-paste-p` で別に生成する) |
| `input-state` | `gen-input-state` (カーソルが範囲内の状態だけを作る) |
| 数・文字列 | `gen-integer` `gen-in-range` `gen-string` `gen-prompt-text` `gen-terminal-width` |
| 生成器の部品 | `make-pbt-generator` `pbt-weave-generator` `pbt-sample` `pbt-random-below` |

旧来の縮小関数 `shrink-integer`、`shrink-shell-word`、`shrink-shell-command`、`shrink-prompt-text` も残してある。ただし、これらは生成器の値の領域を知らない。`(変数 生成器 縮小関数)` の束縛に縮小関数を書くと、`pbt-weave-generator` は生成器に組み込んだ縮小を丸ごとその関数に置き換える。そのため、領域内の値に制約がある生成器 (たとえば長さ 1 以上の `gen-shell-word`) でも、`""` や 0 のような領域外の候補が出て、縮小後の入力が生成器の契約を破る。縮小関数を書かなければ、生成器に組み込んだ縮小が使われる。

`t/unit/test-expansion-arithmetic-glob.lisp` の 439 行 `(start (gen-in-range 97 122) #'shrink-integer)` は、`shrink-integer` が 0 を候補にするので、領域 [97, 122] の外へ縮む。

既存のテストを性質テストに置き換えるレーンは、触れた束縛から `#'shrink-*` を外す。`t/unit/` の既存の束縛に多数あるので、置き換えるファイルごとに外す。

### 書くときの罠

- cl-weave の `gen-integer` と `gen-string` は nshell のものと意味が違う。`nshell/test` に import しない。cl-weave のものは `cl-weave:gen-integer` のように接頭辞を付けて使う。`check-property` はどちらの生成器も受け取る。
- cl-weave が失敗と見なすのは `error` だけである。`check-property` は本体が `nil` を返したときに失敗にするが、cl-weave 付属の `it-property` を直接使うときは `expect` で検証するか、エラーを出す。
- 縮小は、同じクラスの条件で失敗し続ける候補だけを採る。比べるのはクラスだけなので、本体が `nil` を返す失敗は、`nil` を返した理由が違っても同じ種類の失敗になる。上限の 1000 は、縮小で評価する候補の回数である。上限で打ち切ると、失敗の報告に「縮小が上限で止まった」と出る。この場合の縮小後の入力は最小とは限らない。縮小が比べるのは条件のクラスだけなので、本体が `nil` を返す失敗とエラーの失敗は別のクラスだが、`(error "A")` と `(error "B")` はどちらも `simple-error` になり、縮小が元の失敗とは別の原因の失敗へ移ることがある。
- 性質の本体の中で生成器を呼ぶと、本体の評価ごとに、seed とその回の束縛値から決まる固定の RNG で抽選する。同じ束縛値を再評価すれば同じ抽選になり、縮小や報告の再評価でも同じ失敗が再現する。次の場合は失敗が再現しない。
  - 性質の外で生成器を呼ぶ。この場合は、プロセスに 1 つの乱数列を使う。
  - `random` を呼ぶ素の関数を生成器として渡す。seed の影響を受けない。
- 乱数の剰余に `cl-weave::property-random-below` を使わない。下位ビットが周期的で、上限 2 なら 0 と 1 が交互に出る。`pbt-random-below` は上位ビットを使う。上限は 2^31 までで、超えると `type-error` になる。
- `gen-sexp-*` は記号を `NSHELL/TEST` パッケージに intern する。
- `t/support/pbt.lisp` は cl-weave の内部 (`make-property-generator`、`run-property`、`property-seed` など) に依存している。`flake.lock` で cl-weave を上げるときは、`t/unit/test-pbt-foundation.lisp` を通して確かめる。

## 置き換えるもの、例のまま残すもの

性質で表せる unit の例示テストは、性質テストに置き換える。回帰の例は性質の固定入力として残す。次は例のまま残す。

- e2e、PTY、golden、言語の適合表 (`t/e2e/`、`t/golden/`、`t/spec/` とシナリオ)
- 性質にできない例。出力の文字列そのもの、エラーメッセージの文面、外部プロセスや端末との実際のやり取りなど、期待値が入力の関数として書けないもの

`t/unit/` の各テストファイルは次のどちらかの状態で完了とする。

1. 性質テストに置き換えてあり、回帰の例が性質の固定入力として残っている。
2. 例のまま残す理由がそのファイルの先頭に 1 行のコメントとして書いてある。

1 つのファイルに、置き換えた例と、例のまま残す例が混在するときは、残す例ごとに理由を 1 行のコメントで書く。

### 性質の見つけ方

次の形に当てはまる例は、性質にできることが多い。

| 形 | 例 |
|---|---|
| 往復 | 解析して組み立て直すと元に戻る。入力して消すと状態が戻る |
| 不変条件 | `input-state` のカーソルが常に範囲内にある。生成した括弧の釣り合いが保たれる |
| 冪等 | 同じ操作を 2 回かけても 1 回と同じになる |
| 参照との一致 | 展開が bash と一致する。基準にできる参照実装 (bash、fish) がある領域 |
| 単純なモデルとの一致 | 補完の候補が、全候補を総なめにして絞った結果と一致する |

固定入力は `check-property` の前に同じ本体を具体的な値で呼ぶか、`it-each` で並べる。回帰の例の `it` に、元の不具合が分かる名前を残す。

## 例を消してよい条件

置き換えた例を消してよいのは次の 2 つが両方とも成り立つときだけである。

### 条件 1: 対象モジュールのカバレッジが下がらない

`AGENTS.md` の隔離環境で `sbcl --script scripts/coverage.lisp` を、変更前と変更後に 1 回ずつ実行し、対象ファイルの値を比べる。

- 値は `$NSHELL_COVERAGE_DIR/coverage-files.json` の、対象ファイルごとの `expression-percent` を使う。この道具が出すのは sb-cover の式カバレッジ (式の実行率) で、行単位の値はない。行カバレッジの代わりに式カバレッジで比べる。
- 変更前は置き換えを始める前の同じコミットで測る。対象ファイルのどれか 1 つでも変更後の値が下がったら、消さない。
- 集計の `NSHELL_COVERAGE` 行の `tests-passed=T` も確かめる。

### 条件 2: 消した例が検出していた故障を、性質テストも検出する

cl-weave の `run-mutations` で示す。`run-mutations` は、引用した式 (`'(defun ...)`) の算術・比較・真偽値・条件分岐を 1 か所ずつ書き換えた変異版を作り、それぞれを判定関数に通す。変異版で判定関数が通れば `:survived` (見逃し)、失敗すれば `:killed` (検出) である。

手順は次のとおり。

1. 対象の関数について、消す予定の例と、置き換えた性質の 2 つを、それぞれ判定関数にする。判定関数は「すべて通れば真」を返す。
2. 実際のソースから defun を読み、変異版を作り、2 つの判定関数にそれぞれ通す。
3. 例の判定関数が検出し、性質の判定関数が見逃した変異版の一覧を作る。
4. 一覧が空なら、例を消してよい。空でなければ、その変異版を検出できるように生成器か性質を直す。直せないときは、その変異版を検出していた例を、性質の固定入力として残す。

両方の判定関数が見逃した変異版は、消す根拠には影響しない。ただし PR の記録には載せる。等価な変異版 (挙動が変わらないもの) でなければ、テストの穴である。

#### `run-mutations` が実際のソースで使えるか (実測)

結論は「制限つきで使える」である。手元で、実際のソースの defun を読み込んで変異させ、例の判定関数と性質の判定関数を比べた。

測った 5 つの関数と結果は次のとおりである。変異版の数は 35 で、どちらも検出したのが 18、例だけが検出したのが 12、性質だけが検出したのが 3、どちらも見逃したのが 2 だった。

| 関数 | 変異版 | 例が検出 | 性質が検出 |
|---|---|---|---|
| `%truncate-segments` | 1 | 1 | 1 |
| `glob-match-p` | 11 | 7 | 10 |
| `bracket-range-member-p` | 5 | 4 (1 件は 3 秒の時間切れ) | 3 |
| `%brace-range-expansion` | 4 | 4 | 2 |
| `%arith-eval` | 14 | 14 | 5 |

例だけが検出した 12 件は、次のとおりである。性質が文字範囲 `{a..c}` と、`+ - *` 以外の演算子を生成しないために見逃した。この 12 件の例を消すと検出力が下がる。

- `%brace-range-expansion` の文字の範囲の分岐 2 件
- `%arith-eval` の論理否定、右シフト、比較 6 種、`if` の分岐 9 件
- `bracket-range-member-p` の単一文字の分岐 1 件

どちらも見逃した 2 件は、`glob-match-p` の `?` の境界 (`(glob-match-p "?" "a")` が偽になる) と、`bracket-range-member-p` の `[x-]` の末尾の `-` である。どちらも実際のテストの穴である。

測った範囲の制限は次のとおりである。

- 変異の種類は 4 つだけで、`+ - * /` の入れ替え、`= /= < > <= >=` の入れ替え、`t` と `nil` の反転、`if` の分岐の入れ替えである。`char=`、`string=`、`and`/`or`、`1+`、`plusp` などは変異しない。
- `src/domain/` と `src/presentation/` の `defun` のうち、約半数は変異版が 0 個である。変異版が 0 個の関数は、この方法では何も示せない。
- 実測の判定関数は、対象関数を直接呼ぶテストだけで、間接の呼び出し元のテストは含めていない。実際の PR では、置き換える前後のテストファイルの全体を判定関数にする。
- 再帰する変異版でスタックが尽きると、`sbcl --script` はプロセスごと止まる。下の枠の `lose_on_corruption_p` の行が必要である。
- 無限ループする変異版は `:timeout-ms` で止められるが、止まるまでの時間がかかり、結果は `:killed` でなく `:errored` になる。判定関数を走らせる途中のハーネスの例外（コンパイルの失敗や予期しないエラー）も `:errored` になる。`:errored` は変異版が性質や例の検査に失敗したことを示さないので、検出には数えない。検出の判定は「結果が `:killed` である」で自分で行う（`assert-mutation-score` は `:errored` があると失敗するので使わない）。
- 性質の縮小が止まらず、時間切れになる変異版があった。性質側も `:errored` で現れることがあり、これも検出には数えない。
- `compile` の警告のうち、消してよいのは `style-warning` だけである。すべて消すと、コンパイルの失敗 (`failure-p`) が分からなくなる。
- 実測は `CL_WEAVE_PROPERTY_SEED` を未設定にして、`*property-seed*` を束縛して行った。環境変数が設定されていると束縛が効かないので、判定関数を呼ぶ前に未設定にする。seed を 42 にしても、試行数を 10 倍にしても、検出数は変わらなかった。見逃しの原因は試行数の不足ではなく、生成器と検証の範囲である。

次は、実測に使った道具の骨組みである。`nshell/test-unit` を読み込んだ後に読み込む。

```lisp
(defpackage #:mut (:use #:cl) (:export #:read-defun #:define #:mutate-defun #:*mutation*))
(in-package #:mut)
(defvar *mutation* nil "The cl-weave MUTATION being tried.")
;; --script implies --lose-on-corruption: a recursion mutant would otherwise kill the process.
(setf (sb-alien:extern-alien "lose_on_corruption_p" sb-alien:int) 0)
(defun read-defun (file package name)
  (let ((*package* (find-package package)) (*read-eval* nil))
    (with-open-file (in file)
      (loop for form = (read in nil in) until (eq form in)
            when (and (consp form) (eq (first form) 'defun)
                      (string-equal (symbol-name (second form)) name))
              return form))))
(defun define (form package)
  (let ((*package* (find-package package))
        (*error-output* (make-broadcast-stream)) (*standard-output* (make-broadcast-stream)))
    (handler-bind ((style-warning #'muffle-warning))
      (multiple-value-bind (fn warnings-p failure-p) (compile nil `(lambda () ,form))
        (declare (ignore warnings-p))
        (funcall fn)
        failure-p))))
(defun survives-p (oracle)
  ;; Return the oracle's generalized boolean.  Do not catch errors here: an
  ;; ASSERTION-FAILURE (the test's own expect/fail) must reach RUN-MUTATION so
  ;; it records :KILLED (detected), and any other error or timeout must reach
  ;; it so it records :ERRORED (not detected).
  (and (funcall oracle) t))
(defun mutate-defun (form package oracle &key (timeout-ms 10000))
  (unwind-protect
       (cl-weave:run-mutations
        form
        (lambda (mutant mutation)
          (let ((*mutation* mutation))
            (unwind-protect (progn (define mutant package) (survives-p oracle))
              (define form package))))
        :timeout-ms timeout-ms)
    (define form package)))
```

使うときは、`read-defun` でソースファイルから defun を読み、`mutate-defun` に形式・パッケージ・判定関数を渡す。例の判定関数と性質の判定関数でそれぞれ呼び、結果の `(cl-weave::mutation-id (cl-weave::mutation-result-mutation r))` で突き合わせる。判定関数の中から `mut:*mutation*` を読めば、いま試している変異版が分かる。性質の判定関数を呼ぶ前に、`cl-weave:*property-seed*` を固定する。実行は、`AGENTS.md` の隔離環境で `sbcl --script` に渡すスクリプトの中で、`(asdf:load-system "nshell/test-unit")` の後に読み込んで行う。

#### `run-mutations` が使えないとき

変異版が 0 個の関数や、対象が defun 1 つに収まらないときは、故意に故障を入れて示す。

1. 消す予定の例が検出している故障を、ソースに 1 か所入れる (比較の向きを逆にする、境界を 1 ずらす、など)。
2. 性質テストが失敗し、失敗が seed つきで再現することを確かめる。
3. 故障を戻す。入れた故障と、性質テストの失敗のメッセージを PR の記録に書く。

## 各 PR に残す記録

置き換えの PR の本文に、次の項目を書く。seed を固定すると失敗が再現でき、カバレッジが下がらず、消した例の故障を検出できたことを、レビューする人が確かめられる。

```markdown
## 性質テストへの置き換え記録

- 対象ファイル: `t/unit/test-xxx.lisp` (置き換え / 例のまま残す + 理由)
- 置き換えた例の数と、性質の数:
- 回帰の例を固定入力として残したもの:

### seed の再現

- 意図的に壊した箇所:
- 実行したコマンド (`CL_WEAVE_PROPERTY_SEED=<seed>` つき):
- 2 回の実行で同じ失敗になったこと (失敗メッセージの試行番号と縮小後の入力):

### カバレッジ (`coverage-files.json` の `expression-percent`)

| ファイル | 変更前 | 変更後 |
|---|---|---|

### 消した例が検出していた故障

- 方法: `run-mutations` / 故意の故障
- 関数ごとの変異版の数、例が検出した数、性質が検出した数
- 例だけが検出した変異版: なし / 一覧と、固定入力として残した例
- どちらも見逃した変異版: なし / 一覧 (テストの穴として記録)

### 実行したテスト

- `scripts/test-fast.lisp` の結果と、選択したテスト数:
```

`test-fast` の所要時間は、キャッシュ済みで 30 秒以内を目標にする (`AGENTS.md`)。置き換えで時間が大きく増えたときは、試行数を減らすか、`:slow` タグを付けて、PR に理由を書く。

## レーンごとの進め方

各レーンは、置き換え (T) の PR を先にマージし、その後に監査と修正 (B) の PR を出す。参照実装や設計と違う挙動 (差異) のうち直すと判定したものは、先に失敗する性質テストを書いてから直す。

PR の大きさは、このリポジトリで直近に merge した PR の差分行数の中央値を目安にする。超えそうなときは、テストファイル単位で PR を分ける。
