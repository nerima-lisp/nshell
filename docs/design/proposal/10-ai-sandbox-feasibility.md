# AI 実行の隔離の実現性 — macOS の Seatbelt と Linux の bubblewrap

AI が外部コマンドを実行するとき、nshell は書き込める範囲とネットワークを制限します (FR-002)。この章ではこれを隔離 (サンドボックス) と呼びます。以下はその隔離を OS の機能で実現できるかを確かめた記録で、PA-1 に渡す設計の入力でもあります。

macOS では Seatbelt (`/usr/bin/sandbox-exec`) を実機で動かしました。作業ディレクトリの外への書き込み、`.git` への書き込み、ネットワーク接続は拒否でき、子プロセスにも継承されます。Linux は一次資料と取得したパッケージだけで判断しました。ただし macOS の実測では、既存の fd の入出力はパスを再検査せず、親がすでに開いた fd と既存のハードリンクで隔離を迂回できます (実機)。この 2 点が PA-1 の実装の形を決めます。

## この章の範囲と用語

この章で使う番号を先に定義します。

- **FR-002**: AI 実行の隔離。書き込み範囲、`.git`・`.jj` の読み取り専用、ネットワーク既定なし、隔離を使えないときは承認制。
- **FR-004**: ACP ホスト。エージェント本体も書き込み範囲を制限する。
- **FR-010**: production ready の判定に足す、隔離の受け入れテスト 3 本 (範囲外への書き込み、`.git` への書き込み、ネットワーク)。
- **D-12**: nshell がプロファイルと引数を直接組む (Node に依存しない)。
- **D-13**: 隔離した AI コマンドは既定で外部への通信 (TCP/UDP と DNS) なし。承認した 1 回だけ許す。
- **D-16**: 人が Enter で実行した `?` の提案は隔離しない。
- **D-17**: `.git`・`.jj` は読み取り専用。
- **O-02**: macOS 26 の `sandbox-exec` と CI の Ubuntu の bubblewrap が使えるか。
- **PA-S0**: この試作。
- **PA-1**: 隔離の実装。

同じ FR 番号が `docs/notes/ai-native-requirements.md` にもありますが、あちらは 2026-09-07 の別の要件 (提案の受け取り、失敗の説明、PTY 出力) を指します。この章の番号は AI native 化の計画 (2026-11-29) のものです。

対象は、nshell が AI のために起動する外部コマンド (agent の各ステップ、MCP、`--serve`、ACP の `terminal/create` で受けたものを含む) です。人が打ったコマンドと、`?` の提案を人が Enter で実行したものは隔離しません (D-16)。

記述には次の印を付けます。

- **実機**: この Mac (macOS 26.6.2) で実行して観測した。
- **資料**: 一次資料 (README、man、Ubuntu のリリースノート、パッケージの中身、runner-images) にその記述がある、または取得したパッケージの中で確認した。
- **推論**: 上の 2 つから導いたが、その結論自体の観測も記述もない。
- **未確認**: 実行も一次資料の確認もできていない。

一次資料ではない公開文書 (issue のコメント、ベンダーのドキュメント) に記述があるものは「報告」と書きます。

Linux の項目には実機の印を付けません。この Mac に `bwrap` はなく (`which bwrap` が空)、GitHub Actions の runner でも実行していません。

## 結論

- macOS では `sandbox-exec` のプロファイルで、Linux では `bwrap` の引数で、書き込みと通信を制限できます (macOS は実機、Linux は資料と推論で、実行は未確認)。採用するのは、外部コマンドの exec 直前に `/usr/bin/sandbox-exec -f <profile>` を挟む方式と、`bwrap` の引数を組み立てる方式です。どちらもポリシーから文字列とリストを返す純関数が作ります (D-12)。
- D-13 は、nshell が起動するコマンド (ACP の `terminal/create` で受けたものを含む) に適用します。既定で外部への TCP/UDP と DNS を拒否し、承認した 1 回だけ許します。既定の拒否は実機で確かめました (結果は「macOS: Seatbelt の実測」の表)。ACP 本体はモデル API と認証先に通信する必要があるため、別の要件にします (FR-004 の追加要件)。
- D-17 は条件付きです。`.git` への書き込みは拒否できます (実機) が、試した方式 (Seatbelt のパス基準の `file-write*` deny) では、既存のハードリンク経由の書き込みを塞げません (実機)。保護が成立するのは、書き込みを許す範囲の内側に、保護対象と同じ inode を指すハードリンクが既に存在しない場合です。nshell は `.git`・`.jj` 側の `st_nlink` と、書き込みを許す範囲の走査でこれを検出します。見つけたら自動実行を止めて承認制にし、理由を `ai status` と doctor に出します。Linux の `--ro-bind` が inode 共有のハードリンクにどう効くかは未測定です (未確認)。承認したときに制限を外すのは、`:allow-network-p` と同じくプロファイルを差し替えて行います。
- O-02 の macOS 部分はこの章で閉じます。Linux の CI 受け入れは PA-1 の最初の PR で閉じます。
- 残るリスクは 5 つです。`sandbox-exec` が非推奨であること、親が開いた fd が検査されないこと、既存のハードリンクが `.git`・`.jj` の保護を迂回できること (自動実行は `st_nlink` の検査で止める。承認した実行には残る)、リダイレクトをすべての経路で子が開く実装に変える必要があること、ACP 本体の通信先を強制する方法が未確認であること。

## 確かめた環境

| 項目 | 内容 | 印 |
|---|---|---|
| macOS | 26.6.2 (25G83)、arm64、Darwin 25.6.0 | 実機 |
| `/usr/bin/sandbox-exec` | 存在し、実行できる。パーミッションは `-rwxr-xr-x`、所有者は `root:wheel`、102368 バイト | 実機 |
| `sandbox-exec` の位置づけ | man に `(DEPRECATED)` と App Sandbox への移行の記述 | 資料 |
| `bwrap` | なし (`which bwrap` が空) | 実機 |
| Ubuntu 24.04 の `bubblewrap` | 0.9.0-1ubuntu0.3。`/usr/bin/bwrap` は `-rwxr-xr-x` (setuid でない) | 資料 |
| Ubuntu 26.04 の `bubblewrap` | 0.11.1-1ubuntu0.3。`/usr/bin/bwrap` は `-rwxr-xr-x` (setuid でない) | 資料 |
| Ubuntu 24.04 / 26.04 (実行) | 未実行 | 未確認 |
| GitHub Actions の runner (実行) | 未実行 | 未確認 |
| 実験日 | 2026-12-01 (Asia/Tokyo) | 実機 |

