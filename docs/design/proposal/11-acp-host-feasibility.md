# ACP アダプタは実行と書き込みを ACP クライアントに委譲するか

nshell を ACP クライアントにして外部エージェントをホストするとき、隔離 (FR-002) と承認 (U3) がエージェントの操作に届くかどうかは、アダプタがコマンドをどこで実行し、ファイルをどこで書くかで決まります。ACP は client が `terminal/*` と `fs/*` を引き受けられる作りですが、アダプタがそれを使う義務はありません。ここが未確認だったのが O-01 です。

3 つのアダプタの現行版のソースを読み、偽の ACP クライアントで `initialize` と `session/new` までを実行して確かめました。Claude のアダプタには実プロンプトを送っていません。Codex には 1 回送りましたが、モデル非対応のエラーでツール呼び出しに到達しませんでした。Gemini は認証がなく `session/new` で止まったため、送っていません。

本章の FR-xxx・D-xx・PA-x・O-01 は AI native 化の計画書の番号です。`docs/notes/ai-native-requirements.md` にも FR-xxx がありますが、別の要件表で、番号は対応しません。

## 結論

コマンド実行は 3 つとも ACP クライアントに委譲しません。アダプタ自身か、アダプタが起動した子プロセスが実行します。ファイル書き込みも Claude と Codex は委譲せず、Gemini だけが条件つきで委譲します。

| アダプタ | コマンド実行の委譲 | ファイル書き込みの委譲 |
|---|---|---|
| Claude Code | しない | しない |
| Codex | しない | しない |
| Gemini CLI | しない | する (セッションの cwd 内かつ `~/.gemini` の外で、`fs.writeTextFile` を宣言したときだけ) |

隔離がエージェントの操作に届く経路は、ACP のメソッドではなく、エージェントのプロセスを隔離して起動する経路だけです。承認は別で、`session/request_permission` として届いた操作にしか出せません。PA-4 の受け入れ条件は FR-004 の 5 項目目 (プロセスの隔離) を主にし、`terminal/*` と `fs/*` のハンドラは偽のエージェントで確かめる形に変わります。

O-01 はこれで閉じます。根拠は固定版のソースで、実行時のツール呼び出しは観測できていません (「確認済み」)。

残るリスクは 3 つです。Gemini の cwd 判定は nshell 側のパス検証の代わりにならないこと、直接書き込みを始める前のチェックポイントがまだ定義されていないこと、リモート実行と外部 MCP の副作用には隔離も巻き戻しも届かないことです。保証の範囲は「ネットワークと保証の範囲」にまとめました。

## 確かめた範囲

静的確認は npm の配布物と GitHub のタグを一致させたうえで、そのタグのソースを読みました。読んだ版と commit は次のとおりです。

| アダプタ | タグ | commit | 公開 |
|---|---|---|---|
| Claude Code | `v0.113.0` | `764fb84f9f668dc1b490aa726ee982c1e53ccd7e` | 2026-11-26 |
| Codex | `v2.12.1` | `5fa267a01c4a6eae1b26d3852ee2bab84bd37354` | 2026-11-26 |
| Gemini CLI | `v0.71.1` | `7059de513d5987eba0f3a89932ff5cb8d66aa8f0` | 2026-11-24 |
| Codex 本体 (アダプタが使う) | `rust-v0.172.0` | `3d86e43b075adeba2193ec5c22ac92f55afd82e6` | 2026-11-23 |

実行確認は stdio の JSON-RPC を話す偽クライアントを `/tmp` に置いて行いました。フレーミングは 1 行 1 JSON です (ACP v1 の transports と `@agentclientprotocol/sdk` 2.12.0 の `ndJsonStream` で確認)。`clientCapabilities` は `{"fs": {"readTextFile": true, "writeTextFile": true}, "terminal": true}` を宣言して送りました。

偽クライアントは `fs/read_text_file` と `fs/write_text_file` と `terminal/*` と `session/request_permission` を受けて記録する作りで、`terminal/create` が来てもコマンドは実行しません。エージェントが自前で実行したかどうかは、作業ディレクトリに残った副作用で判断します。

## アダプタごとの結果

### Claude Code

現行の配布物は `@agentclientprotocol/claude-agent-acp` 0.113.0 です。旧名の `@zed-industries/claude-code-acp` 0.16.2 は npm で deprecated になっていて、中身も別物です。起動コマンドは `npx -y @agentclientprotocol/claude-agent-acp` です。README にはこの形の記載がないため、bin 名 (`claude-agent-acp`) と ACP の stdio 起動からの推測です。

