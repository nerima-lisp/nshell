# 参照実装 (設計が書いていない所の基準)

設計が書いていない所は参照実装に合わせます。行編集は fish、展開は bash、S式のインデントは Emacs の Common Lisp インデントを基準にします。この文書はどの領域で何を基準にし、どう確かめ、どこでは基準を使ってはいけないかを一覧にします。設計が決めている所は設計が優先です。

## 全体の規則

- 参照実装に合わせるのは、設計が書いていない所だけです。
- 既存設計の解釈が曖昧なときは、参照実装で決めずに [AGENTS.md](../../../AGENTS.md) 23 行の確認手順に従います。設計に記載がない範囲で参照実装に合わせて決めた規則は、同じ PR で設計文書に足します。
- 参照実装と違う挙動は、直すか残すかを決めて、領域ごとの差異の一覧 (挙動・基準の出典・判定・修正する PR) に載せます。直す項目には先に失敗する性質テストを置きます。S式のインデントは [U8](../ux/U8-next-level.md) の「現状との差異」がその一覧です。
- v0.8 の移行期間中は [L7](L7-diff-and-migration.md) が優先です。bash と違って見える挙動も、L7.2 がそう決めているなら意図的で、差異の一覧にも意図的と書きます。
- 比較した版を結果と一緒に残します。fish は設計が固定した版を使い ([07](../proposal/07-vi-mode.md)「同等であることの確かめ方」、[P3-1](../tasks/P3-editing-and-display.md))、bash は flake.lock の rev が指す bash の版を、Emacs は実行した版を書きます。
- 「基準を使ってはいけない範囲」では、参照実装の結果を正しさの根拠にしません。そこは設計が決めているか、設計が決める領域です。

## 行編集 (fish 4.9.3)

| 項目 | 内容 |
|---|---|
| 基準にする実装 | fish の vi モード。`fish_vi_key_bindings` と共有キー定義を 1 キーずつ突き合わせます ([07](../proposal/07-vi-mode.md))。vi 以外の既定のキー割り当ては [I5](../inventory/I5-line-editor.md) の判定に従います。I5 が残すとしたものは現在の実装を基準にし、I5 が簡素化・削除・追加するとしたものは I5 の記述を基準にします。 |
| どのバージョン | fish 4.9.3。設計がタグで固定している版です (07、[P3-1](../tasks/P3-editing-and-display.md) の 1 項目目)。キー列の表のヘッダに版と SHA を書きます (07)。手元の fish も 4.9.3 でした。 |
| どう確かめるか | tmux の中で実物の fish を動かし、キー列を送って入力欄とカーソルを読みます。`tmux new-session -d -s fish-ref "env HOME=$tmp XDG_CONFIG_HOME=$tmp/config fish -i"`、`tmux send-keys -t fish-ref 'echo hi' C-b`、`tmux capture-pane -p -t fish-ref`、`tmux display-message -p -t fish-ref '#{cursor_x},#{cursor_y}'` の形です。入力欄は `tmux capture-pane` で読み、カーソルは `tmux display-message` で取ります。座標はペイン内の x, y で、左上を 0 とします。vi モードにするときは、先に `set -g fish_key_bindings fish_vi_key_bindings` と `set -g fish_escape_delay_ms 30` を送ります。結果を「キー列 → 入力欄とカーソル」の表にして `t/unit/data/` に置き、reducer の単体テストと CI の照合ジョブで使います (07)。全角と結合文字も同じ手順で確かめます。 |
| nshell の設計が決めている範囲 | 07 の表の全行 (モードと切り替え・移動・編集・テキストオブジェクト・visual・クリップボード・insert の共有キー・表示と設定・fish に合わせる細部・nshell 独自で残すもの)。[P3-1](../tasks/P3-editing-and-display.md) の項目 (Esc の待ち時間 30ms・語の区切り・Ctrl-N・`"*p`)。[I5](../inventory/I5-line-editor.md) の既定のキー割り当て (Tab/Shift-Tab の補完候補の巡回、Ctrl-F/Alt-F の自動提案の受け入れ)。[U1](../ux/U1-typing.md) の表示 (補完メニューの形と「Tab 次へ・Shift-Tab 前へ・Enter 決定」・危険度の印・transient prompt)。[U9](../ux/U9-rich-ui.md) の Alt-↑↓。 |
| 決めていない範囲 | 07 の表にないキー。Emacs 系キーの一覧 (I5 は個別の操作の扱いを決めるが、キー列の表はない) と、hybrid でどのモードにどのキーを足すか (07 は fish の hybrid 相当を追加とするだけ)。補完メニューの操作のうち、ページ送り・絞り込み・開閉の操作。候補の巡回 (Tab/Shift-Tab) と自動提案の受け入れ (Ctrl-F/Alt-F) は I5 が決めているので、ここには含めません。 |
| 基準を使ってはいけない範囲 | S式対応 (自動ペアは文字列の中と bare-line で無効、インデントは Emacs と U8 の規則。[P3-6](../tasks/P3-editing-and-display.md)、[U8](../ux/U8-next-level.md))。安全判定の表示 ([U1](../ux/U1-typing.md)「実行前の危険度」、[P3-7](../tasks/P3-editing-and-display.md))。AI 提案のパネルとキー ([U3](../ux/U3-ai-proposals.md))。あいまい履歴検索 ([U8](../ux/U8-next-level.md)「あいまい履歴検索」)。補完の DCG ([P3-2](../tasks/P3-editing-and-display.md))。transient prompt とリッチ UI ([U9](../ux/U9-rich-ui.md))。Nix とプロジェクト設定 ([P5-5](../tasks/P5-daily-use.md))。I5 が現状のまま残すとした複数行入力・bracketed paste・S式の移動と削除は、現状が正で fish ではありません。 |

