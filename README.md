# Ratok

ChatGPT・Claude・OpenCode Go・Gemini（Antigravity CLI）の使用状況をメニューバーから確認するmacOSアプリです。SwiftUI製で、自動更新にはSparkle 2を使用しています。macOS 14以降、ビルドにはSwift 6.2以降が必要です。

![Ratokの使用状況ダッシュボード](docs/screenshots/dashboard.png)

画面の数値はサンプルデータです。

## 特長

- メニューバーにChatGPT・Claude・OpenCode Go・Gemini（Antigravity）それぞれのアイコンと残量を表示（既定は5時間枠。未提供なら週間枠）。クリックでスクロール不要の詳細を開く（4プロバイダー同時表示時は2×2グリッドで配置）
- 歯車メニューの「設定…」（⌘,）で設定ウインドウを開く。開いたまま複数の項目を変更でき、メニューバーの見た目をプレビューで確認できる。設定ウインドウが前面のときも⌘,・⌘W・⌘Qが効く
- 表示言語は日本語と英語。初回起動時はmacOSの優先言語に合わせる（日本語以外は英語）。以前のバージョンから更新した場合は、これまでどおり日本語のまま
- ダッシュボードの文字・表の列幅・行高はmacOSの文字サイズ設定に連動する
- 設定はプロバイダーごとのタブに分かれる。表示・非表示、メニューバーの名称、メニューバーに出す制限枠（5時間・週間、OpenCode Goは月間も。複数選ぶと「5時間/月間」のように並べる）、推定コスト、トークン量をプロバイダーごとに選べる
- OpenCode Goはトークン・コスト・モデル内訳と、5時間・週間・月間のアカウント全体の使用率を表示。Claude Code / Codex経由の利用も含む
- メニューバーの推定コストとトークン量はキャッシュを除く入力＋出力（オプションでキャッシュ込み）。期間は今日／7日間／30日間／今月から選択。残量／使用量の切り替え、割合の%記号の有無と合わせて「一般」タブで全プロバイダー共通に設定
- 入力・出力トークン数、キャッシュ読込・書込を今日／7日間／30日間／今月で集計
- トークンはエンドポイント単位（Anthropic API / OpenAI API / OpenCode Go / Antigravity）で集計。Claude CodeやCodex経由でも、実際にリクエストした先へ振り分け
- モデル別・effort別・モデル×effort・ツール別・ツール×モデルのトークン内訳を切り替え。行にカーソルを合わせるとキャッシュの内訳も表示
- トークン利用量をAPI標準単価へ換算した推定コスト（USD）を全体と内訳に表示
- サブスクリプション制限の使用率、リセット時刻、取得データの古さを表示。枠ごとに最後に取得した値を採り、見出しより古い枠には行ごとに取得時刻を表示
- ChatGPT（Codex CLI）のリセット権（banked reset）の残り回数と最短の期限を表示。期限まで3日を切ると色で知らせる。Claudeは確認ページへのリンクを表示
- 30秒ごとにローカルログの変更分を読み込む
- Codex CLI・Antigravity CLI（`agy`）を起動していなくても、5分ごとに制限を取得してリセットを反映
- Claude Codeの既存status lineを保持する接続・解除
- ターミナル用のダッシュボード（`ratok` / `RatokCLI --tui`）と、テキスト・JSONでの一括出力（`--once`／`--json`）。設定ウインドウの「一般」タブから`~/.local/bin/ratok`を作成・削除可能
- オプトインのSSHリモート同期（既定はオフ）。設定ウインドウの「リモート」タブに他のMacを登録すると、非対話SSHで`ratok --json`を取得してトークン数と制限を統合
- Claude CodeのOAuthトークンが期限切れで自動取得できない場合は、カード上に通知と手動更新ボタンを表示（status lineやSSHリモートから最新の制限が取得できている間は非表示）。「Claude」設定タブで最小構成の`claude -p`による自動更新（既定はオフ）も有効化可能

## ライセンス

Ratokのソースコードは[Apache License 2.0](LICENSE)で公開しています。個人・企業で利用、改変、再配布できます。特許ライセンスを含む条件はライセンス本文を参照してください。

OpenAI、Anthropic、OpenCode、Googleのマークは各社の商標です。画像の出典とライセンスは[アイコンの帰属情報](Sources/Ratok/Resources/ATTRIBUTION.md)を参照してください。

## 起動