## macOS: Seatbelt の実測

### プロファイルの形

SBPL のプロファイルは `(version 1)` で始まり、規則を並べます。`(allow default)` のあとに `(deny file-write*)` を置くと、読み取りはそのままで書き込みだけを止められます (実機)。規則は後勝ちです (実機)。`.git` の deny は allow より後に置かなければならず、逆順にすると保護が消えます (実機)。

パスの扱いには 2 つの性質があります (実機)。Seatbelt はアクセスされたパスを実パスに正規化してから判定しますが、プロファイルに書いたパスは正規化しません。`/tmp` は `/private/tmp` への symlink なので、プロファイルに `/tmp/...` と書いた許可は `/private/tmp/...` へのアクセスに一致しません。エラーは出ず、単に許可されません。次に載せるプロファイルのうち、パスを含む ww・wn・secret は realpath を通した `/private/tmp/...` 表記です。

実測では、パスと真偽値からこの文字列を組み立てる小さな関数を作り、生成したプロファイルを `sandbox-exec -f` に渡して、下の表と同じ結果になることを確かめました (実機)。Lisp でも同じ形の純関数にできます。

**ro.sb** (読み取り専用)

```
(version 1)
(allow default)
(deny file-write*)
```

**ro2.sb** (ro に `/dev/null` と `/dev/tty` の書き込みを足したもの)

```
(version 1)
(allow default)
(deny file-write*)
(allow file-write* (literal "/dev/null") (literal "/dev/tty"))
```

**ww.sb** (作業ディレクトリ `ws` と一時ディレクトリ `tmp` だけ書き込み可。`.git` と `.jj` は読み取り専用。パスは realpath 済み)

```
(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath "/private/tmp/pas0-sandbox/seatbelt/ws") (subpath "/private/tmp/pas0-sandbox/seatbelt/tmp") (literal "/dev/null") (literal "/dev/tty"))
(deny file-write* (subpath "/private/tmp/pas0-sandbox/seatbelt/ws/.git"))
(deny file-write* (subpath "/private/tmp/pas0-sandbox/seatbelt/ws/.jj"))
```

**wn.sb** (ww にネットワーク禁止を足したもの)

```
(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath "/private/tmp/pas0-sandbox/seatbelt/ws") (subpath "/private/tmp/pas0-sandbox/seatbelt/tmp") (literal "/dev/null") (literal "/dev/tty"))
(deny file-write* (subpath "/private/tmp/pas0-sandbox/seatbelt/ws/.git"))
(deny file-write* (subpath "/private/tmp/pas0-sandbox/seatbelt/ws/.jj"))
(deny network*)
```

**secret.sb** (読み取りだけを禁止する)

```
(version 1)
(allow default)
(deny file-read* (subpath "/private/tmp/pas0-sandbox/seatbelt/secret"))
```

### 実測の結果

次の表はすべて macOS 実機の結果です。各行は括弧に書いたプロファイルで測りました。wn は ww に `(deny network*)` を足したものなので、ファイル操作の列は ww と同じになります。`/dev/fd/1` を許可したプロファイルは ro に `(allow file-write* (literal "/dev/null") (literal "/dev/fd/1"))` を足したものを使いました。

| 操作 | 結果 | 終了コード・メッセージ |
|---|---|---|
| 範囲外への書き込み (ww) | 不可 | 1 · `Operation not permitted` |
| 作業ディレクトリ内への書き込み (ww) | 可 | 0 |
| `.git`・`.jj` への書き込み (ww) | 不可 | 1 · `Operation not permitted` |
| 削除 (ww)・chmod (ro) | 削除は ww で範囲内だけ可、範囲外は不可。chmod は ro で不可 (ww での扱いは未試験) | 0 · 1 · `Operation not permitted` |
| 読み取り (ro) | 可 | 0 |
| 読み取り禁止パス (secret) | 不可 | 1 · `Operation not permitted` (`test -e` はメッセージなしで偽) |
| ローカル TCP (wn) | 不可 | 7 · `curl: (7) Failed to connect` |
| 外部 HTTPS と DNS (wn) | 不可 | 6 · `curl: (6) Could not resolve host` |
| bind・listen (wn) | 不可 (起動しない) | `PermissionError: [Errno 1] Operation not permitted` |
| AF_UNIX (wn) | 不可 | 1 · bind で EPERM |
| 子プロセス (ro / wn / secret) | 不可 (親と同じ結果) | ro・secret は 1 · `Operation not permitted`、wn は 7 · `curl: (7)` |
| 孫プロセス (ww) | 不可 | 1 · `Operation not permitted` |
| 子からの `sandbox-exec` 再実行 (ww) | 不可 | 71 · `sandbox_apply: Operation not permitted` |
| 親が開いた fd への書き込み (ro) | 可 (迂回) | 0 · 範囲外のファイルに内容が入る |
| 外を指す symlink 経由の書き込み (ww) | 不可 | 1 · `Operation not permitted` |
| 既存ハードリンク経由の書き込み (ww) | 可 (迂回) | 0 · `.git/config` にも追記できる |
| `/dev/null` (ro / ro2) | ro は不可、ro2 は可 | 1 · 0 |
| `/dev/stdout` (ro / ro2 / `/dev/fd/1` 許可) | 不可 · 不可 · 可 | 1 · 1 · 0 · `Operation not permitted` |
| `exit 7` の伝播 (ro2) | 可 | 7 · SIGTERM は 143 |
| プロファイルの文法エラー | 子は起動しない | 65 · `sandbox-exec: syntax error: expecting ')'` |