## 展開 (bash)

| 項目 | 内容 |
|---|---|
| 基準にする実装 | bash (nixpkgs のもの)。POSIX と同じと言っている展開を bash と比べます ([08](../proposal/08-robustness.md)「テストの組み立て」、[P5-3](../tasks/P5-daily-use.md) の差分テスト)。比べる対象は [I3](../inventory/I3-expansion.md) で残すと決めた POSIX 系と、`~`・brace のように bash と同じ意味にした展開です。 |
| どのバージョン | 設計は「nixpkgs のもの」とだけ決めています (08、P5-3)。このリポジトリの flake.lock は nixpkgs を rev `c043004d1c6985732bcc1cbc5a9c9aecbbb4e0f0` に固定しているので、その rev の bash を `nix shell github:NixOS/nixpkgs/c043004d1c6985732bcc1cbc5a9c9aecbbb4e0f0#bash` で用意し、結果に bash の版を添えます (この文書では実行していません)。手元で確かめたのは GNU bash 5.3.20 ですが、この rev の bash と同じかは未確認です。macOS の `/bin/bash` は 3.2.57 なので基準にしません。 |
| どう確かめるか | 同じ入力を両方に流して、終了状態と標準出力を比べます。`bash -c 'echo {a,b}c'` と `./result/bin/nshell --command '(echo {a,b}c)'` の形です (bash は `ac bc` を返します。nshell 側はビルドした実物が要るので、この文書ではコマンドの形だけを書きます)。まとめて流すときは、リポジトリのルートで [conformance/run_probes.py](../conformance/run_probes.py) に `NSHELL_BIN="$PWD/result/bin/nshell" python3 docs/design/conformance/run_probes.py cases.json out.json` のように通し、L7.1 の期待値と突き合わせます。run_probes.py は一時ディレクトリで子を起動するので、`NSHELL_BIN` は絶対パスで渡します。スクリプトが記録するのは nshell 側の終了コード・標準出力・標準エラーです。nixpkgs の bash を明示するときは `nix run github:NixOS/nixpkgs/c043004d1c6985732bcc1cbc5a9c9aecbbb4e0f0#bash -- -c '…'` の形を使います (この文書では実行していません)。 |
| nshell の設計が決めている範囲 | [L1](L1-lexical.md) 1.2 と 1.4 (語頭と語中で意味が変わる文字)、[L3](L3-command-forms.md) 3.1 (引数の書き方と渡る引数)・3.3 (展開の順序と glob)・3.4 (リダイレクト)、[L5](L5-bare-line.md) 5.2 (置換)、[L7](L7-diff-and-migration.md) 7.1 と 7.2 (差分と移行)、[I3](../inventory/I3-expansion.md) の各表 (残す・簡素化の判定)。[L6](L6-execution-and-errors.md) 6.1 が `$argv` をスクリプトの引数と決め、[I3](../inventory/I3-expansion.md) の `$argv / $argv[N] / 範囲` の行が fish 形式と決めています。添字の意味 (1 始まり、負数は末尾から) は [L3](L3-command-forms.md) 3.1 の `$xs[2] $xs[-1] $xs[2..3]` の行と同じです。bash は基準にしません。 |
| 決めていない範囲 | I3 が残すか簡素化すると決めた項目と、L1 の文字の扱いのうち、L3 が意味を書いていないものです。`${VAR:-x}` `${VAR:=x}` `${VAR:?}` `${VAR:+}` の既定値系、`${#VAR}` `${VAR#pat}` `${VAR%pat}` `${VAR/a/b}` の長さ・除去・置換、`~user`、brace の端の場合 (空の選択肢・入れ子・引用した `{`)、単語分割の細部 (区切り文字・空の欄)、引用したリストの連結。算術展開 `$((…))` は、引用していない bare-line の語と `$(…)` の中の bare-line ([L5](L5-bare-line.md) 5.2) を対象にし、語ごとに L3.3 の変数の段と同じ位置で評価します。L3.3 は算術展開に触れていないので、この段の割り当ては本章の指定です。履歴展開は bare-line を語に分ける前の段で行い、対象は I3 が残す `!!` と `!$` だけです。`'…'` の中は L1 1.4 が展開しないと決めているので、どちらも対象外です。S式の文字列 (`(…)` の中の `"…"`) は L1 1.2 と 1.3 が文字列を展開しないと決めているので対象外です。一覧の項目の意味は設計が書いていないので、bash に合わせます。ただし、二重引用符の中に直接書いた `$((…))` と履歴展開、`$((…))` の中の履歴展開を扱うかは設計が決めます。履歴展開は残す `!!` と `!$` の意味だけを対象にし、ほかの形を残さないことは「基準を使ってはいけない範囲」に書きます。 |
| 基準を使ってはいけない範囲 | 設計が bash 互換を捨てた所です。bare-line の制御構文の拒否 ([L5.3](L5-bare-line.md))、here-doc の拒否 ([L3.4](L3-command-forms.md)・[L5.3](L5-bare-line.md))、`!` と `and`・`or`・`break`・`continue` の拒否 (L5.3)、`-c` を `/bin/sh` に任せること ([05](../proposal/05-roadmap-and-decisions.md) の決定表、[AGENTS.md](../../../AGENTS.md)「Things that are easy to get wrong」)、リスト値の要素ごとの引数と fish 形式の添字 (`$argv` の `[N]` と範囲を含む。[L0](L0-overview.md) D8、[L3.1](L3-command-forms.md)、[I3](../inventory/I3-expansion.md)。bash と違うので基準にしない)、`( … )` と `,expr` ([L1](L1-lexical.md) 1.2、[L3.1](L3-command-forms.md))、glob の不一致を E_NO_MATCH にすること (v0.8 は警告、v0.9.0。[L3.3](L3-command-forms.md))、`:kw` をそのまま渡すこと (L3.1)、語の途中の `,` と `\|` ([L1](L1-lexical.md) 1.2、[L7](L7-diff-and-migration.md))、alias と abbr の扱い ([I3](../inventory/I3-expansion.md))、履歴展開の簡素化 (I3)、math ビルトインの削除と `$((…))` の維持 (I3)。 |