```sh
rtk proxy sh scripts/build-app.sh
rtk proxy open dist/Ratok.app
```

`dist/Ratok.app`をApplicationsへ移動して使えます。ローカルビルドと現在のGitHub Releasesのビルドはアドホック署名です。Developer ID署名と公証は未対応です。Xcodeで`Package.swift`を開くこともできます。

## ターミナルで見る

アプリに同梱の`RatokCLI`で、同じ集計をターミナルに表示できます。アプリを起動していなくても使えます。

設定ウインドウの「一般」タブの「コマンドラインツール」から、`~/.local/bin/ratok`へのシンボリックリンクを作成・削除できます（`just install-cli`／`sh scripts/install-cli.sh`でも同様です）。`~/.local/bin`が`PATH`に含まれていれば、`ratok`で直接起動できます。

```sh
ratok                                         # 端末では --tui、パイプやリダイレクト時は --once
ratok --period 7d                             # 出力形式を省略しても同様に自動判定
ratok --tui                                   # 対話型のダッシュボード
ratok --once --period 7d                      # 一度だけテキストで出力
ratok --json --providers claude,chatgpt       # JSONで出力
ratok --help                                  # ヘルプを表示
ratok --version                               # バージョンを表示
```

| オプション | 値 |
| --- | --- |
| `--period` | `today`（既定）／`7d`／`30d`／`month` |
| `--group` | `model`（既定）／`effort`／`model-effort`／`tool`／`tool-model` |
| `--providers` | `chatgpt`／`claude`／`opencode-go`／`gemini`のカンマ区切り（既定はすべて） |

`--tui`はローカルログを30秒ごと、アカウントの制限を5分ごとに取得します。キー操作は`1`〜`4`（または`Tab`）で期間、`g`で内訳の種類、`b`で内訳の表示・非表示、`r`で更新、`↑`／`↓`・`j`／`k`・`Space`でスクロール、`q`／`Esc`／`Ctrl+C`で終了です。内訳は各プロバイダー8行までで、`--once`と`--json`は全行を出力します。`NO_COLOR`を設定すると色を付けません。

表示は日本語のみです。アプリの表示・非表示などの設定は共有しないため、`--providers`で絞り込んでください。OpenCode GoのAPIキーと制限の取得元はアプリと同じです。Codex CLIは、`PATH`上にあれば直接起動します。見つからなければ、アプリと同じくログインシェル経由で起動します。

## Claudeの制限表示

ポップオーバーの「Claude Codeと接続」を一度クリックします。Claude Codeの次の応答後に制限が表示されます。Claude Code v2.1.251以降で公式に提供される`rate_limits`フィールドを利用します。claude.ai Pro／Maxなど、フィールドを提供する環境が対象です。各枠は個別に未提供になる場合があります。

接続時にユーザー設定の`statusLine.command`をラップし、元のコマンドに同じ標準入力を渡します。paddingなど既存の設定も保持します。設定を再読み込みしない既存セッションでは、Claude Codeを再起動してください。プロジェクト単位のstatus line設定がユーザー設定より優先される場合、その設定にも同様の連携が必要です。

設定ウインドウの「Claude」タブの「解除」で元のstatus line設定に戻ります。接続後にユーザーが別のコマンドへ変更した場合は、その変更を保持します。連携用実行ファイルと元のstatus lineのバックアップは`~/Library/Application Support/Ratok/`へ保存され、解除時に保存済みレート制限情報とともに削除します。解除前から起動しているClaude Codeは、再起動するまでstatus lineを表示しません。旧版の連携と保存済みレート制限情報も引き続き読み込みます。

`~/.claude/settings.json`がシンボリックリンク（dotfiles管理など）の場合は、リンクを残したままリンク先を更新します。リンク先が存在しない、通常ファイルでない、または自分の所有でない場合は変更せずにエラーを表示します。連携用ディレクトリは、ホームフォルダ内のローカルボリュームにあり、途中にシンボリックリンクがなく、ホーム以下の各フォルダが自分の所有で他者が書き込めない場合だけ使います。iCloud DriveやCloudStorage配下は使いません。接続時にstatus lineから受け取るデータのうち、保存するのはレート制限情報のみです。