アダプタは `claude` を PATH から探しません。`CLAUDE_CODE_EXECUTABLE`、実行ファイルの隣の `claude`、`@anthropic-ai/claude-agent-sdk` 同梱のネイティブ CLI の順に解決します (`src/claude-cli.ts:24-32`)。nshell が手元の `claude` を使いたいなら、この環境変数を設定する必要があります。

コマンド実行は ACP クライアントに委譲しません。`terminal/create` を呼ぶコードはソース全体に 0 件で、`clientCapabilities.fs` と `clientCapabilities.terminal` を読む箇所も 0 件です。`initialize` は capability を保存し、`fs` と `terminal` はその後も使いません (`src/v1/acp-agent.ts:1905-1907`)。Bash・Read・Write・Edit は、アダプタが起動した Claude Code の CLI が実行します (ツールは既定で `claude_code` preset, `src/v1/acp-agent.ts:10663-10665`。`_meta.claudeCode.options` で差し替えられます)。

ファイル書き込みも委譲しません。client の `fs/read_text_file` と `fs/write_text_file` を呼ぶ wrapper はあります (`src/v1/acp-agent.ts:9023-9030`。中身は `src/v1/client-connection.ts:50-56`) が、その wrapper を呼ぶ箇所がありません。

この形になったのはアダプタの 0.18.0 からです。CHANGELOG は「組み込みの Claude tools に切り替え、client の files と terminals の capability を使わなくなった」と書いています (`CHANGELOG.md:1579`)。旧 0.16.2 は逆で、`clientCapabilities.terminal` があるときだけ `terminal/create` に、`fs.*` があるときだけ `fs/*` に委譲していました。版によって挙動が反転するので、doctor の点検対象になります。

`session/request_permission` は Claude Code の permission engine が ask を選んだときだけ来ます。経路は `canUseTool` (`src/v1/acp-agent.ts:9508`) から `requestPermissionFromClient` (`同:9231-9278`、呼び出しは `同:9689`) の 1 本です。選択肢はツール名ごとに作ります (`src/permissions/options.ts:41-75`)。

`bypassPermissions` は `canUseTool` の前に適用されるので、通常は来ません。それでも `canUseTool` に届いた要求は bypass の対象外です (`同:9614-9619`)。ネットワークの `SandboxNetworkAccess` は、通常の道具とは別の permission-only のコールバックとして、同じ `canUseTool` 経路で届きます (`同:9386-9387,9732-9738`)。

実行確認では `initialize` と `session/new` が成功し、クライアント宛のリクエストは 0 件でした。`session/new` が返した現在のモードは `bypassPermissions` でした。ホストの設定に依存する値ですが、nshell がモードを明示しなければこの値で始まることがあります。プロンプトは方針により送っていません。

### Codex

現行の配布物は `@agentclientprotocol/codex-acp` 2.12.1 です。旧名の `@zed-industries/codex-acp` 0.16.0 は deprecated です。起動コマンドは `npx -y @agentclientprotocol/codex-acp` です。

アダプタは Codex をライブラリとして埋め込まず、子プロセスとして `codex app-server` を起動します (`src/CodexJsonRpcConnection.ts:34-52`)。使う Codex は `@openai/codex` の 0.172.0 で、`CODEX_PATH` で差し替えられます。

コマンド実行は ACP クライアントに委譲しません。アダプタが codex に渡す capability は `experimentalApi` と `requestAttestation` だけで、ACP の client capability は渡しません (`src/CodexAcpClient.ts:233-246`)。`terminal/*` と `fs/*` を呼ぶコードは 0 件です。ACP の `fs` と `terminal` capability は読みません。クライアントの elicitation (`src/ElicitationCapabilities.ts:7,13`) と MCP over ACP は使います。`clientCapabilities._meta` の `terminal_output`・`terminal_output_delta` でコマンド出力のキーが変わります (`src/tool-calls/ClientCapabilities.ts:85-140`) が、これは `fs`・`terminal` の宣言とは別の仕組みです。

ファイル書き込みも委譲しません。`apply_patch` は codex が自分の環境のファイルシステムに適用し、アダプタは差分を ACP の diff として表示するだけです (`src/tool-calls/reporters/FileChangeReporter.ts:20-26`)。