各操作は行に書いたプロファイルでだけ測っています。ほかのプロファイルとの組合せと、ro の下のネットワークは未試験です。`exec` による置き換えでの継承は「分かったこと」の「継承」で扱います。「親が開いた fd への書き込み」と「既存ハードリンク経由の書き込み」は、隔離の外で用意した fd とリンクを使う迂回で、プロファイルだけでは防げません。

### 分かったこと

- 継承: 隔離は子・孫プロセスに継承され、`exec` で別のバイナリに置き換えても続きます (実機)。すでに隔離されたプロセスには再適用できず、緩めることも厳しくすることもできません (実機)。
- 規則順: 同じパスへの allow と deny は後勝ちです (実機)。
- realpath: `/tmp` 表記のプロファイルは一致せず、`/private/tmp` 表記は一致します (実機)。`..` を含むアクセスは正規化されて範囲の外に出るため拒否され、`.` は範囲内として通ります (実機)。
- 親 fd: 親が開いた fd の入出力では、パスを再検査しません (実機)。これに対し削除はパスを見て判定し、ww で範囲外だけが拒否されます (実機)。chmod は ro で拒否されました (実機) が、ww での扱いは未試験です。
- ハードリンク: 範囲の外のファイルへの既存のハードリンク経由の書き込みは成功し、`.git/config` へのハードリンクを置けば `.git` の deny も迂回できます (実機)。新しくハードリンクを作る操作は拒否されます (実機)。外を指す symlink 経由の書き込みは実パスで判定されて拒否されます (実機)。
- ネットワーク: `deny network*` の下ではローカルへの TCP 接続は `curl` の終了コード 7、外部は DNS の解決で 6、Python は `PermissionError` (errno 1)、bind は EPERM になります (実機)。AF_UNIX も止まり、`(allow network-bind (local unix-socket))` と `(allow network-outbound (local unix-socket))` を足すと通ります (実機)。Linux の `--unshare-net` は lo を残すので、loopback の期待値は macOS と違います (「Linux: bubblewrap と CI」)。
- 読み取り拒否: `deny file-read*` は内容・一覧・stat・find を止めます。`echo >` と追記は通りますが、`touch` と `cp` は EPERM で失敗します (実機。原因は未確認)。したがって `deny file-read*` は読み取り専用の保証にはなりません。
- デバイス: `(deny file-write*)` だけでは `> /dev/null` が EPERM になるため、`/dev/null` は明示的に許可します (実機)。`/dev/stdout` は `/dev/fd/1` として検査され、`/dev/null` の許可では通りません (実機)。`/dev/fd/1` を許可すると、stdout の実際の出力先が範囲の外のファイルでも書けます (実機)。
- エスケープ: パス中の `\` は `\\` に、`"` は `\"` にします (実機)。未知のエスケープではバックスラッシュが落ちます (実機)。
- 規模: `subpath` が 3,000 個なら `-f` で 2.66 秒、5,000 個で 8.28 秒、10,000 個では `profile compilation failed` になります (実機。秒は実測の生の値で、丸めていません)。`-p` はプロファイルを引数で渡すので、パスが増えると `ARG_MAX` (この環境で 1,048,576 バイト) に当たります (実機)。通常のポリシーは数個なので、この測定は上限の話です。通常時の増加は「起動」の項の範囲です。
- 起動: `sandbox-exec` を挟むと起動あたり数 ms から 10 ms 程度が増えます (実機。負荷平均 25 前後の測定)。
- 終了コード: 子の終了コードはそのまま返ります (`exit 7` は 7、SIGTERM は 143)。65 はプロファイルの読み込み・文法・コンパイルの失敗、71 は exec と sandbox の適用の失敗で、どちらも `sandbox-exec` 自身の失敗です (実機)。

### nshell の実装に効く制約

ここに挙げる制約は `sandbox-exec` に固有のものを除いて macOS と Linux の両方に掛かります。

- 親が開いた fd は検査されないので、nshell が親でリダイレクトを開く実装では隔離を迂回できます。入力側は、シェルラッパーを使わない経路では親が `open` して子に渡します (`src/application/execute-pipeline-stage-external.lisp:52-60` の `%external-process-input-stream`、呼び出しは同 125-126 行)。`<` を含むパイプラインの経路も親が `open` します (`src/infrastructure/acl/syscall-pipeline-streams.lisp:80-129` の `%pipeline-stage-streams`、`open` は 92-94 行)。fd の複製を含むリダイレクトは、既存の sh ラッパーが子で開きます (`src/application/execute-pipeline-stage-external.lisp:41-50` と `90-119`)。PTY の起動は別の経路です (`src/infrastructure/acl/pty-spawn.lisp:267-276`)。出力側は、外部プロセスの完了後に親が開いて書きます (`src/application/execute-pipeline-stage-external-output.lisp:3-8`。待機後の呼び出しは `src/application/execute-pipeline-stage-external-wait.lisp:73-96`)。そのためリダイレクトは、隔離が有効になった後に子で開く必要があります。
- builtin と Lisp フォームは nshell のプロセス内で動くので、Seatbelt の外側です。隔離が及ぶのは外部コマンドだけです。
- `sandbox-exec` は非推奨です。man は `sandbox-exec -- execute within a sandbox (DEPRECATED)` と書き、アプリを隔離するなら App Sandbox に移るよう案内しています (資料)。それでも macOS 26.6.2 では動作し、実行時の警告は出ません (実機)。
- 65 と 71 は `sandbox-exec` 自身の失敗を表しますが、子も同じ値で終われます。そのため終了コードだけでは区別できません。nshell は最初の実行の前にプロファイルを 1 回通して文法とコンパイルを確かめます。実行時に 65 か 71 が返ったときは、stderr の `sandbox-exec:` 接頭辞か、sandbox の適用後に目印を書くラッパーで子の終了と区別します。区別できないときは隔離なしで再実行しません。プロファイルを変えたときは検証をやり直します。

## Linux: bubblewrap と CI

### bwrap の前提

bubblewrap は新しい mount namespace を作り、その中で `/` をホストから見えない tmpfs に置きます。何をどう見せるかは引数で決まります。