## printf のエスケープと生バイト (bash)

| 項目 | 内容 |
|---|---|
| 基準にする実装 | bash の `printf` ビルトイン。`printf '\377'` は 1 バイト 0xff を出し、`printf '\101'` は `A` を出します。 |
| どのバージョン | 手元の bash 5.3.20 と、macOS の `/bin/sh` (bash 3.2.57 の POSIX モード) で同じ結果でした。flake.lock の rev の bash とは未照合です。 |
| どう確かめるか | `bash -c "printf '<形式>'" \| od -An -tx1` と、`%b` の引数で同じ入力を比べます。nshell 側は `t/unit/test-builtins-core.lisp` の「printf-emits-octal-escapes-as-single-octets」が出力をオクテット列に直して比べ、`t/e2e/test-smoke-script.lisp` の「e2e-printf-octal-escapes-real-run」が起動した nshell の stdout をバイトで比べます。 |
| nshell の規則 | 書式文字列では `\NNN` を 8 進 1〜3 桁として読みます。`%b` の引数では `\0NNN` (0 のあとに 0〜3 桁) と `\NNN` (1〜3 桁) を読みます。値は 256 で折り返し、`\400` は NUL です。128 以上の値は 1 オクテットで、UTF-8 として正しく並ぶときだけ文字になります (`\303\251` は `é`、`\377` は 0xff の 1 バイト)。 |
| 動作の変更 | 書式文字列の `\0101` は、以前は `A` でしたが、bash と同じく `\010` (BS) と `1` になります。`%b` の `\0101` は `A` のままです。 |
| 生バイトの表現 | 文字列は文字の列なので、UTF-8 として正しくないオクテットを U+DC80〜U+DCFF の孤立サロゲート (生バイト文字) で運びます。隣り合う生バイト文字が正しい UTF-8 になるときは元の文字に戻します (`nshell.util:normalize-raw-bytes`)。書き出すときは、オクテットを受け付けるストリーム (`*standard-output*` のような synonym stream をたどった先の fd-stream) へ 1 オクテットで書きます (`nshell.infrastructure.acl:write-string-with-raw-bytes`)。外部コマンドの引数と環境変数、`--json` の `bytes`、保存した出力も同じ 1 オクテットで数えます。 |
| 生バイトを通す所 | stdout、ファイルへのリダイレクト、外部コマンドへのパイプ、外部コマンドの引数と環境変数 (`export` した変数を含む)、`--json` の `bytes` と保存した出力。`--json` の文字列 (`text`、`error.message` など) と、`string match -r` や `regex-replace` の正規表現の入力は、JSON と正規表現エンジンが孤立サロゲートを扱えないので、生バイト文字を U+FFFD に置き換えます (`string match -r` と `regex-replace` が返す文字列では、一致しなかった部分の生バイトを元のまま保ちます)。クラッシュログは U+FFFD に置き換えます。 |
| 残した制限 | 外部コマンドの出力と、パイプで builtin が読む入力は UTF-8 として読みます。正しくないバイトは `nshell error:` を出してバッチ実行を失敗させます (`t/unit/test-machine-full-screen.lisp` の「child output copy failures」が外部コマンドについて確かめている挙動です)。したがって `printf '\377' \| read x` と `y=$(printf '\377' \| cat)` は失敗します。これは本変更の前から同じで、生バイトを builtin のパイプ入力や外部コマンドの出力から受ける設計は、まだ決めていません。`$(printf …)` のように builtin だけで作った生バイトは失敗せず、変数に入れても `string length` で 1 文字と数えられ、外部コマンドの引数と環境変数に渡せます。`\xHH` (POSIX ではなく bash の拡張)、未知のエスケープがバックスラッシュを落とすこと、`%q` は、この変更の前から同じで、実装していません。`\c` は書式文字列と `%b` の引数のどちらでも、そこで出力を止めます。[I4](../inventory/I4-builtins.md) は `printf` を `%s %d %f %x` と `\n \t` 程度に簡素化すると決めていて、その簡素化は未実施です。実施するときはこの節の規則の扱いも決めます。 |
| 決めていない範囲 | 変換指定 (`%d` `%f` など) の細部と、`\u` `\U` のエスケープです。 |