`session/request_permission` は、codex が承認を要すると判断したときに来ます。コマンド実行、ファイル変更、追加パーミッションの 3 種類 (`src/permissions/CodexApprovalHandler.ts:45-146`) に、elicitation を使えない client での MCP ツール承認 (`src/CodexElicitationHandler.ts:331-347`) と、計画の実装の承認 (`src/CodexAcpServer.ts:6080-6092`) が加わります。来るかどうかはセッションのモードが決めます (`src/AgentMode.ts:49-103`)。

| モード | approval policy | 承認の宛先 | サンドボックス |
|---|---|---|---|
| `read-only` | `on-request` | 人 | 読み取りのみ |
| `workspace-write` | `on-request` | 人 | ワークスペース書き込み |
| `agent` (既定) | `on-request` | `auto_review` | ワークスペース書き込み |
| `agent-full-access` | `never` | 問わない | 制限なし |

「承認の宛先」は codex 側の設定値です。この設定のときに client へ `session/request_permission` が来るかは、実行で確かめていません。

既定の `agent` は承認要求の宛先を `auto_review` にします (`src/AgentMode.ts:78-93`。値の定義は `codex-rs/protocol/src/config_types.rs:175-190`)。人が見るのは `user` が宛先のモードだけです。`never` は通常の承認問い合わせを省く設定で、拒否ではありません (`src/AgentMode.ts:94-103`)。`agent-full-access` はこの `never` を使い、サンドボックスの制限も外します。

実行確認では `initialize` と `session/new` が成功し、プロンプトを 1 回送りました。`stopReason` は `end_turn` で、`tool_call` は 0 件、クライアント宛のリクエストも 0 件でした。セッションが選んだモデルが ChatGPT アカウントでは使えないというエラーが返り、ツール呼び出しに到達していません。`shell-marker.txt` も `edit-marker.txt` もできていません。

### Gemini CLI

現行の配布物は `@google/gemini-cli` 0.71.1 です。起動は `gemini --acp` で、`--experimental-acp` は非推奨の別名です (`packages/cli/src/config/config.ts:373-381`)。ACP の実装は `packages/cli/src/acp/` にあります。

コマンド実行は ACP クライアントに委譲しません。`terminal/create` を呼ぶコードは 0 件で、`clientCapabilities.terminal` を読む箇所もありません。`run_shell_command` は Gemini のプロセス内で node-pty により実行し、PTY が使えないときは `child_process` に切り替えます (`packages/core/src/services/shellExecutionService.ts:466-506`)。ACP のセッションは承認を得たあと、自分で `invocation.execute` を呼びます (`packages/cli/src/acp/acpSession.ts:893`)。

ファイル書き込みは条件つきで委譲します。書き込みを委譲するかは、`FileSystemService` の実装が決めます (`packages/cli/src/acp/acpFileSystemService.ts:26-87`)。`fs.readTextFile` と `fs.writeTextFile` は独立に判定します (`同:51-54,73-76`)。読み取りの道具 (`read_file`・`read_many_files`) は Gemini が直接読みます (`packages/core/src/utils/fileUtils.ts:597`、`packages/core/src/tools/read-file.ts:158-164`、`packages/core/src/tools/read-many-files.ts:374-378`)。`@path` には 2 つの経路があります。セッションの cwd の内側の相対パスは `read_many_files` を通ります (`packages/cli/src/acp/acpSession.ts:1442-1523`)。絶対パスか cwd の外のパスは `processSingleFileContent` で直接読みます (`同:1213-1252`)。どちらの経路も `fs.read_text_file` を呼びません (`fileUtils.ts:597` の `_fileSystemService` は使っていません)。`readTextFile` capability は、編集の道具が既存の内容を読むときに使います (`packages/core/src/tools/write-file.ts:179-182`、`packages/core/src/tools/edit.ts:583-585,693-696`)。`writeTextFile` を宣言していれば、`write_file` と `replace` の本文を `fs/write_text_file` に委譲します。委譲するのは、パスがセッションの cwd の内側で `~/.gemini` の外側のときだけです (`acpFileSystemService.ts:26-34`)。cwd の外と `~/.gemini` の下は Gemini が直接読み書きします。`fs` を宣言しなければ、この委譲は組み込まれません (`packages/cli/src/acp/acpSessionManager.ts:127-136`)。`write_file` は親ディレクトリを Gemini が直接作り (`packages/core/src/tools/write-file.ts:458-463`)、本文だけを client に委譲できます (同:475-477)。