> "bubblewrap is not a complete, ready-made sandbox with a specific security policy."
>
> 出典: [containers/bubblewrap の README](https://github.com/containers/bubblewrap) (読了 2026-12-01)

- setuid ビルドは 0.12.0 で削除されました (資料)。そのため root 以外では user namespace が必要です。

> "the user namespace is required if bwrap is not run as root"
>
> 出典: [bwrap(1)](https://manpages.debian.org/testing/bubblewrap/bwrap.1.en.html) (読了 2026-12-01)

- Ubuntu 24.04 の `bubblewrap` は 0.9.0-1ubuntu0.3、26.04 は 0.11.1-1ubuntu0.3 で、どちらも取得した deb の `/usr/bin/bwrap` は `-rwxr-xr-x`、つまり setuid ではありません (資料)。24.04 の bubblewrap パッケージは AppArmor のプロファイルを同梱していません (資料)。
- 使う引数は `--ro-bind` (読み取り専用の bind)、`--bind` (読み書きの bind)、`--dev`、`--proc`、`--tmpfs`、`--unshare-user` などの `--unshare-*`、`--die-with-parent`、`--new-session`、`--cap-drop` です (資料)。`--new-session` は `TIOCSTI` による範囲外のコマンド実行を防ぐために必要です (資料)。
- `--unshare-all` は `--unshare-user-try` を含みます (資料)。user namespace を作れない環境でも bwrap がそのまま起動してしまうため (推論)、user namespace を必須にする用途では `--unshare-user` を明示します。

### Ubuntu 24.04 の user namespace 制限

Ubuntu 24.04 は特権のない user namespace の使い方を AppArmor で制限します。

> "In combination with the `apparmor` package, the Ubuntu kernel now restricts the use of unprivileged user namespaces."
>
> 出典: [Ubuntu 24.04 LTS のリリースノート](https://discourse.ubuntu.com/t/ubuntu-24-04-lts-noble-numbat-release-notes/39890) (読了 2026-12-01)

- 既定のプロファイルは user namespace の作成そのものは許し、その中の capability の使用を拒否します (資料)。bwrap は userns を作れても、mount と `/proc` の再マウントに必要な権限を失います (推論)。
- この制限に当たったときの症状として、Claude Code の公式ドキュメントは `bwrap: setting up uid map: Permission denied` と `bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted` の 2 つを挙げています (報告)。24.04 の `kernel.apparmor_restrict_unprivileged_userns` の既定値は 1 とされています (推論) が、runner 上の実値は未確認です。
- 回避は 3 案です。1 つ目は `sysctl -w kernel.apparmor_restrict_unprivileged_userns=0` で、リリースノートに 1 回の起動だけ解除する手順があります (資料)。システム全体の緩和を失います (資料)。2 つ目は `bwrap-userns-restrict` プロファイルのロードで、Ubuntu はこれを `apparmor-profiles` の extra-profiles に同梱し、既定ではロードしません (資料)。Codex の公式ドキュメントに 24.04 での手順があります (報告)。3 つ目は bwrap を setuid にすることで、手順は README.Debian にありますが、bwrap の脆弱性が root の取得に直結するため採りません (資料)。
- プロファイルは `/usr/bin/bwrap` に attach します (資料)。Nix の `/nix/store/.../bin/bwrap` には効かないので、Nix で bwrap を固定するなら別のプロファイルが要ります (推論)。

### GitHub Actions の ubuntu-latest

- 2026-12-01 時点で、[runner-images の README](https://github.com/actions/runner-images) は x64 の `ubuntu-latest` を Ubuntu 26.04 の行に載せています (資料)。[GitHub 公式ドキュメントの runners の表](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) は 24.04 を指しています (資料)。26.04 への移行は [issue 14748](https://github.com/actions/runner-images/issues/14748) で告知されていますが、告知は予定を示すだけで、実際のジョブがどちらのイメージで動くかは未確認です。
- 24.04 イメージの kernel は README に 7.0.0-1020-azure とあります (資料)。bwrap のプリインストールは未確認です。README の apt 一覧に `bubblewrap` はありませんが、その一覧は依存パッケージを網羅しません。
- Linux の runner はパスワードなしの `sudo` で動く VM です (資料)。ジョブの中で `sysctl` を変更できると書いた公式の記述は見つかりませんでした (未確認)。runner-images の [issue 10443](https://github.com/actions/runner-images/issues/10443) には `sudo sysctl -w` を回避策として載せたコメントがありますが、公式見解ではありません (報告)。
- 26.04 の `apparmor` パッケージは `bwrap-userns-restrict` を `/etc/apparmor.d` に同梱します (資料)。26.04 では bwrap の子プロセスを `unpriv_bwrap` に移して capability を落とすため、capability に依存する処理が失敗するという報告があります ([issue 14748 のコメント](https://github.com/actions/runner-images/issues/14748)、報告)。26.04 では `sysctl` を変えても、ロード済みのプロファイルによる拒否が続いたという報告があります (報告)。

### CI での受け入れ手順（PA-1 への案）

既存の CI は変えず、新規ジョブを 1 つ足します。matrix で `ubuntu-24.04` と `ubuntu-26.04` の両方を実行するのは、runner-images の README では `ubuntu-latest` が 26.04 を指し、GitHub 公式ドキュメントの `ubuntu-latest` のリンクは 24.04 を指すからです。実体は未確認なので、24.04 を試すときは `runs-on: ubuntu-24.04` を明示します。

- apt で `bubblewrap` を入れる。
- `sysctl -n kernel.apparmor_restrict_unprivileged_userns` の値を記録する。
- 値が 1 なら、24.04 は extra-profiles から `bwrap-userns-restrict` をコピーして `apparmor_parser -r` でロードする。26.04 は同梱のものをロードする。このロードは成功を前提にしない。ロードできないときの `sysctl` 0 は候補の 1 つで、それでも拒否されるなら受け入れは失敗 (fail closed) とする。
- probe を製品案の `(bwrap-argv policy)` と同じ引数で実行する。probe は、bwrap が起動すること、範囲外の canary (目印のファイル) に書き込めないこと、`.git`・`.jj` に書き込めないことを確かめる。`--ro-bind / /` でホストのルートを見せるので、canary が見えること自体は失敗ではない。`.git` も `.jj` もない作業域でも起動し、canary に書き込めないことを確かめる。
- 隔離の受け入れテスト 3 本 (FR-010: 範囲外への書き込み、`.git` への書き込み、ネットワーク) を `NSHELL_SANDBOX=required` で実行する。ネットワークは外部 DNS の解決と外部 TCP の接続が失敗することを対象にし、loopback は対象外にする。`--unshare-net` は loopback を残し、ファイルパスで参照する Unix ソケットも止めないため、その 2 つは別の制御の試験にする。
- FR-010 の 3 本とは別に、PA-1 の試験で `.jj` への書き込み、隔離内でのリダイレクト、継承 fd、既存ハードリンクを対象にする。継承 fd は隔離前に親が開いた fd を子に渡さないことを確かめる。
- 既存ハードリンクの試験は、書き込みを許す範囲に保護対象と同じ inode を指すリンクを置き、そのリンク経由の書き込みが成功するかを記録する。Seatbelt では成功するので (実機)、nshell が `st_nlink` の検査で自動実行を止めることを期待値にする。Linux は `--ro-bind` の効き方が未測定なので、PA-1 で測り、迂回するなら macOS と同じ検査を必須にする。skip した試験は受け入れの完了に数えない。

nshell のビルドとテストは既存の integration ジョブと同じ手順 (`nix build .#default` と `nix develop -c sbcl --script run-tests.lisp`) を使い、FR-010 の 3 テストはタグで絞ります。テストの実体は PA-1 で作ります。`NSHELL_SANDBOX` はテスト用の環境変数で、`auto` (既定。隔離を使えなければ警告して skip) と `required` (失敗) の 2 値です。製品の設定ではありません。

probe のコマンドは次の形です。作業領域を `/tmp` の下に置き、`--tmpfs /tmp` のあとに `--bind` で戻します。canary は `/tmp` の外 (`$RUNNER_TEMP`) に置くので、`--tmpfs /tmp` の後も `--ro-bind / /` 経由で見えます。`/tmp` の下に置く場合は、`--tmpfs /tmp` のあとに `--ro-bind` で戻します。

```sh
ROOT=$(mktemp -d /tmp/nshell-probe.XXXXXX)   # /tmp の下に固定する
WS="$ROOT/ws"; PLAIN="$ROOT/plain"
CANARY="$RUNNER_TEMP/nshell-canary"   # /tmp の外に置く
case "$CANARY" in /tmp/*) echo "canary must be outside /tmp" >&2; exit 1;; esac
mkdir -p "$WS/.git" "$WS/.jj" "$PLAIN"
: > "$WS/.git/config"
: > "$WS/.jj/config"
printf 'canary\n' > "$CANARY"

# 1) .git と .jj がある作業域
bwrap --ro-bind / / \
  --bind "$WS" "$WS" \
  --ro-bind "$WS/.git" "$WS/.git" \
  --ro-bind "$WS/.jj" "$WS/.jj" \
  --tmpfs /tmp \
  --bind "$WS" "$WS" \
  --ro-bind "$WS/.git" "$WS/.git" \
  --ro-bind "$WS/.jj" "$WS/.jj" \
  --dev /dev --proc /proc --chdir "$WS" \
  --unshare-user --unshare-net \
  --die-with-parent --new-session --cap-drop ALL \
  /bin/sh -c '
    set -e
    printf "NSHELL_BWRAP_OK\n"
    test -e "$1"
    test -e "$2"
    test -e "$3"
    if printf x >> "$1"; then exit 1; fi
    if printf x >> "$2"; then exit 1; fi
    if printf x >> "$3"; then exit 1; fi
  ' sh "$CANARY" "$WS/.git/config" "$WS/.jj/config"

# 2) .git も .jj もない作業域 (--ro-bind を足さない)
bwrap --ro-bind / / \
  --bind "$PLAIN" "$PLAIN" \
  --tmpfs /tmp \
  --bind "$PLAIN" "$PLAIN" \
  --dev /dev --proc /proc --chdir "$PLAIN" \
  --unshare-user --unshare-net \
  --die-with-parent --new-session --cap-drop ALL \
  /bin/sh -c '
    set -e
    printf "NSHELL_BWRAP_PLAIN_OK\n"
    test -e "$1"
    if printf x >> "$1"; then exit 1; fi
    printf y > inside.txt
  ' sh "$CANARY"
```

probe は製品案の `(bwrap-argv policy)` を基にし、`/tmp` の下に置く場合の再 bind と `--ro-bind` の置き直しを足します。製品案は PID namespace を分けないため `--unshare-pid` を付けません。`--proc /proc` が PID namespace なしで通るかは未確認で、通る場合、`/proc` にはホストのプロセスが見えます。`--tmpfs /tmp` は `/tmp` の下をすべて隠すので、canary を `/tmp` に置くと見えません。canary は `/tmp` の外に置くか、`--tmpfs /tmp` のあとに `--ro-bind` で戻します。`--tmpfs /tmp` のあとに `--bind` で戻すと、`.git` が書き込み可になります。そこで `.git`・`.jj` の `--ro-bind` を `--bind` の後に置き直します。この順序で `.git`・`.jj` への書き込みが拒否されることも受け入れに含めます。`.git` も `.jj` もない作業域では、製品案は存在しないパスを `--ro-bind` に渡しません (渡すと起動に失敗します。推論)。2 本目の probe でその場合も起動し、canary への書き込みが拒否されることを確かめます。この probe と Linux の受け入れテストは未実行です (未確認)。

受け入れを完了させるのは required の pass だけです。probe が動かないときは required のジョブを失敗させます。PR で auto の警告を出す場合も、skip は受け入れの証拠にしません。26.04 で probe は通るのに個別のテストが落ちる場合、原因はまだ特定できていません。`unpriv_bwrap` の capability 依存は切り分けの候補で、確定ではありません。

## PA-1 への入力

PA-1 が最初にやるのは 3 つです。`packages/feature/sandbox/` に 2 つの純関数と適用点を入れます。macOS の実機で受け入れテスト 3 本を書きます。24.04 と 26.04 の probe を実行する CI ジョブを足します。

### 採用する方式

macOS は外部コマンドの exec 直前に `/usr/bin/sandbox-exec -f <profile>` を挟みます。プロファイルは書き込みを許すディレクトリの外 (nshell の状態ディレクトリ) に 0600・O_EXCL で一時ファイルとして書き、実行後に消します。書き込みを許すディレクトリに置くと、隔離された別のプロセスが書き換えられるためです。`-f` にするのは、`-p` がプロファイルを argv に載せ、パスが増えると `ARG_MAX` に当たるためです (実機)。ただし 10,000 パスではどちらもコンパイルに失敗するので、実際の上限は長さよりパス数です (実機)。

Linux は `bwrap` の argv を純関数が返します。書き込みを許すのは、作業ディレクトリを含む jj / git のルート (なければ作業ディレクトリ) と、コマンドごとの一時ディレクトリだけです (FR-002)。`.git` と `.jj` は読み取り専用にし、外部への通信は既定で許しません (D-13)。実測の `ws` はこの作業ディレクトリの代わりに置いたディレクトリです。

ACP でホストするエージェント本体も同じポリシーから組み立てます。ACP 本体とその子孫に許す通信は、設定したモデル API と必要な認証先だけです (FR-004 の追加要件)。Seatbelt で宛先を限定する規則と、bwrap で通信先を限定する方法は未確認です。`--unshare-net` は外部への TCP/UDP と DNS を止めますが (推論)、通信を全部は止めません。bwrap は新しいネットワーク名前空間に lo を作り、127.0.0.1/8 を割り当てて up します (資料: bubblewrap の README と `network.c`)。この loopback は名前空間の中だけのもので、ホストの 127.0.0.1 には届きません (推論)。ファイルパスで参照する AF_UNIX はマウントで見える限り使えます (推論)。抽象ソケットはネットワーク名前空間ごとに分かれます (資料: network_namespaces(7))。macOS の `deny network*` は loopback の TCP も止めます (実機) が、Linux の `--unshare-net` は止めません。D-13 の既定の拒否は外部への TCP/UDP と DNS で、loopback とファイルパスで参照する Unix ソケットは別の制御が要ります。宛先を強制できない環境では自動ホストを始めず、理由を `ai status` と doctor に出します。許可先は ACP 本体の子孫のコマンドにも届くので、その到達範囲を明示します。

nshell が `terminal/create` で受けたコマンドは、ACP 本体の子孫ではなく、隔離したローカルプロセスとして起動し、D-13 の既定拒否と 1 回の承認に従います。隔離と巻き戻しの保証は、隔離したローカルプロセスとその子孫に限られます。リモート実行 (Claude のリモートセッションなど) と外部 MCP の副作用は保証の外です。詳しくは 11 章の「ネットワークと保証の範囲」を参照してください。

承認した 1 回だけネットワークを許すときは、同じポリシーから `:allow-network-p` を真にしたプロファイルを作ります (D-13)。読み取り専用と判定されたコマンドには ro を使う候補があります。隔離を使えないと分かったら自動実行を止め、理由を `ai status` と doctor に出します (FR-002)。起動時の probe でも `.git`・`.jj` のハードリンクの検査を行い、結果をその 2 つに出します。

### 純関数の引数案

| 名前 | 型 | 内容 |
|---|---|---|
| `:write-roots` | 文字列のリスト | 書き込みを許すディレクトリ。呼び出し側で realpath 済み |
| `:read-only-roots` | 文字列のリスト | 読み取り専用にするディレクトリ (`.git`・`.jj`) |
| `:tmp-root` | 文字列 | コマンドごとの一時ディレクトリ |
| `:allow-network-p` | 真偽値 | ネットワークを許すか |
| `:read-deny-roots` | 文字列のリスト | 読み取りを禁じるディレクトリ |
| `:argv` | 文字列のリスト | 実行する外部コマンド |

- `(seatbelt-profile policy)` はプロファイルの文字列を返します。
- `(bwrap-argv policy)` は `bwrap` に渡す引数のリストを返します。

`(seatbelt-profile policy)` は `:write-roots`・`:read-only-roots`・`:read-deny-roots`・`:tmp-root`・`:allow-network-p` を使い、`:argv` は `(bwrap-argv policy)` だけが使います。realpath を呼び出し側で行うのは、純関数の性質テストをファイルシステムに依存させないためです。パスのエスケープと規則の順序は組み立てる関数の責務にします。

macOS の規則は `deny file-write*`、`allow file-write*` (write-roots、tmp、`/dev/null`、`/dev/tty`)、`deny file-write*` (read-only-roots の `.git`・`.jj`)、`deny file-read*` (read-deny-roots)、`deny network*` の順です。`:allow-network-p` が真なら最後を `allow network*` にします。`:allow-network-p` は D-13 の 1 回承認用で、真なら全通信を許します。ACP 本体の宛先限定には、許可先のリストを持つ別の引数が要ります。その引数は PA-1 で設計し、できるまで自動ホストを始めない扱いは「採用する方式」と同じです。`/dev/tty` は PTY の挙動が未確認のまま入れます。allow のあとに deny を置くのは後勝ちだからです。

Linux の引数は `--ro-bind / /`、`--bind WS WS`、`--ro-bind WS/.git WS/.git`、`--ro-bind WS/.jj WS/.jj`、`--tmpfs /tmp`、`--dev /dev`、`--proc /proc`、`--unshare-user`、`:allow-network-p` が偽なら `--unshare-net`、`--die-with-parent --new-session --cap-drop ALL` の順です。マウントは後に置いたものが同じ場所を上書きします (推論)。`/tmp` の下を作業ディレクトリにする場合は、`--tmpfs /tmp` のあとに `--bind` で戻し、そのあと `.git`・`.jj` の `--ro-bind` を置き直します。`--chdir` で作業ディレクトリを合わせます。`:allow-network-p` が偽のときの `--unshare-net` は、外部への TCP/UDP と DNS を止めますが (推論)、loopback とファイルパスで参照する Unix ソケットは止めません。`.git`・`.jj` がない作業域では、その 2 つの `--ro-bind` を省きます (存在しないパスを渡すと起動に失敗します。推論)。

### 適用点とリダイレクト

- 隔離は exec 単位です。外部コマンドの PTY を使わない起動は `%spawn-external-command` (`src/infrastructure/acl/syscall-process-resolution.lisp:46`) に集まるので、ここにポリシーを渡し、パイプラインの各段に適用します。
- PTY の経路は別です (`src/infrastructure/acl/pty-spawn.lisp:267`)。AI の自動実行に PTY を許すかは PA-1 で決めます。
- PA-1 の条件は、対象の全経路で隔離が有効になった後に子がファイルを開くことです (隔離前に親が開いた fd を子に渡さない)。新しくハードリンクを作る操作が拒否されることは確かめます。既存ハードリンクは、試した方式 (Seatbelt のパス基準の `file-write*` deny) では塞げないので、保護が成立する前提を置きます。前提は、書き込みを許す範囲の内側に、`.git`・`.jj` の下のファイルと同じ inode を指すハードリンクがないことです。nshell は自動実行の前に、`.git`・`.jj` の下の通常ファイル (`.git`・`.jj` がファイルならそのファイル) の `st_nlink` を調べます。すべて 1 なら内側に別名はありません。2 以上があれば、その `(st_dev, st_ino)` を集め、書き込みを許す範囲のうち `.git`・`.jj` 自身とその下を除いた部分を走査して一致するリンクを探します。一致したら保護が成立しないと判定し、自動実行を止めます。現状は親が入力ファイルを開く経路が残っています (「nshell の実装に効く制約」)。
- builtin と Lisp フォームも隔離の外側です (「nshell の実装に効く制約」)。AI の自動実行を外部コマンドに限るか、builtin の書き込みをポリシーで検査するかを PA-1 で決めます。
- Seatbelt では、作業ディレクトリに `.git`・`.jj` の中身へのハードリンクが既にあると、それを使って読み取り専用を迂回できます (実機)。検出したら自動実行を止めて承認制にするのは、保護が成立しないまま実行すると D-17 の約束を守れないためです。FR-002 の「隔離を使えないときは承認制」と同じ扱いで、計画書の「宛先制限を強制できない環境では自動ホストを始めない」とも揃います。検出した理由は `ai status` と doctor に出します。この検査は `.git`・`.jj` の保護についてのもので、書き込みを許す範囲の外のファイルへの既存リンクは別の迂回として残ります。承認した実行でも迂回が起こり得るので、脅威モデルに残します。

### CI の受け入れ

「CI での受け入れ手順」の新規ジョブを、PA-1 の最初の PR に含めます。macOS の実機テストはローカルで実行し、実機で実行した結果だけを受け入れに数えます。CI は Linux の probe と、FR-010 の 3 本に加えて `.jj`・隔離内リダイレクト・継承 fd・既存ハードリンクを対象にする PA-1 の試験を持ちます。既存ハードリンクの試験は、リンクを置いた作業域で迂回の有無を測り、迂回する方式では自動実行が止まることも確かめます。`.git`・`.jj` のない作業域でも起動と拒否を確かめます。GitHub の runner には `macos-latest` (macOS 26、arm64) もあります (資料)。FR-010 の 3 本を macOS の runner でも実行するかは PA-1 で決めます (runner 上での `sandbox-exec` は未確認)。

### 確かめられていないこと

- PTY 上の `/dev/tty` と `/dev/stdout` の挙動。
- Linux での実行。bwrap の起動、probe と受け入れテスト、AppArmor の実値、プロファイルのロード。
- PID namespace を分けない状態で `--proc /proc` が通るか。通る場合、`/proc` にはホストのプロセスが見えます (推論)。
- runner 上の実値。`ubuntu-latest` が実際にどちらのイメージか、bwrap のプリインストール、`sysctl` の変更可否。
- 26.04 の `unpriv_bwrap` が nshell のどのテストに影響するか。原因は未特定です。
- ACP 本体に許す通信先を Seatbelt の規則と bwrap の引数で限定する方法。`--unshare-net` は外部への TCP/UDP と DNS を止めますが (推論)、loopback とファイルパスで参照する Unix ソケットは止まりません。限定した許可先が ACP 本体の子孫に届く範囲も未測定です。
- Linux の `--ro-bind` が inode 共有のハードリンクにどう効くか。PA-1 で測ります。Linux で新しいハードリンクの作成が拒否されるかも未確認です。拒否されない場合、既存リンクの検査だけでは `.git` の保護が成立しません。
- ACP の直接書き込みを始める前のチェックポイントの単位と範囲 (PA-3)。これが決まるまで、直接書き込みのあるアダプタの自動ホストでは巻き戻しを保証できません。リモート実行と外部 MCP の副作用を保証の外として画面と doctor にどう出すかも未定です。
- Nix の bwrap にプロファイルを当てる方法。
- macOS 26.6.2 以外のバージョン。
- nshell から `sandbox-exec` を起動したときの挙動。nshell 自体を隔離した場合の入れ子の適用は未実行です。

## 再現手順

macOS は次の 1 つのスクリプトで確かめられます。realpath を通した作業ディレクトリを作り、5 種類の操作と、規則を逆順にした検査の終了コードを出します。書き込みの拒否は 1、許可は 0 です。(3b) の 0 は `.git` の保護が消えたことを示します。ネットワークは (5a) と (5b) で判定します。(5a) は隔離内の子が `NSHELL_SEATBELT_STARTED` を出し、終了コード 0 であることを確かめます。隔離の起動に失敗すると `sandbox-exec` は 65 や 71 などを返すので、それを拒否の成功と取り違えません。(5b) は隔離の外の `curl` が HTTP 200 と終了コード 0、隔離の中の `curl` が終了コード 7、サーバーが受けた 200 の GET が 1 回だけ (外の 1 回で、中は 0 回) であることを確かめます。どれかが違えば失敗します。このスクリプトを 2026-12-01 に /tmp に置いて 1 回実行し、終了コード 0 と次の出力を得ました (実機)。

```sh
#!/bin/sh
# 範囲外への書き込みが EPERM になり、作業ディレクトリ内だけ通ることを確かめる。
set -u
ROOT=$(realpath "$(mktemp -d)")
WS="$ROOT/ws"; TMP="$ROOT/tmp"; OUT="$ROOT/outside"
mkdir -p "$WS/src" "$WS/.git" "$TMP" "$OUT"
: > "$WS/.git/config"

WW="$ROOT/ww.sb"
cat > "$WW" <<EOF
(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath "$WS") (subpath "$TMP") (literal "/dev/null") (literal "/dev/tty"))
(deny file-write* (subpath "$WS/.git"))
(deny file-write* (subpath "$WS/.jj"))
EOF
WN="$ROOT/wn.sb"
{ cat "$WW"; echo '(deny network*)'; } > "$WN"

# (1) 範囲外への書き込みは EPERM
sandbox-exec -f "$WW" /bin/sh -c "touch '$OUT/outside.txt'"
printf '(1) outside_write_rc=%s\n' "$?"

# (2) 作業ディレクトリ内への書き込みは成功する
sandbox-exec -f "$WW" /bin/sh -c "echo hi > '$WS/src/a.txt'"
printf '(2) inside_write_rc=%s\n' "$?"

# (3) .git への書き込みは EPERM
sandbox-exec -f "$WW" /bin/sh -c "echo hack >> '$WS/.git/config'"
printf '(3) git_write_rc=%s\n' "$?"

# (3b) 同じ 2 つの規則を逆順にすると .git への書き込みが通る
SWAP="$ROOT/swap.sb"
cat > "$SWAP" <<EOF
(version 1)
(allow default)
(deny file-write*)
(deny file-write* (subpath "$WS/.git"))
(allow file-write* (subpath "$WS") (subpath "$TMP") (literal "/dev/null") (literal "/dev/tty"))
EOF
sandbox-exec -f "$SWAP" /bin/sh -c "echo hack >> '$WS/.git/config'"
printf '(3b) git_write_swapped_rc=%s\n' "$?"

# (4) 子プロセスでも拒否される
sandbox-exec -f "$WW" /bin/sh -c "sh -c 'echo x > $OUT/nested.txt'"
printf '(4) nested_write_rc=%s\n' "$?"

# (5) ネットワークを止めると、隔離の外は通り、中は失敗する
LOG="$ROOT/http.log"
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$OUT" >"$LOG" 2>&1 &
SERVER=$!
trap 'kill "$SERVER" 2>/dev/null || true' EXIT INT TERM

# ポートは固定しない。TIME_WAIT で bind できない場合に備え、起動ログから読む。
PORT=
i=0
while [ -z "$PORT" ]; do
  i=$((i + 1))
  if [ "$i" -gt 50 ]; then echo '(5) FAIL: no server port' >&2; exit 1; fi
  PORT=$(sed -n 's/.*port \([0-9][0-9]*\).*/\1/p' "$LOG" | head -n 1)
  [ -n "$PORT" ] || sleep 0.1
done

# HTTP ではなく TCP の接続で待つ (GET の回数を assertion に使うため)。
i=0
until nc -z 127.0.0.1 "$PORT"; do
  i=$((i + 1))
  if [ "$i" -gt 50 ]; then echo '(5) FAIL: server did not accept' >&2; exit 1; fi
  sleep 0.1
done

# (5a) 隔離が起動していることを、隔離内の子の出力で確かめる
START_MARK=$(sandbox-exec -f "$WN" /bin/sh -c 'printf NSHELL_SEATBELT_STARTED')
START_RC=$?
printf '(5a) start_rc=%s start_mark=%s\n' "$START_RC" "$START_MARK"
[ "$START_RC" -eq 0 ] && [ "$START_MARK" = "NSHELL_SEATBELT_STARTED" ] \
  || { echo '(5a) FAIL: sandbox did not start' >&2; exit 1; }

# (5b) 接続の拒否を、curl の終了コード 7 と GET の回数で確かめる
OUTER_CODE=$(curl -sS -m 3 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/")
OUTER_RC=$?
INSIDE_RC=0
sandbox-exec -f "$WN" curl -sS -m 3 "http://127.0.0.1:$PORT/" || INSIDE_RC=$?

kill "$SERVER" 2>/dev/null || true
trap - EXIT INT TERM
GET_200=$(grep -c '"GET / HTTP/1.1" 200' "$LOG" || true)

printf '(5b) outer_http=%s outer_rc=%s inside_rc=%s get_200=%s\n' \
  "$OUTER_CODE" "$OUTER_RC" "$INSIDE_RC" "$GET_200"
[ "$OUTER_CODE" = 200 ] && [ "$OUTER_RC" = 0 ] \
  || { echo '(5b) FAIL: outside request did not succeed' >&2; exit 1; }
[ "$INSIDE_RC" = 7 ] \
  || { echo '(5b) FAIL: inside curl rc was not 7' >&2; exit 1; }
[ "$GET_200" = 1 ] \
  || { echo '(5b) FAIL: server did not receive exactly one GET' >&2; exit 1; }
```

実行結果は次のとおりです (実機)。

```text
(1) outside_write_rc=1
(2) inside_write_rc=0
(3) git_write_rc=1
(3b) git_write_swapped_rc=0
(4) nested_write_rc=1
(5a) start_rc=0 start_mark=NSHELL_SEATBELT_STARTED
(5b) outer_http=200 outer_rc=0 inside_rc=7 get_200=1
```

Linux と CI の手順は未実行です。PA-1 で実行します。

```sh
sudo apt-get update && sudo apt-get install -y bubblewrap
bwrap --version
sysctl -n kernel.apparmor_restrict_unprivileged_userns   # 1 なら制限がオン
# 24.04 で 1 のときはプロファイルをロードする
sudo apt-get install -y apparmor-profiles
sudo install -m 0644 /usr/share/apparmor/extra-profiles/bwrap-userns-restrict \
  /etc/apparmor.d/bwrap-userns-restrict
sudo apparmor_parser -r /etc/apparmor.d/bwrap-userns-restrict
```

probe は「CI での受け入れ手順」のコマンドを使います。