## S式のインデント (Emacs)

| 項目 | 内容 |
|---|---|
| 基準にする実装 | Emacs の Common Lisp インデント (`common-lisp-indent-function`、cl-indent.el)。本体を持つ形式は原則として本体を 2 字下げ、関数呼び出しの引数は 1 つ目の引数の列に揃えます。規則表は [U8](../ux/U8-next-level.md)「S式のインデントの基準」にあります。 |
| どのバージョン | 設計の固定はありません。手元で確かめたのは GNU Emacs 31.1.90 です。利用者の init を読まない `emacs --batch -Q` で確かめます。 |
| どう確かめるか | `emacs --batch -Q --eval '…'` で、U8 の表の各行の形をインデントした結果と表を比べます (コマンドは U8 の「確かめた方法」にあります)。nshell 側は reducer の単体テストで、`(defun foo (x)` のあと Enter を送った `input-state` の行が同じ桁になることを見ます (端末は要りません)。ソースのテストは `nix develop -c env … sbcl --script scripts/test-fast.lisp`、ビルドした実物は `./result/bin/nshell` にキー列を送る形です (どちらもこの文書では実行していません)。 |
| nshell の設計が決めている範囲 | [U8](../ux/U8-next-level.md)「S式のインデントの基準」の規則表 (形式ごとの本体と引数の桁、`defcmd` と `with-env` の扱い、タブを 8 桁と数えること、閉じ括弧だけの行を開き括弧の列に置くこと)。[L1](L1-lexical.md) の読み方 (S式と bare-line の判定、文字列とコメント)。 |
| 決めていない範囲 | リーダマクロ (`#'` `#\` `#(`)。文字列・`\|...\|`・ブロックコメントの継続行の桁。bare-line の継続行の桁 ([L1](L1-lexical.md) 1.1 は行末の `\` で続くとだけ決めています)。 |
| 基準を使ってはいけない範囲 | bare-line の継続行 ([L1](L1-lexical.md) 1.1、[L5](L5-bare-line.md)) と here-doc 本文 ([L3.4](L3-command-forms.md)・[L5.3](L5-bare-line.md) が here-doc 自体を拒否するので、基準を当てる対象がありません)。補完と表示の見た目 ([P3-2](../tasks/P3-editing-and-display.md)、[U9](../ux/U9-rich-ui.md))。nshell 固有形式を Emacs の名前の判定に任せること。`defcmd` と `with-env` は U8 が defun 相当・let 相当と明記しているので、Emacs の `def`・`with-` 接頭辞の判定は根拠にしません。 |

## 手元の確認

| 対象 | 実行したコマンド | 結果 |
|---|---|---|
| fish | `command -v fish`、`fish --version` | PATH 上にあり、`fish, version 4.9.3`。設計が固定する 4.9.3 と一致します。 |
| bash | `command -v bash`、`bash --version` | `/run/current-system/sw/bin/bash`、`GNU bash, version 5.3.20(1)-release (aarch64-apple-darwin25.6.0)`。 |
| macOS の bash | `/bin/bash --version` | `GNU bash, version 3.2.57(1)-release (arm64-apple-darwin25)`。古いので基準にしません。 |
| tmux | `tmux -V` | `tmux 3.8`。 |
| Emacs | `emacs --version` | `GNU Emacs 31.1.90`。 |

fish・bash・tmux・Emacs はどれも入っていて、上の版でした。nix は実行していません。入っていない環境では `nix run nixpkgs#fish` で fish を用意し、`fish --version` が 4.9.3 か確かめます。bash は flake.lock の rev のものを `nix shell github:NixOS/nixpkgs/c043004d1c6985732bcc1cbc5a9c9aecbbb4e0f0#bash` で用意し、`bash --version` で版を確かめてから使います。手元の bash がこの rev の bash と同じかは未確認です。

版の確認に加えて、手元の bash 5.3.20 で `bash -c 'echo {a,b}c'` が `ac bc` を返すことと、Emacs のインデントのコマンドが `(let ((a 1))` の次行を 2 桁にすることは実行して確かめました。U8 の表の各行の Emacs の値も実行して測っています。nshell 側の値はコードから求めたもので、実行しての比較はまだです。キー列の照合と nshell との差分テストもまだ回していません。