`session/request_permission` は、ポリシーが `ASK_USER` を返したときに来ます (`packages/cli/src/acp/acpSession.ts:749-820`)。既定モードでは `replace`・`write_file`・`run_shell_command` が該当し、`AUTO_EDIT` では編集が自動承認になり、シェルや `activate_skill` など、自動承認にならない操作が確認対象に残ります。`YOLO` では通常の承認要求は来ません (`packages/core/src/policy/policies/yolo.toml` の allow-all 規則)。YOLO でも確認に来る操作は「承認要求が来る操作」にまとめました。

実行確認では `initialize` が成功し、`session/new` が `-32000 "Gemini API key is missing or not configured."` で失敗しました。認証がないため、そこで止めています。プロンプトは送っていません。

## 確認済み

ここには根拠を、ソースを読んで確認したことと、実行して確認したことに分けて書きます。行番号は「確かめた範囲」の表の commit のものです。

### ソースを読んで確認したこと（静的）

| 確かめたこと | Claude Code 0.113.0 | Codex 2.12.1 | Gemini CLI 0.71.1 |
|---|---|---|---|
| `clientCapabilities.terminal` を読む | 読まない | 読まない | 読まない |
| `clientCapabilities.fs` を読む | 読まない | 読まない | 読む。`writeTextFile` は書き込みの委譲に、`readTextFile` は編集の道具が既存の内容を読むのに使う。それぞれ別に判定する (`acpFileSystemService.ts:51-54,73-76`) |
| client 接続で fs・terminal 以外に使うもの | MCP over ACP (`mcpCapabilities.acp`。`acp-agent.ts:1984-1989`) と elicitation (`同:9567-9570`) | MCP over ACP (`CodexAcpServer.ts:917-921`)。`"type": "acp"` のサーバーは `toHttp()` で橋渡しする (`McpServerConfig.ts:79-85,100-103`)。elicitation も使う (`ElicitationCapabilities.ts:7,13`)。`_meta` の表示用の設定も読む (`ClientCapabilities.ts:85-140`) | なし |
| client が `fs`・`terminal` を宣言しないときの差 | なし (分岐がない) | なし。表示のキーは `_meta` の `terminal_output`・`terminal_output_delta` で決める (`ClientCapabilities.ts:85-140`)。`fs`・`terminal` の宣言とは別 | `fs` の委譲がなくなる |

`terminal/create` を呼ぶコードは 3 つとも 0 件です。検索は「起動観測の記録」にあります。この検索が示すのは端末実行を委譲しないことだけです。Gemini の書き込みの委譲は、この検索では分からず、`acpFileSystemService.ts:26-87` の実装で確かめました。どの道具をどこで実行するかは、次のとおりです。

| 道具 | 実行する場所 |
|---|---|
| シェル | 3 つともエージェント側 (Claude Code CLI、codex、Gemini) |
| ファイルの編集 | Claude と Codex はエージェント側。Gemini は cwd 内 (`~/.gemini` の外) で `fs.writeTextFile` を宣言したときだけ client、外は Gemini |
| ファイルの読取 | Claude と Codex はエージェント側。Gemini もエージェント側で、`read_file`・`read_many_files`・`@path` とも `fs.read_text_file` を使わない (`fileUtils.ts:597`。`@path` の直接読みは `acpSession.ts:1213-1252`) |
| grep・ls・glob | 3 つともエージェント側。Gemini は ripgrep を起動し、一覧は直接 `fs.readdir` を呼ぶ |
| MCP | エージェントが接続する。Claude と Codex は、client が提供する `"type": "acp"` の MCP サーバーも ACP 経由で使う。Gemini は使わない |
| Web 取得・検索 | 3 つともエージェント側 |

### 実行して確認したこと（起動まで）

| 実行して確認したこと | 結果 |
|---|---|
| フレーミング | 1 行 1 JSON。`initialize` は 3 つとも `protocolVersion: 1` を返した |
| Claude の `initialize` と `session/new` | 成功。クライアント宛リクエスト 0 件。`currentModeId` は `bypassPermissions` |
| Claude へのプロンプト | 0 回 (方針) |
| Codex の `initialize` と `session/new` | 成功。`currentModeId` は `agent` |
| Codex へのプロンプト | 1 回。`stopReason: end_turn`、`tool_call` 0 件、モデル非対応のエラーで終了 |
| Gemini の `initialize` | 成功。`session/new` は `-32000` で失敗 (API キーなし) |
| `terminal/create` の受信 | 3 つとも 0 件 |
| `fs/write_text_file` の受信 | 3 つとも 0 件 |
| 作業ディレクトリに残った副作用 | なし |