公式仕様: [Claude Code status line](https://code.claude.com/docs/en/statusline)

## OpenCode Goの利用状況

設定ウインドウの「OpenCode Go」タブ、またはダッシュボードのOpenCode Goカードの「APIキーを設定…」で、`claude-go` / `codex-go` などで使っている`oc_sk_…`キーを登録します。キーはKeychainに保存し、`https://opencode.ai/inference/go/v1/usage`への読み取りにのみ使用します。環境変数`OPENCODE_API_KEY`、`ANTHROPIC_BASE_URL`がOpenCode Goを指す場合の`ANTHROPIC_AUTH_TOKEN`、`~/.claude/settings.json`の`env`、`~/.local/share/opencode/auth.json`の`opencode-go`も自動検出します。シェルの起動ファイルは読みません。Finderから起動したRatokにはシェル関数内の環境変数が引き継がれないため、`claude-go` / `codex-go`のキーは初回にKeychainへ登録してください。

OpenCode GoのAPIは、5時間（`rolling`）・週間（`weekly`）・月間（`monthly`）の使用率とリセット時刻を返します。Claude CodeやCodex経由のリクエストも同じアカウントの利用として反映されます。ドキュメントに記載されていないAPIのため、将来変更される可能性があります。認証が拒否された場合は「APIキーが無効です」と表示し、通信に失敗した場合は直前の値を保持します。

使用率APIはトークン数を返さないため、OpenCode Goのトークン・コストはローカルログからエンドポイント別に集計します。Claude Codeは`message.id`がAnthropic形式（`msg_`＋24桁の英数字）で、かつモデル名がClaudeのものをAnthropicと判定します。それ以外（OpenCode Goの`msg_`＋32桁hex IDやhex ID、Claude以外のモデル名）はOpenCode Goとして集計します。Codexは`session_meta.payload.model_provider`が`opencode-go`かどうかで判定します。

## データと集計

| 対象 | データ元 | 集計方法 |
| --- | --- | --- |
| Claude（Anthropic API） | `~/.claude/projects/**/*.jsonl`（サブエージェントを含む） | assistantのusageをメッセージ・リクエストIDで重複排除。Anthropic形式のメッセージIDとClaudeモデルのみをAnthropicとして集計 |
| ChatGPT（OpenAI API） | `~/.codex/sessions/**/*.jsonl` | token_countの累積値の差分を集計。`model_provider`がOpenCode Go以外の利用を集計 |
| Claudeの制限 | status lineからの`rate_limits` | 接続以降に取得した5時間・週間・追加利用の枠 |
| ChatGPTの制限（Codex CLI） | token_countの`rate_limits`／`additional_rate_limits`、`codex app-server`の`account/rateLimits/read` | Codex全体の枠と追加枠を個別表示。Luna Reserveなどの別枠は通常枠へ混ぜず、ログに記録がない間もapp serverから5分ごとに取得して常時表示 |
| ChatGPTのリセット権（Codex CLI） | `codex app-server`の`account/rateLimits/read` | 未使用のリセット権の回数と期限。制限と同じ応答から5分ごと、および手動更新時に取得 |
| OpenCode Goのトークン | 上記Claude Code / Codexのログ | Anthropic形式以外のClaude Codeメッセージと、`model_provider=opencode-go`のCodex利用を統合。ツール別・ツール×モデルで内訳を表示 |
| OpenCode Goの制限 | `https://opencode.ai/inference/go/v1/usage` | 5時間・週間・月間の使用率とリセット時刻。APIキーはKeychainまたは環境・設定ファイルから取得 |
| Gemini（Antigravity CLI）のトークン | `~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl` | `PLANNER_RESPONSE`の非キャッシュ入力・キャッシュ読込・出力を集計（`transcript_full.jsonl`は除外）。モデルID末尾のeffort（`-low`／`-medium`／`-high`／`-xhigh`／`-max`）を分離 |
| Gemini（Antigravity CLI）の制限 | `agy usage --json` | Gemini枠とClaude & GPT枠の5時間・週間使用率とリセット時刻を5分ごと、および手動更新時に取得。メニューバーにはGemini枠を表示 |

Codexのデータ構造: [OpenAI Codex protocol](https://github.com/openai/codex/blob/main/codex-rs/protocol/src/protocol.rs)

Codexのリセット権と、利用中でない枠（Luna Reserveなど）の制限はログに記録されないため、Codex CLIのapp serverをログインシェル経由で短時間起動して読み取ります。認証はCodex CLIが行います。取得に失敗した場合（未インストール、未ログイン、オフライン）は直前の値を保持して5分後に再試行し、一度も取得できていなければ表示しません。Ratokは認証トークンを読まず、リセット権を使用することもありません。Claude Codeのリセット権は、status lineなど公式の取得手段がないため、[claude.aiの使用状況ページ](https://claude.ai/settings/usage)へのリンクのみ表示します。

内訳は合計と同じ期間・重複排除を使い、入力＋出力が多い順に表示します。Codexは`turn_context`の`model`／`effort`を次のターンまで適用し、セッション途中の切り替えも反映します。Claude Codeはassistantの`message.model`と`perTurnEffort`（未記録なら`effort`）を使います。Antigravity CLI（`agy`）は`PLANNER_RESPONSE`の`model`末尾のeffortサフィックスを分離して記録します。記録がない項目は「不明」に含め、現在の設定から過去の値を推測しません。

推定コストは`（非キャッシュ入力×入力単価＋出力×出力単価＋キャッシュ読込×読込単価＋キャッシュ書込×書込単価）÷1,000,000`で計算します。キャッシュを通常入力と二重計上せず、Claudeの1時間書込は`usage.cache_creation.ephemeral_1h_input_tokens`で区別します。保持時間が未記録の書込は5分単価で換算します。effort別は各モデルで計算してから合算し、effortによる独自の倍率は掛けません。

2026-11-21確認の[OpenAI API料金](https://developers.openai.com/api/docs/pricing)・[Claude API料金](https://platform.claude.com/docs/en/about-claude/pricing)と、2026-11-21確認のOpenCode Goモデル単価（`https://opencode.ai/inference/go/v1/models`）、2026-12-05確認の[Gemini API料金](https://ai.google.dev/gemini-api/docs/pricing)をアプリ内に保持し、アプリ更新時に更新します。対応モデルは以下の通りです。いずれも日時付きIDに対応します。

- GPT-6.2 Astra／Sol／Astra for Law、GPT-6.1 Sol／Terra、GPT-6 Sol／Luna／Cyber／Astra／Astra for Law／Rosalind、GPT-5.6 Sol／Terra／Luna／Cyber、GPT-5.5 Cyber／Cyber Preview。
- GPT-5.5、GPT-5.4、GPT-5.2、GPT-5.1、GPT-5と、公式単価のあるPro／mini／nano／Codex／chat-latest版。GPT-5.3はCodex／chat-latest版、GPT-5.1 Codexはmax／mini版も対応。
- `codex-mini-latest`、`chat-latest`。
- GPT-4.1／mini／nano、GPT-4o／mini、o1／Pro／mini／Preview、o3／Pro／mini、o4-mini。過去ログ用にGPT-4.5 Preview、GPT-4／Turbo／Turbo Preview、GPT-3.5 Turbo／instruct、ChatGPT-4o、davinci-002、babbage-002も対応。
- o3／o4-mini Deep Research、computer-use-preview、GPT-4o／mini Search Preview、GPT-5 Search API、GPT-Rosalind Research／Discovery。Rosalindは公開されたAPI標準単価で換算し、公式の課金開始日は2026-10-05です。
- text-embedding-3-small／large、text-embedding-ada-002、omni-moderation-latest。公式に無料のモデルは$0.00と表示。
- Claude Fable 5.2／5.1／5、Mythos 5.2／5.1／5／Preview、Opus 5.5／5／4.8／4.7／4.6／4.5／4.1／4、Sonnet 5.5／5／4.6／4.5／4、Haiku 5.5／4.5／3.5。
- Gemini 4 Carbon／Argon／Neon／Hydrogen（Antigravity経由のClaudeモデルもAnthropic API標準単価で換算）。

`gpt-5.6`はSol、[Daybreak Blue](https://developers.openai.com/api/docs/models/gpt-daybreak-blue-latest)はGPT-5.6 Sol、[Daybreak Red](https://developers.openai.com/api/docs/models/gpt-daybreak-red-latest)はGPT-5.6 Cyberの公式別名として換算します。別名の対象も上記の確認日時点で固定しています。独立したキャッシュ単価がないモデルは通常入力単価で換算します。

Claudeは[公式のモデルID形式](https://platform.claude.com/docs/en/about-claude/models/model-ids-and-versions)に基づき、Bedrockの`anthropic.claude-…`（`-v1`／`-v1:0`付きも含む）とVertexの`@YYYYMMDD`付きIDもAnthropic API標準単価へ換算します。[Claudeモデルの状態一覧](https://platform.claude.com/docs/en/about-claude/model-deprecations)のActive全モデルと、まだ利用可能なDeprecatedモデルを含めています。Mythos Previewの基本単価は[Project Glasswingの公式発表](https://www.anthropic.com/glasswing)、キャッシュは[公式の倍率](https://platform.claude.com/docs/en/build-with-claude/prompt-caching)によります。

対象はログの入力・出力・キャッシュから換算できるテキストトークン料金です。画像生成・音声・動画のモデルは専用の利用内訳が必要なため対象外です。Open-weightモデルやファインチューニング済みモデル、公開単価を特定できない`codex-auto-review`、未対応モデル・モデル不明は計算から除外し、全て未対応なら「単価未対応」、一部が未対応なら金額に`*`と未対応トークン数を表示します。プラン込みのリザーブ枠`gpt-reserve`は$0.00で換算します。利用ゼロは$0.00、1セント未満の利用は<$0.01です。

金額は短いコンテキストのAPI標準単価によるUSDの目安です。実際のサブスクリプション請求額ではありません。Fast／長文／地域指定の割増、Batch割引、ツール料金、税は含みません。クラウド事業者独自の請求単価は使いません。過去の利用にも保持している単価を適用し、当時の請求額は再現しません。

トークン数はこのMacに残るログの範囲です。他のデバイス、Claude Web、ChatGPTなどの利用分は集計しません。アーカイブ／削除されたログも対象外です。期間はMacのタイムゾーンで今日の午前0時から、7日間は6日前、30日間は29日前の午前0時からです。

キャッシュは入力の内数、Codexの推論トークンは出力の内数です。サブスクリプションの使用率は取得値をそのまま表示し、トークン数から推測しません。Codexの追加枠やLuna Reserveは、ログまたはCodex CLIのapp serverから取得できた場合に表示し、新しい方の取得値を使います。APIキーで利用している場合など、制限情報が提供されない環境は未取得として表示します。リセット時刻を過ぎた取得値は「再取得待ち」になり、0%へ推測で更新しません。

`CLAUDE_CONFIG_DIR`／`CODEX_HOME`／`ANTIGRAVITY_CLI_DIR`／`RATOK_SUPPORT_DIR`がアプリの環境に存在する場合はカスタムパスを利用します。Finderから起動したアプリにはシェルの環境変数が引き継がれない場合があります。

トークン利用量の集計はローカルで完結します。制限情報はCodex CLIのapp server、Antigravity CLI（`agy usage --json`）、Claude Codeの認証情報を利用したAnthropicの使用状況エンドポイント、OpenCode GoのAPIキーを利用したOpenCodeの使用状況エンドポイントからも取得します。Claudeの認証トークンはKeychain（未取得時はClaudeの認証ファイル）から、OpenCode GoのAPIキーはRatokが保存したKeychainまたは環境・設定ファイルから読み取り、HTTPSで固定のエンドポイントだけに送信します。HTTPリダイレクトは拒否し、レスポンス・Cookie・認証情報を共有キャッシュへ保存しません。Ratok自身が取得した認証情報を平文ファイルへ書き出しません。連携解除用に、元のstatus lineコマンドを含むラッパーとバックアップを権限0700／0600で保存します。OpenCode GoのAPIキーは、ユーザーが登録した場合のみKeychainへ保存します。

自動更新を有効にしたビルドでは、Sparkleが更新フィードと更新ファイルをHTTPSで取得します。会話内容は集計時にローカルで読み込み、メモリに保持するのはトークン数・日時・重複排除ID・モデル・effort・制限情報と、書き換え検出用の各ログ先頭・読み取り位置直前の最大512バイトだけです。32日より前のイベントは破棄し、その前から更新されていないログは読み取り状態ごと手放します。期間の合計は変更されたログの分だけ更新します。読み取り途中の未完了行は一時的に最大16 MiB保持します。連携用ディレクトリと実行ファイルは権限`0700`、制限情報・status lineのバックアップ・更新したClaude設定は`0600`で保存します。大きな期間の初回集計は時間がかかりますが、UIは操作できます。

## 検証

```sh
rtk proxy sh scripts/check.sh
rtk proxy .build/debug/RatokCLI --diagnose
```

`scripts/check.sh`はシェル構文の検査と、コンパイラ警告をエラーとして扱うテストを実行します。依存関係はコミット済み`Package.resolved`へ固定し、不整合があれば失敗します。RTKはコマンド出力を圧縮するローカル用ツールで、アプリのビルド自体には不要です。

CIはpush／Pull Request時に同じ検査に加え、アプリのリリースビルド・署名検証・画像リソースの梱包確認を実行します。CIとReleaseは`scripts/select-xcode.sh`でmacOS 15上のXcode 26.2を選択し、ランナーイメージから外れた場合は同じメジャーの最新Xcode 26を使います。ローカルでもSwift 6.2以降を含むXcodeを選択してください。DependabotはSwiftパッケージとGitHub Actionsの更新を毎週確認します。ActionsはコミットSHAへ固定しています。

テストでは累積値の重複、Claudeのストリーミング重複、日付境界、追記途中の行、ファイル置換、status lineの引き継ぎ・復元、モデル・effort集計、キャッシュ別のコスト計算、OpenCode Goの使用率レスポンスとキー検出に加え、連携ファイルのアクセス権、シンボリックリンク先の保護、認証付き通信のリダイレクト拒否、極端なトークン数のオーバーフロー防止を検証します。壊れたログの負のトークン数は0へ正規化し、集計値が整数の上限を超える場合は`Int.max`で止めます。`--diagnose`（`RatokCLI`とアプリ本体のどちらでも同じ）は今日のトークン数・読み取ったファイル数・API換算推定コスト・単価未対応トークン数などの集計値を出力し、ClaudeとOpenCode Goの制限取得のためにKeychainとネットワークへアクセスします。

UI確認用に`open -n dist/Ratok.app --args --preview`で同じ画面を通常のウィンドウでも開けます。

## 自動更新

歯車メニューの「アップデートを確認…」で手動確認できます。自動確認・自動インストールは設定ウインドウの「一般」タブで切り替えます。「アップデートを自動確認」は既定で有効、自動インストールは既定で無効です。自動インストールを有効にすると、Sparkleがバックグラウンドでダウンロードし、終了時にインストールします。設定は次回起動にも保存されます。更新の配布先が未設定のビルドとプレビューでは更新機能は無効です。

### GitHub Releasesと自動更新

`.github/workflows/release.yml`は、`v`で始まるタグをpushするとmacOSアプリをアドホック署名でビルドし、Sparkleの署名付き`appcast.xml`とzipをGitHub Releaseへ公開します。アプリは固定URL`https://github.com/khirayama/ratok/releases/latest/download/appcast.xml`を確認し、公開後のReleaseから更新を取得します。

初回だけ、GitHubリポジトリの **Settings → Secrets and variables → Actions** に以下を設定してください。秘密鍵はGitHub Actions Secretsへ、公開鍵はRepository variableへ登録します。

| 種類 | 名前 | 値 |
| --- | --- | --- |
| Variable | `RATOK_UPDATE_PUBLIC_KEY` | Sparkle Ed25519公開鍵 |
| Secret | `SPARKLE_PRIVATE_KEY` | Sparkleのエクスポート済み秘密鍵ファイルの内容 |

Sparkleの鍵は一度だけ生成します。公開鍵をRepository variableに設定し、秘密鍵をエクスポートしてSecretに設定してください。秘密鍵ファイルは安全な場所に保管し、リポジトリへ追加しないでください。

```sh
rtk proxy swift package resolve
rtk proxy .build/artifacts/sparkle/Sparkle/bin/generate_keys
rtk proxy .build/artifacts/sparkle/Sparkle/bin/generate_keys -x "$HOME/ratok-sparkle-private-key"
```

Secretsとvariableを登録後、`v0.1.0`のような新しいタグをpushするとReleaseが公開されます。以降のリリースも同じ署名鍵を使い、`vMAJOR.MINOR.PATCH`を増やしてください。`workflow_dispatch`からもタグを指定して実行できます。Pull Requestでは公開ジョブは実行されません。

GitHub Releaseのzipは初回ダウンロードにも使えます。初回公開から自動更新を利用するには、必ずこのWorkflowで生成されたビルドをインストールしてください。ローカルの`build-app.sh`で作ったアプリには配布URLと公開鍵が入りません。

現状はApple Developer ID署名と公証を行いません。ダウンロードした初回起動時にmacOSが開発元を確認できないという警告を表示し、利用者がFinderから右クリックして「開く」を選ぶなどの許可操作が必要になる場合があります。Apple Developer Programへ登録した後はDeveloper ID署名・公証をRelease workflowへ追加できます。

詳細は[Sparkle公式のセットアップ手順](https://sparkle-project.org/documentation/)を参照してください。