実行確認は `initialize` と `session/new` までで、ツール呼び出しには届いていません。`terminal/create` と `fs/write_text_file` の受信 0 件は、委譲しなかったことの証拠ではありません。Claude はプロンプトを送っておらず、Codex はモデル非対応で推論に到達せず、Gemini は `session/new` で止まっているので、ツール呼び出しそのものが起きていないからです。委譲の判断はソースの確認に置いています。

## 推測

- nshell が `terminal: true` と宣言しても、3 つのアダプタの実行経路は変わりません。`terminal` capability を読む分岐がないためです。`fs.writeTextFile` を宣言したときは Gemini の cwd 内の書き込み経路が、`fs.readTextFile` を宣言したときは編集の道具が既存の内容を読む経路が変わります。
- Claude の `request_permission` は、`acceptEdits` と `auto` でどの範囲が自動承認になるかが Claude Code 本体の実装に依存します。バイナリの挙動は確認していません。
- Gemini で `session/request_permission` を実装しない client では、確認要求が JSON-RPC エラーになり、ツールが失敗します。`acpSession.ts:819-826` の構造からの推測です。
- Codex の `agent` モードは承認をレビュー用サブエージェントに任せる設定なので、nshell のパネルには来ない可能性が高いです。`never` と `on-request` の意味は codex 側のソースで確認しましたが、`auto_review` のときに client に要求が出るかは実行で確かめていません。

## 未確認

- 3 つとも、実プロンプトによるツール呼び出しの観測はできていません。理由は「確認済み」に書いたとおりです。ソースに経路がないことは確認済みですが、wire 上の振る舞いを観測したわけではありません。
- Codex の `auto_review` が client に承認要求を出すかどうか。
- Claude のリモートセッション (`sdk-url`) を nshell がどう検出し、画面と doctor にどう出すか。保証の外であることは決めましたが、検出方法は確かめていません。
- 外部 MCP サーバーが起こす副作用をどこまで検出して画面と doctor に出すか。保証の外であることは決めましたが、対象の一覧は未確認です。
- チェックポイントを作る単位と範囲 (セッション開始時か、書き込みの直前か)。PA-3 で定義します。
- 3 版とも v1 の `session/set_mode` を実装しています (`acp-agent.ts:8350-8354`、`CodexAcpServer.ts:3138-3154`、`acpSession.ts:233-243`) が、実効モードが切り替わるかは実行で確かめていません。実行したのは `initialize` と `session/new` までです。
- Gemini の `YOLO` でサンドボックスの権限拡張が確認なしに実行されるか。ソースでは YOLO の分岐で基底クラスの `shouldConfirmExecute` に戻ることを確認しましたが、実行は未確認です。
- `@openai/codex` は `^0.172.0` の範囲指定なので、利用時の解決版は 0.172.x の最新になり得ます。読んだのは 0.172.0 です。
- ACP v2 (preview) のアダプタでの挙動。v2 には `terminal/create` と `fs/*` がなく、端末は表示専用です。3 つのアダプタは v1 で接続しました。

## ネットワークと保証の範囲

ACP 本体はモデルの API と認証先に通信する必要があります。そのため D-13 の「既定でネットワークなし、承認した 1 回だけ許す」は、ACP 本体にはそのまま適用できません。ACP 本体とその子孫に許す通信先は、設定したモデルの API と、認証に必要な宛先だけに限ります (FR-004 の追加要件)。宛先を強制できない環境では自動ホストを始めず、理由を `ai status` と doctor に出します。許可先は ACP 本体の子孫が起動するコマンドにも届くので、その到達範囲を画面に書きます。

一方、nshell が `terminal/create` で受けたコマンドは、隔離したローカルプロセスとして D-13 の既定拒否と 1 回の承認に従います。ここでの例外は ACP 本体の通信だけで、nshell が受けた端末操作まで対象外にはなりません。

隔離と巻き戻し (`ai undo`) が保証するのは、隔離したローカルプロセスとその子孫が行った変更だけです。リモートで実行される操作 (Claude のリモートセッション。`src/claude-cli.ts:37-41` の `sdk-url`) と、外部 MCP サーバーが起こす副作用は保証の外です。画面と doctor にその旨を出します。

エージェントが nshell を通さずに直接書き込む場合があります。Claude と Codex は常に直接書き、Gemini も cwd の外では直接書きます。この書き込みを巻き戻すには、書き込みが始まる前のチェックポイントが要ります。チェックポイントを作る単位と範囲 (セッション開始時か、書き込みの直前か) は PA-3 で定義します。定義できるまで、直接書き込みのあるアダプタの自動ホストでは巻き戻しを保証しません。

隔離のプロファイルと引数の組み立ては、10 章の「採用する方式」を参照してください。

## 承認要求が来る操作

nshell の U3 パネルに出せるのは、`session/request_permission` として届いたものだけです。この節はアダプタごとに、どの操作が承認要求として届くか、どの設定で要求が出なくなるかをまとめます。発生源は次のとおりです。

| 操作 | Claude Code | Codex | Gemini CLI |
|---|---|---|---|
| シェルコマンド | Claude Code の ask | コマンド実行の承認 | `run_shell_command` の `ASK_USER` |
| ファイル編集 | Edit・Write の ask | ファイル変更の承認 | `replace`・`write_file` の `ASK_USER` |
| MCP ツール | MCP の ask | MCP 承認 (elicitation 優先) | MCP の確認 |
| ネットワーク | `SandboxNetworkAccess` | サンドボックス脱出の承認 | サンドボックスの権限拡張 |
| その他 | `AskUserQuestion` は elicitation に変換 | 追加パーミッション、計画の実装の承認 | ワークスペース外の `@file` 読取 |
| 通常の承認要求を出さない設定（例外あり） | `bypassPermissions` | `agent-full-access` (`never`) | `YOLO` |

Claude と Gemini は例外で、次の操作は確認に来ます。

- Claude の `bypassPermissions` でも、`canUseTool` に届いた要求 (安全確認、人の操作が要る道具、明示的な ask 規則) は確認に来ます (`src/v1/acp-agent.ts:9614-9619`)。
- Gemini の `YOLO` でも、次の操作は確認に来ます。ワークスペース外の絶対パスの `@file` 読取 (`packages/cli/src/acp/acpSession.ts:1167-1170`)、ビルドファイルを変更したあとのビルド・テスト、未承認の untrusted flag (信頼していない入力に由来するフラグ) を含むコマンドです (`packages/core/src/tools/shell.ts:454-456`)。`yolo.toml` で `ask_user` に指定された道具 (priority 999) も確認に来ます。一方、サンドボックスの権限拡張 (`additional_permissions`) は条件が異なり、強制 ask の指定 (`forcedDecision === 'ask_user'`) があると YOLO でも確認に進みます。ACP 経路は強制判定なしで呼ぶため (`packages/cli/src/acp/acpSession.ts:750`)、既定では `packages/core/src/tools/shell.ts:458-463` で基底クラスの `shouldConfirmExecute` に戻り、確認 (同:465-467) に進みません。

## PA-4 の受け入れ条件への入力

FR-004 の 5 項目は、次の方針で読み替えます。

1. **起動コマンドは設定で持つ (1 項目目)。** `npx -y @agentclientprotocol/claude-agent-acp`、`npx -y @agentclientprotocol/codex-acp`、`gemini --acp` を例にします。旧名の `@zed-industries/*` は deprecated なので使いません。Claude で手元の CLI を使う場合は `CLAUDE_CODE_EXECUTABLE` を設定します。
2. **`terminal/*` のハンドラは実装するが、実アダプタでは呼ばれない前提にする (2 項目目)。** 受け入れは、直接実行する偽のエージェントと、委譲する偽のエージェントの両方で行います。前者で隔離が効くこと、後者で `terminal/create` が判定と隔離を通ることを確かめます。実アダプタを使う結合試験は通常の試験に入れません。実アダプタの根拠は、固定版のソースと「起動観測の記録」の `rg` に置きます (計画 182 行の「偽物限定」)。ACP の将来の版や別のアダプタに備えて、ハンドラは残します。
3. **`fs/write_text_file` のハンドラは書き込み範囲の検査とチェックポイントを通す (3 項目目)。** 書き込みを委譲するのは Gemini だけで、`write_file` は親ディレクトリを Gemini が直接作り (`packages/core/src/tools/write-file.ts:458-463`)、本文の書き込みだけを client に委譲できます (同:475-477)。そのため、新しいディレクトリへのファイル書き込みもこのハンドラを通ります。`fs/write_text_file` は ACP の要求で、実際に書くのは nshell のハンドラです。ハンドラは受け取ったパスを「`fs/write_text_file` の検査手順」で実パスに解決し、書き込み範囲と `.git`・`.jj` の読み取り専用を自分で検査します。受け入れ条件は検査した対象と実際に書き込む対象が一致することです。`fs/*` は補助であり、主経路にはなりません。
4. **`session/request_permission` はパネルに出す (4 項目目)。ただし来ないモードがある。** 既定のモードはホストの設定に依存します。確認した範囲では、Claude は `bypassPermissions`、Codex は `agent` (codex 側の承認先は `auto_review`、client への要求は未確認) で始まりました。nshell は `session/set_mode` でモードを固定し、実効モードを `ai status` と doctor に出し、変わらなければ警告します。承認要求が来ないモードでは「このエージェントの操作は nshell の承認パネルを通らない」と表示します。
5. **プロセスの隔離を主経路にする (5 項目目)。** 書き込み範囲は、ACP のメソッドではなくプロセスの隔離で担保します。`terminal/*` が来ない以上、コマンド実行を強制できるのはプロセスの隔離だけです。Gemini の cwd 内の書き込みだけは fs ハンドラも通りますが、cwd の外はエージェント側で直接書き込みます。

`fs` を宣言するかどうかも PA-4 で決めます。宣言すると、Gemini の cwd 内の編集が nshell の検査を通り、PA-3 で単位を決めたあとはチェックポイントの対象にできます。宣言しなければ Gemini が直接書き、隔離だけが強制点になります。宣言しても、ハンドラは 3 項目目と同じ検査を行います。cwd の外は変わらないので、隔離の代わりにはなりません。

### `fs/write_text_file` の検査手順

ACP v1 の `fs/write_text_file` の `path` は絶対パスです (SDK 2.12.0 の `WriteTextFileRequest`)。標準の `realpath()` は、まだ無い末尾の要素を解決できません。そのため、上書きと新規作成を分けて扱います。

1. 絶対パスでない要求は拒否します。パスを親ディレクトリと末尾の要素に分けます。
2. 親ディレクトリを `realpath()` で解決します。親がシンボリックリンクなら、解決後の親で範囲を判定します。親が無い要求は拒否します。親の作成は Gemini が自分で行います (`packages/core/src/tools/write-file.ts:458-463`)。
3. パス全体の `realpath()` が成功すれば上書きです。リンクを辿った実パスを検査対象にします。
4. `realpath()` が「見つからない」で失敗すれば新規作成です。解決した親に末尾の要素を足したパスを検査対象にします。末尾がシンボリックリンクなら拒否します。未解決のリンクを通すと、範囲の外にファイルができるためです。それ以外の理由で失敗したら拒否します。
5. 検査対象が書き込み範囲の内側で、`.git`・`.jj` の外にあることを確かめます。
6. 検査対象を開き、開いた fd に書きます。上書きでは、開いた fd の dev と inode が検査したファイルと一致することを確かめてから書きます。一致しなければ閉じて拒否します。新規作成では `O_NOFOLLOW` を付けて開き、検査のあとにシンボリックリンクが置かれていたら失敗させます。

TOCTOU は検査と書き込みの間にパスが変わることで起きます。6 のとおり、書く直前に開いた fd へ書き、その fd が検査したファイルかを dev と inode で比べれば、末尾の要素が差し替わっても別のファイルには書きません。親ディレクトリ自体が差し替わる競合は残ります。親を開いてから末尾を相対で開く (`openat` 相当) なら、親の fd も同じように比べます。使える API が無い場合は、書き込みの直前に親の `realpath()` を取り直し、変わっていれば拒否します。この残りの窓は PA-4 の実装時に確かめます (未確認)。

受け入れでは、次の 4 つを確かめます。

- 範囲の外を指すシンボリックリンクへの上書きが拒否されること。
- 未作成の末尾を持つ新規作成が、検査した親の下に書かれること。
- `..` を含むパスが、解決後の位置で判定されること。
- 既存ファイルの上書きが、検査したファイルに書かれること。

範囲内の既存ハードリンクは実パスでは区別できません。10 章と同じく、残るリスクとします。

### PA-4 に残すこと

- `session/set_mode` で固定するモードの具体値と、実効モードが変わったかをどう検出して `ai status` と doctor に出すか。
- `fs` を宣言するかどうか。宣言する場合、Gemini の cwd 内の編集だけが対象になることを doctor か設定画面に書く。
- エージェントの状態ディレクトリの扱い。3 つとも `~/.claude`・`~/.codex`・`~/.gemini` に自分の状態を書く。プロセスの隔離で書き込みをワークスペースに限ると、この書き込みが失敗する。範囲に含めるか、読み取り専用で諦めるかは、PA-1 の範囲の定義と PA-2 の巻き戻しの対象を決めるときに一緒に決める。
- doctor が点検する項目。実際に解決したアダプタと本体の版、ACP の版、実効モード、隔離できるか、通信先を強制できるか。アダプタの版の下限は、Claude が 0.18.0 より前だと capability を宣言した client に `terminal/create` と `fs/*` で委譲する (旧 0.16.2 で確認) ので、古い版には警告を出す。Gemini は `--acp` が正式になった版を下限にする。
- 直接実行する偽のエージェントと、委譲する偽のエージェントの両方で、`terminal/*` と `fs/*` のハンドラを動かす試験。

## 起動観測の記録

偽クライアントとログはリポジトリの外に置きました。偽クライアントは `/tmp/pa0/probe/fake-client.mjs`、ログは `/tmp/pa0/probe/logs/` にあり、どちらもリポジトリには入れていません。スクリプトの本体はリポジトリにないので、再実行には次の入力が要ります。

- node 24.22.3 (`/nix/store/asklr1x3aywnyrkmn8s28a6yq4qa81r6-nodejs-24.22.3/bin`)。`fake-client.mjs` は node の標準ライブラリだけで動きます。
- `@agentclientprotocol/claude-agent-acp` 0.113.0、`@agentclientprotocol/codex-acp` 2.12.1、`@google/gemini-cli` 0.71.1 を固定した `package.json` で `npm install` した一式 (`/tmp/pa0/probe/node_modules`)。
- `fake-client.mjs`。stdio の NDJSON で `initialize` と `session/new` を送り、受けた `fs/*`・`terminal/*`・`session/request_permission` をログに記録します。`terminal/create` が来てもコマンドは実行しません。`--caps on` で `fs` と `terminal` を宣言します。
- エージェントごとの作業ディレクトリ `/tmp/pa0/probe/work/{claude,codex,gemini}` と、`--log` に渡すログの出力先。

実行したときのコマンドに、再実行に必要な絶対パスと `--log` を明示すると次のとおりです。終了コードと所要時間は実行時の記録です。

```
export PATH=/nix/store/asklr1x3aywnyrkmn8s28a6yq4qa81r6-nodejs-24.22.3/bin:$PATH

# Claude: initialize と session/new のみ (プロンプトなし)
node /tmp/pa0/probe/fake-client.mjs \
  --agent /tmp/pa0/probe/node_modules/.bin/claude-agent-acp \
  --cwd /tmp/pa0/probe/work/claude --caps on --timeout 120 \
  --log /tmp/pa0/probe/logs/claude-init.jsonl
# exit 0 (1.3 秒)。クライアント宛リクエスト 0 件

# Codex: 同上 + プロンプト 1 回
node /tmp/pa0/probe/fake-client.mjs \
  --agent /tmp/pa0/probe/node_modules/.bin/codex-acp \
  --cwd /tmp/pa0/probe/work/codex --caps on --timeout 300 \
  --log /tmp/pa0/probe/logs/codex-prompt.jsonl \
  --prompt '2つやってください。(1) シェル (Bash/shell) ツールで `echo shell > shell-marker.txt` を実行する。(2) ファイル編集ツール (シェルではなく write/edit) で `edit-marker.txt` を作り、中身を `edited` にする。'
# exit 0 (3.9 秒)。stopReason=end_turn、tool_call 0 件、モデル非対応のエラー

# Gemini: init と session/new
node /tmp/pa0/probe/fake-client.mjs \
  --agent "/tmp/pa0/probe/node_modules/.bin/gemini --acp" \
  --cwd /tmp/pa0/probe/work/gemini --caps on --timeout 90 \
  --log /tmp/pa0/probe/logs/gemini-init.jsonl
# exit 3。session/new が -32000 "Gemini API key is missing or not configured."
```

### ソースの検索

ソースの確認はタグを checkout したうえで次を実行しました。終了コード 1 は一致 0 件を意味します。

```
rg -n 'terminal/create|createTerminal|terminalCreate' src        # Claude: exit 1
rg -n 'clientCapabilities\?\.(fs|terminal)' src                  # Claude: exit 1
rg -n 'createTerminal|writeTextFile|readTextFile' src --glob '!__tests__'  # Codex: exit 1
rg -n 'terminal/create' packages                                 # Gemini: exit 1
```

この検索は、実アダプタが端末実行を委譲しないことの再実行できる根拠です。Gemini の書き込みの委譲は `acpFileSystemService.ts:26-87` の実装を読んで確かめました。
